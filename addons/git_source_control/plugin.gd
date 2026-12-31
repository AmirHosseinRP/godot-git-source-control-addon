@tool
extends EditorPlugin
## Git Source Control — editor-only add-on for Godot 4.8.
## Features in this version:
## 1. Git line indicators and safe, undoable per-hunk rollback in CodeEdit.
## 2. Native FileSystem M/U/D/A/R/C/T/I badges and inherited folder dots.
## 3. A "Git Changes" editor tab listing every changed file; clicking opens it.
## 4. Coloured added/modified/deleted gutter indicators. Clicking a stripe opens
##    a content-fitted window with the previous and new code and rollback action.
## 5. Inline blame in gray after the selected line: contributor, time, message.

const GitRepository = preload("res://addons/git_source_control/core/git_repository.gd")
const Settings = preload("res://addons/git_source_control/core/plugin_settings.gd")
const GutterManager = preload("res://addons/git_source_control/ui/gutter_manager.gd")
const FilesystemBadges = preload("res://addons/git_source_control/ui/filesystem_badges.gd")
const SourceControlPanel = preload("res://addons/git_source_control/ui/source_control_panel.gd")
const ChangesPanel = preload("res://addons/git_source_control/ui/changes_panel.gd")
const SettingsDialog = preload("res://addons/git_source_control/ui/settings_dialog.gd")

const CHANGES_TAB_TITLE := "Git Changes"
const INSPECTOR_DOCK_SLOT_FALLBACK := EditorPlugin.DOCK_SLOT_RIGHT_UL
## The tab containers that Godot 4.8 names after each dock slot. The Git Changes
## tab is added to whichever one currently holds Inspector/Signals/Groups, so
## it stays next to them even when the user has moved that dock.
const _DOCK_SLOT_BY_CONTAINER := {
	"DockSlotLeftUL": EditorPlugin.DOCK_SLOT_LEFT_UL,
	"DockSlotLeftBL": EditorPlugin.DOCK_SLOT_LEFT_BL,
	"DockSlotLeftUR": EditorPlugin.DOCK_SLOT_LEFT_UR,
	"DockSlotLeftBR": EditorPlugin.DOCK_SLOT_LEFT_BR,
	"DockSlotRightUL": EditorPlugin.DOCK_SLOT_RIGHT_UL,
	"DockSlotRightBL": EditorPlugin.DOCK_SLOT_RIGHT_BL,
	"DockSlotRightUR": EditorPlugin.DOCK_SLOT_RIGHT_UR,
	"DockSlotRightBR": EditorPlugin.DOCK_SLOT_RIGHT_BR,
	"DockSlotBottomL": EditorPlugin.DOCK_SLOT_BOTTOM,
	"DockSlotBottomR": EditorPlugin.DOCK_SLOT_BOTTOM,
}

var _settings: Dictionary = {}
var _repository: RefCounted
var _gutter_manager: Node
var _filesystem_badges: Node
var _panel: VBoxContainer
var _changes_panel: VBoxContainer
var _settings_dialog: ConfirmationDialog
var _dock: FileSystemDock


func _enter_tree() -> void:
	_settings = Settings.load_settings()
	_repository = GitRepository.new()
	_repository.start(Settings.repository_settings(_settings))
	_dock = EditorInterface.get_file_system_dock()
	_gutter_manager = GutterManager.new()
	_gutter_manager.name = "GitSourceControlGutters"
	_gutter_manager.gutters_enabled = bool(_settings["gutters_enabled"])
	_gutter_manager.inline_blame_enabled = bool(_settings["inline_blame_enabled"])
	add_child(_gutter_manager)
	_gutter_manager.setup(_repository)
	_gutter_manager.notice.connect(_on_gutter_notice)
	_gutter_manager.status_changed.connect(_on_editor_status_changed)
	_filesystem_badges = FilesystemBadges.new()
	_filesystem_badges.name = "GitSourceControlFileSystem"
	_filesystem_badges.enabled = bool(_settings["filesystem_enabled"])
	add_child(_filesystem_badges)
	if is_instance_valid(_dock):
		_filesystem_badges.setup(_dock)
		_filesystem_badges.set_snapshot(_repository.get_snapshot())
	_panel = SourceControlPanel.new()
	add_control_to_bottom_panel(_panel, "Git")
	_panel.refresh_requested.connect(_on_refresh)
	_panel.settings_requested.connect(_show_settings)
	_panel.quick_setting_changed.connect(_on_quick_setting_changed)
	_panel.changes_requested.connect(_show_changes_tab)
	_panel.set_settings(_settings)
	_create_changes_panel()
	_settings_dialog = SettingsDialog.new()
	_settings_dialog.settings_changed.connect(_on_settings_changed)
	_panel.add_child(_settings_dialog)
	_settings_dialog.configure(_settings)
	_repository.refreshed.connect(_on_repository_refreshed)
	EditorInterface.get_resource_filesystem().filesystem_changed.connect(_on_filesystem_changed)
	resource_saved.connect(_on_resource_saved)
	add_tool_menu_item("Git Source Control: Refresh", _on_refresh)
	add_tool_menu_item("Git Source Control: Rollback Change at Caret", _on_rollback_at_caret)
	add_tool_menu_item("Git Source Control: Rollback First Change in File", _on_rollback_first_change)
	add_tool_menu_item("Git Source Control: Go to Next Change", _on_go_to_next_change)
	add_tool_menu_item("Git Source Control: Git Changes Tab", _show_changes_tab)
	add_tool_menu_item("Git Source Control: Settings…", _show_settings)


