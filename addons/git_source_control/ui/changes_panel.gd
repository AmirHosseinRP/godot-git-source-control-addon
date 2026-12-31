@tool
extends VBoxContainer
## The "Git Changes" tab: one list of every modified, added, created, deleted,
## renamed, untracked, and conflicted file in this project.
##
## Clicking an entry opens the file in the Godot editor. Files that Git reports
## as deleted are still listed — Git knows about them even though the FileSystem
## dock no longer shows a file item — and are opened as a read-only notice.

signal refresh_requested
signal file_activated(resource_path: String, line: int)

const GitColors = preload("res://addons/git_source_control/ui/git_colors.gd")
const GitStatus = preload("res://addons/git_source_control/core/git_status.gd")

const _ALL_GROUP := 0
const _CONFLICT_GROUP := 1
const _MODIFIED_GROUP := 2
const _ADDED_GROUP := 3
const _DELETED_GROUP := 4
const _UNTRACKED_GROUP := 5

var _tree: Tree
var _summary: Label
var _filter: LineEdit
var _status_filter: OptionButton
var _show_ignored := false
var _dark_theme := true
var _snapshot: Dictionary = {}
var _entries: Array[Dictionary] = []
var _settings := {}
var _updating := false


func _ready() -> void:
	if name.is_empty() or name.begins_with("@"):
		name = "GitSourceControlChangesPanel"
	add_theme_constant_override("separation", 4)
	# Sized for a side dock, which is narrower and much taller than the bottom
	# panel this list used to live in.
	custom_minimum_size = Vector2(180, 120)
	_dark_theme = EditorInterface.get_editor_theme().get_color("font_color", "Editor").get_luminance() > 0.5

	# Two compact rows so the controls stay readable in a narrow side dock.
	var filter_row := HBoxContainer.new()
	filter_row.add_theme_constant_override("separation", 4)
	_filter = LineEdit.new()
	_filter.placeholder_text = "Filter changed files"
	_filter.clear_button_enabled = true
	_filter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_filter.text_changed.connect(_on_filter_changed)
	filter_row.add_child(_filter)
	var refresh := Button.new()
	refresh.tooltip_text = "Refresh Git status"
	refresh.icon = EditorInterface.get_editor_theme().get_icon("Reload", "EditorIcons")
	refresh.pressed.connect(_on_refresh_pressed)
	filter_row.add_child(refresh)
	add_child(filter_row)

	_status_filter = OptionButton.new()
	_status_filter.add_item("All changes", _ALL_GROUP)
	_status_filter.add_item("Conflicts", _CONFLICT_GROUP)
	_status_filter.add_item("Modified", _MODIFIED_GROUP)
	_status_filter.add_item("Added / Renamed", _ADDED_GROUP)
	_status_filter.add_item("Deleted", _DELETED_GROUP)
	_status_filter.add_item("Untracked", _UNTRACKED_GROUP)
	_status_filter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_filter.clip_text = true
	_status_filter.item_selected.connect(_on_filter_changed)
	add_child(_status_filter)

	# The summary gets its own full-width row: a side dock is narrow, and a
	# shared row squeezed this label down to nothing.
	_summary = Label.new()
	_summary.text = "Looking for a Git repository…"
	_summary.clip_text = true
	_summary.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_summary.add_theme_color_override("font_color", GitColors.secondary_text_color(_dark_theme))
	add_child(_summary)

	_tree = Tree.new()
	_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tree.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tree.hide_root = true
	_tree.columns = 2
	_tree.set_column_expand(0, true)
	_tree.set_column_expand(1, false)
	# Scale the status column with the editor font so a single status letter is
	# never clipped on high-DPI displays. Clipping must stay enabled: with
	# clipping disabled Godot 4.8 does not draw this column's text at all.
	var tree_font_size := _tree.get_theme_font_size("font_size")
	_tree.set_column_custom_minimum_width(1, maxi(48, int(ceil(float(tree_font_size) * 2.0))))
	_tree.set_column_clip_content(1, true)
	_tree.select_mode = Tree.SELECT_ROW
	_tree.allow_search = false
	_tree.tooltip_text = "Click a changed file to open it in the editor."
	_tree.item_activated.connect(_on_item_activated)
	_tree.item_mouse_selected.connect(_on_item_mouse_selected)
	_tree.add_theme_constant_override("v_separation", 0)
	add_child(_tree)


func set_settings(settings: Dictionary) -> void:
	_settings = settings.duplicate(true)
	_show_ignored = bool(settings.get("show_ignored", false))
	_rebuild()


func set_snapshot(snapshot: Dictionary) -> void:
	_snapshot = snapshot.duplicate(true)
	_dark_theme = EditorInterface.get_editor_theme().get_color("font_color", "Editor").get_luminance() > 0.5 if is_inside_tree() else _dark_theme
	_rebuild()


## The number of changed files currently listed (before the filter is applied).
func get_entry_count() -> int:
	return _entries.size()


## Every listed entry, in display order. Used by the editor integration tests.
func get_entries() -> Array[Dictionary]:
	return _entries.duplicate(true)