func _exit_tree() -> void:
	if is_instance_valid(_filesystem_badges):
		_filesystem_badges.dispose()
	if is_instance_valid(_gutter_manager):
		_gutter_manager.dispose()
	if is_instance_valid(_changes_panel):
		if _changes_panel.get_parent() != null:
			remove_control_from_docks(_changes_panel)
		_changes_panel.free()
		_changes_panel = null
	if is_instance_valid(_panel):
		remove_control_from_bottom_panel(_panel)
		_panel.free()
		_panel = null
	if _repository != null:
		_repository.shutdown()
	if is_instance_valid(EditorInterface.get_resource_filesystem()) and EditorInterface.get_resource_filesystem().filesystem_changed.is_connected(_on_filesystem_changed):
		EditorInterface.get_resource_filesystem().filesystem_changed.disconnect(_on_filesystem_changed)
	if resource_saved.is_connected(_on_resource_saved):
		resource_saved.disconnect(_on_resource_saved)
	remove_tool_menu_item("Git Source Control: Refresh")
	remove_tool_menu_item("Git Source Control: Rollback Change at Caret")
	remove_tool_menu_item("Git Source Control: Rollback First Change in File")
	remove_tool_menu_item("Git Source Control: Go to Next Change")
	remove_tool_menu_item("Git Source Control: Git Changes Tab")
	remove_tool_menu_item("Git Source Control: Settings…")


func _process(_delta: float) -> void:
	if _repository != null:
		_repository.poll()


func _get_plugin_name() -> String:
	return "Git Source Control"


func _get_plugin_icon() -> Texture2D:
	return load("res://addons/git_source_control/icons/git.svg")


func _on_repository_refreshed(snapshot: Dictionary) -> void:
	if is_instance_valid(_filesystem_badges):
		_filesystem_badges.set_snapshot(snapshot)
	if is_instance_valid(_panel):
		_panel.set_snapshot(snapshot)
	if is_instance_valid(_changes_panel):
		_changes_panel.set_snapshot(snapshot)


func _on_editor_status_changed(message: String) -> void:
	if is_instance_valid(_panel):
		_panel.set_editor_status(message)


func _on_refresh() -> void:
	if _repository != null:
		_repository.request_refresh(true)
	if is_instance_valid(_gutter_manager):
		_gutter_manager.refresh_all()


func _on_rollback_at_caret() -> void:
	if is_instance_valid(_gutter_manager):
		_gutter_manager.revert_at_caret()


func _on_rollback_first_change() -> void:
	if not is_instance_valid(_gutter_manager):
		return
	var session: RefCounted = _gutter_manager.get_current_session()
	if session == null:
		_set_editor_status("Open a saved script in the script editor first.")
		return
	var result: Dictionary = session.revert_at_gutter_top()
	if not result.get("ok", false):
		_set_editor_status(str(result.get("error", "Could not roll back this change.")))


func _on_go_to_next_change() -> void:
	if not is_instance_valid(_gutter_manager):
		return
	var session: RefCounted = _gutter_manager.get_current_session()
	if session == null:
		_set_editor_status("Open a saved script in the script editor first.")
		return
	var editor: CodeEdit = session.get("code_edit")
	var lines: PackedInt32Array = _gutter_manager.get_changed_lines(str(session.get("path")))
	if editor == null or lines.is_empty():
		return
	var caret := editor.get_caret_line()
	var target := int(lines[0])
	for line in lines:
		if int(line) > caret:
			target = int(line)
			break
	editor.set_caret_line(clampi(target, 0, editor.get_line_count() - 1))
	editor.center_viewport_to_caret()