func _rebuild() -> void:
	if not is_instance_valid(_tree):
		return
	var previously_selected := _selected_path()
	_entries = _collect_entries()
	_tree.clear()
	var root := _tree.create_item()
	var shown := 0
	var current_filter := _current_filter_text()
	var group := _current_group()
	for entry in _entries:
		if not _entry_matches(entry, current_filter, group):
			continue
		var item := _tree.create_item(root)
		var resource_path := str(entry.get("path", ""))
		var display_path := _display_path(resource_path)
		var code := str(entry.get("display_code", ""))
		var color := GitColors.for_change_entry(entry, _dark_theme)
		item.set_text(0, display_path)
		item.set_custom_color(0, color)
		item.set_tooltip_text(0, "%s\n%s" % [resource_path, str(entry.get("description", ""))])
		item.set_metadata(0, entry)
		item.set_text(1, code)
		item.set_custom_color(1, color)
		item.set_text_alignment(1, HORIZONTAL_ALIGNMENT_RIGHT)
		item.set_tooltip_text(1, str(entry.get("description", "")))
		if resource_path == previously_selected:
			item.select(0)
		shown += 1
	_update_summary(shown)


func _collect_entries() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var files: Dictionary = _snapshot.get("files", {})
	for path in files:
		var raw: Dictionary = files[path]
		var entry: Dictionary = raw.duplicate(true)
		if bool(entry.get("ignored", false)) and not _show_ignored:
			continue
		var resource_path := str(entry.get("path", path))
		if not resource_path.begins_with("res://"):
			continue
		entry["path"] = resource_path
		entry["display_path"] = resource_path.trim_prefix("res://")
		result.append(entry)
	result.sort_custom(_entry_less)
	return result


## Conflicts first, then deleted, modified, added/renamed, untracked, ignored.
## Inside one group entries are sorted by path, like the FileSystem dock.
func _entry_less(left: Dictionary, right: Dictionary) -> bool:
	var left_rank := _status_rank(left)
	var right_rank := _status_rank(right)
	if left_rank != right_rank:
		return left_rank < right_rank
	return str(left.get("path", "")) < str(right.get("path", ""))


func _status_rank(entry: Dictionary) -> int:
	if bool(entry.get("conflict", false)):
		return 0
	if bool(entry.get("ignored", false)):
		return 5
	if bool(entry.get("untracked", false)):
		return 4
	match str(entry.get("display_code", "")).to_upper():
		"D":
			return 1
		"M", "T":
			return 2
		"A", "R", "C":
			return 3
		_:
			return 3


func _entry_matches(entry: Dictionary, filter_text: String, group: int) -> bool:
	if not filter_text.is_empty():
		var haystack := str(entry.get("path", "")).to_lower() + " " + str(entry.get("description", "")).to_lower()
		if not haystack.contains(filter_text):
			return false
	match group:
		_CONFLICT_GROUP:
			return bool(entry.get("conflict", false))
		_MODIFIED_GROUP:
			return str(entry.get("display_code", "")).to_upper() in ["M", "T"] and not bool(entry.get("conflict", false))
		_ADDED_GROUP:
			return str(entry.get("display_code", "")).to_upper() in ["A", "R", "C"] and not bool(entry.get("conflict", false))
		_DELETED_GROUP:
			return str(entry.get("display_code", "")).to_upper() == "D" and not bool(entry.get("conflict", false))
		_UNTRACKED_GROUP:
			return bool(entry.get("untracked", false))
		_:
			return true


func _update_summary(shown: int) -> void:
	if not is_instance_valid(_summary):
		return
	if not _snapshot.get("available", false):
		_summary.text = str(_snapshot.get("error", "Looking for a Git repository…"))
		_summary.add_theme_color_override("font_color", GitColors.warning_text_color(_dark_theme))
		_summary.modulate = Color.WHITE
		return
	var total := _entries.size()
	var word := "file" if total == 1 else "files"
	if total == 0:
		_summary.text = "No changed files"
	elif shown == total:
		_summary.text = "%d changed %s" % [total, word]
	else:
		_summary.text = "%d of %d %s" % [shown, total, word]
	_summary.add_theme_color_override("font_color", GitColors.secondary_text_color(_dark_theme))
	_summary.modulate = Color.WHITE


func _display_path(resource_path: String) -> String:
	var relative := resource_path.trim_prefix("res://")
	if relative.is_empty():
		return resource_path
	return relative


func _current_filter_text() -> String:
	return _filter.text.strip_edges().to_lower() if is_instance_valid(_filter) else ""


func _current_group() -> int:
	if not is_instance_valid(_status_filter) or _status_filter.selected < 0:
		return _ALL_GROUP
	return _status_filter.get_item_id(_status_filter.selected)


func _selected_path() -> String:
	if not is_instance_valid(_tree):
		return ""
	var item := _tree.get_selected()
	if item == null:
		return ""
	var entry: Dictionary = item.get_metadata(0)
	return str(entry.get("path", ""))


func _on_refresh_pressed() -> void:
	refresh_requested.emit()


func _on_filter_changed(_value: Variant = null) -> void:
	if not _updating:
		_rebuild()


func _on_item_activated() -> void:
	_emit_for_selected()


func _on_item_mouse_selected(_position: Vector2, mouse_button_index: int) -> void:
	if mouse_button_index == MOUSE_BUTTON_LEFT:
		_emit_for_selected()


func _emit_for_selected() -> void:
	var item := _tree.get_selected()
	if item == null:
		return
	var entry: Dictionary = item.get_metadata(0)
	if entry.is_empty():
		return
	file_activated.emit(str(entry.get("path", "")), 0)