func _show_settings() -> void:
	if is_instance_valid(_settings_dialog):
		_settings_dialog.configure(_settings)
		_settings_dialog.popup_settings()


func _on_settings_changed(settings: Dictionary) -> void:
	_apply_settings(settings)


func _on_quick_setting_changed(key: String, value: bool) -> void:
	var settings := _settings.duplicate(true)
	settings[key] = value
	_apply_settings(settings)


func _apply_settings(input: Dictionary) -> void:
	_settings = Settings.validate(input)
	var error := Settings.save_settings(_settings)
	if error != OK:
		_set_editor_status("Could not save Git Source Control settings: " + error_string(error))
	if _repository != null:
		_repository.configure(Settings.repository_settings(_settings))
	if is_instance_valid(_gutter_manager):
		_gutter_manager.set_gutters_enabled(bool(_settings["gutters_enabled"]))
		_gutter_manager.set_inline_blame_enabled(bool(_settings["inline_blame_enabled"]))
	_apply_changes_tab_setting(bool(_settings["changes_tab_enabled"]))
	if is_instance_valid(_filesystem_badges):
		_filesystem_badges.set_enabled(bool(_settings["filesystem_enabled"]))
	if is_instance_valid(_panel):
		_panel.set_settings(_settings)


func _on_filesystem_changed() -> void:
	if _repository != null:
		_repository.request_refresh()


func _on_resource_saved(_resource: Resource) -> void:
	if _repository != null:
		_repository.request_refresh(true)


## Errors stay in the Git panel's existing status area. Editor actions never create
## toast notifications, including successful rollbacks and file-opening actions.
func _on_gutter_notice(message: String, is_error: bool) -> void:
	if is_error:
		_set_editor_status(message)


func _set_editor_status(message: String) -> void:
	if is_instance_valid(_panel):
		_panel.set_editor_status(message)


# --- Git Changes tab -------------------------------------------------------

func _create_changes_panel() -> void:
	_changes_panel = ChangesPanel.new()
	# A dock added with add_control_to_dock() takes its tab title from the
	# control's node name, so the visible label is set here.
	_changes_panel.name = CHANGES_TAB_TITLE
	_changes_panel.refresh_requested.connect(_on_refresh)
	_changes_panel.file_activated.connect(_on_change_file_activated)
	_changes_panel.set_settings(_settings)
	_apply_changes_tab_setting(bool(_settings.get("changes_tab_enabled", true)))


## Add the Git Changes tab to the very dock that currently hosts Inspector,
## Signals, and Groups. Godot lets users drag that dock to any slot, so the slot
## is resolved from the live editor layout instead of assuming a position.
func _attach_changes_dock() -> void:
	if not is_instance_valid(_changes_panel) or _changes_panel.get_parent() != null:
		return
	add_control_to_dock(_inspector_dock_slot(), _changes_panel)
	set_dock_tab_icon(_changes_panel, load("res://addons/git_source_control/icons/git.svg"))
	_changes_panel.show()


func _inspector_dock_slot() -> EditorPlugin.DockSlot:
	var base: Control = EditorInterface.get_base_control()
	if is_instance_valid(base):
		var container := _find_inspector_tab_container(base)
		if container != null:
			var container_name := str(container.name)
			if _DOCK_SLOT_BY_CONTAINER.has(container_name):
				return int(_DOCK_SLOT_BY_CONTAINER[container_name]) as EditorPlugin.DockSlot
	return INSPECTOR_DOCK_SLOT_FALLBACK


## The TabContainer whose tabs include "Inspector" and "Signals", or null.
func _find_inspector_tab_container(node: Node) -> TabContainer:
	if node is TabContainer:
		var tab_container := node as TabContainer
		var has_inspector := false
		var has_signals := false
		for index in range(tab_container.get_tab_count()):
			var title := tab_container.get_tab_title(index)
			if title == "Inspector":
				has_inspector = true
			elif title == "Signals":
				has_signals = true
		if has_inspector and has_signals:
			return tab_container
	for child in node.get_children():
		var found := _find_inspector_tab_container(child)
		if found != null:
			return found
	return null


func _apply_changes_tab_setting(enabled: bool) -> void:
	if not is_instance_valid(_changes_panel):
		return
	if enabled:
		_attach_changes_dock()
		_changes_panel.show()
	else:
		if _changes_panel.get_parent() != null:
			remove_control_from_docks(_changes_panel)
		_changes_panel.hide()


func _show_changes_tab() -> void:
	if not is_instance_valid(_changes_panel):
		_create_changes_panel()
	if not is_instance_valid(_changes_panel):
		return
	if _changes_panel.get_parent() == null:
		_attach_changes_dock()
	_changes_panel.show()
	_focus_changes_tab()


## Bring the Git Changes tab to the front of its dock. Godot has no public
## "show this dock tab" call, so the surrounding TabContainer is selected
## directly through its own public API.
func _focus_changes_tab() -> void:
	if not is_instance_valid(_changes_panel):
		return
	var node: Node = _changes_panel
	var container_child: Node = _changes_panel
	while node != null:
		if node is TabContainer:
			var tab_container := node as TabContainer
			for index in range(tab_container.get_tab_count()):
				var control := tab_container.get_tab_control(index)
				if control == container_child or control == _changes_panel:
					tab_container.current_tab = index
					return
		container_child = node
		node = node.get_parent()


func _on_change_file_activated(resource_path: String, line: int) -> void:
	open_file_in_editor(resource_path, line)


## Open a changed file in the Godot editor. Deleted files cannot be opened, so
## they are reported instead of silently doing nothing.
func open_file_in_editor(resource_path: String, line: int = 0) -> void:
	var normalized := resource_path.replace("\\", "/").simplify_path()
	if not normalized.begins_with("res://"):
		_set_editor_status("Only files inside this project can be opened.")
		return
	var disk_path := ProjectSettings.globalize_path(normalized)
	if not FileAccess.file_exists(disk_path):
		_set_editor_status("%s was deleted from the working tree, so it cannot be opened." % normalized)
		if is_instance_valid(_dock):
			_dock.navigate_to_path(normalized.get_base_dir() + "/")
		return
	var target_line := line
	if target_line <= 0 and is_instance_valid(_gutter_manager):
		var changed_lines: PackedInt32Array = _gutter_manager.get_changed_lines(normalized)
		if not changed_lines.is_empty():
			target_line = int(changed_lines[0])
	if not ResourceLoader.exists(normalized):
		_activate_file_in_filesystem(normalized)
		return
	var resource: Resource = load(normalized) as Resource
	if resource is Script:
		EditorInterface.edit_script(resource as Script, maxi(target_line, 0), 0, true)
		EditorInterface.set_main_screen_editor("Script")
	elif resource is Shader:
		if not _activate_file_in_filesystem(normalized):
			EditorInterface.edit_resource(resource)
	elif resource != null:
		EditorInterface.edit_resource(resource)
	else:
		_activate_file_in_filesystem(normalized)
		return
	if is_instance_valid(_dock):
		_dock.navigate_to_path(normalized.get_base_dir() + "/")


## Activate a file through Godot's native FileSystem dock. Unlike edit_resource,
## this opens shaders and text files in their actual editors instead of the
## Inspector. The same native activation path works in tree and list modes.
func _activate_file_in_filesystem(resource_path: String) -> bool:
	if not is_instance_valid(_dock):
		return false
	_dock.navigate_to_path(resource_path)
	EditorInterface.select_file(resource_path)
	for candidate in _dock.find_children("*", "Tree", true, false):
		var tree := candidate as Tree
		if not is_instance_valid(tree) or tree.get_root() == null:
			continue
		var item := _find_filesystem_tree_item(tree, resource_path)
		if item != null:
			tree.deselect_all()
			item.select(0)
			tree.emit_signal("item_activated")
			return true
	for candidate in _dock.find_children("*", "ItemList", true, false):
		var list := candidate as ItemList
		if not is_instance_valid(list):
			continue
		for index in range(list.get_item_count()):
			if _same_filesystem_path(str(list.get_item_metadata(index)), resource_path):
				list.select(index)
				list.emit_signal("item_activated", index)
				return true
	return false


func _find_filesystem_tree_item(tree: Tree, resource_path: String) -> TreeItem:
	var stack: Array[TreeItem] = [tree.get_root()]
	while not stack.is_empty():
		var item: TreeItem = stack.pop_back()
		if _same_filesystem_path(str(item.get_metadata(0)), resource_path):
			return item
		var child := item.get_first_child()
		while child != null:
			stack.append(child)
			child = child.get_next()
	return null


func _same_filesystem_path(left: String, right: String) -> bool:
	var normalized_left := left.replace("\\", "/").simplify_path().trim_suffix("/")
	var normalized_right := right.replace("\\", "/").simplify_path().trim_suffix("/")
	return normalized_left == normalized_right
