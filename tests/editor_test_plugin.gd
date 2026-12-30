@tool
extends EditorPlugin
## Real-editor integration tests, installed only in the runner's temporary project.
## This plugin deliberately exercises the add-on's existing private fields and
## native controls. Assertions cover native control state, visibility, and real
## draw callbacks without screenshots or pixel-paint assumptions. CodeEdit
## buffers are changed through selection + insert_text_at_caret, so the actual
## editor undo stack, rather than a replacement string, is tested.

const ADDON_CONFIG: String = "res://addons/git_source_control/plugin.cfg"
const MAIN_PLUGIN_DIRECTORY: String = "git_source_control"
const WATCHDOG_SECONDS: float = 25.0
const CLEAN_PATH: String = "res://scripts/clean.gd"
const CHANGED_PATH: String = "res://scripts/changed.gd"
const DELETED_LINES_PATH: String = "res://scripts/deleted_lines.gd"
const NEW_PATH: String = "res://scripts/new_file.gd"
const RESTORED_PATH: String = "res://scripts/restored.gd"
const IGNORED_PATH: String = "res://ignored.log"
const SHADER_PATH: String = "res://demo.gdshader"
const GitStatus = preload("res://addons/git_source_control/core/git_status.gd")

const CLEAN_TEXT: String = "extends RefCounted\n# CLEAN\nfunc value() -> String:\n\treturn \"clean\""
const CHANGED_BASELINE: String = "extends RefCounted\n# FIRST\nfunc first() -> String:\n\treturn \"first original\"\n# MIDDLE\nfunc middle() -> String:\n\treturn \"keep middle\"\n# LAST\nfunc last() -> String:\n\treturn \"last original\""
const CHANGED_WORKING: String = "extends RefCounted\n# FIRST\nfunc first() -> String:\n\treturn \"first working\"\n# MIDDLE\nfunc middle() -> String:\n\treturn \"keep middle\"\n# LAST\nfunc last() -> String:\n\treturn \"last working\""
const LIVE_FIRST_LINE: String = "\treturn \"first live\""
const LIVE_LAST_LINE: String = "\treturn \"last live\""
const LIVE_CHANGED_TEXT: String = "extends RefCounted\n# FIRST\nfunc first() -> String:\n\treturn \"first live\"\n# MIDDLE\nfunc middle() -> String:\n\treturn \"keep middle\"\n# LAST\nfunc last() -> String:\n\treturn \"last live\""
const ROLLED_BACK_CHANGED_TEXT: String = "extends RefCounted\n# FIRST\nfunc first() -> String:\n\treturn \"first original\"\n# MIDDLE\nfunc middle() -> String:\n\treturn \"keep middle\"\n# LAST\nfunc last() -> String:\n\treturn \"last live\""
const DELETED_LINES_BASELINE: String = "extends RefCounted\n# BEFORE deletion\nfunc before() -> String:\n\treturn \"before\"\n# REMOVE_THIS_LINE\nfunc after() -> String:\n\treturn \"after\""
const DELETED_LINES_WORKING: String = "extends RefCounted\n# BEFORE deletion\nfunc before() -> String:\n\treturn \"before\"\nfunc after() -> String:\n\treturn \"after\""
const UNTRACKED_TEXT: String = "extends RefCounted\n# NEW\nfunc new_value() -> String:\n\treturn \"untracked\""
const UNTRACKED_LIVE: String = "extends RefCounted\n# NEW LIVE\nfunc new_value() -> String:\n\treturn \"untracked\""
const RESTORED_TEXT: String = "extends RefCounted\n# RESTORED\nfunc value() -> String:\n\treturn \"restored\""
const RESTORED_WORKING: String = "extends RefCounted\n# RESTORED\nfunc value() -> String:\n\treturn \"temporarily changed\""
const SHADER_TEXT: String = "shader_type canvas_item;\n\nvoid fragment() {\n\tCOLOR = vec4(0.2, 0.5, 0.9, 1.0);\n}"
const SHADER_LIVE_LINE: String = "\tCOLOR = vec4(0.2, 0.5, 0.8, 1.0);"
const SHADER_LIVE_TEXT: String = "shader_type canvas_item;\n\nvoid fragment() {\n\tCOLOR = vec4(0.2, 0.5, 0.8, 1.0);\n}"

var _result_path: String = ""
var _assertions: int = 0
var _failures: Array[String] = []
var _phase: String = "startup"
var _fatal: bool = false
var _finished: bool = false
var _deadline_msec: int = 0
var _run_id: int = 0
var _plugin: EditorPlugin
var _repository: RefCounted
var _gutter_manager: Node
var _badges: Node
var _panel: Control
var _dialog: ConfirmationDialog
var _dock: FileSystemDock
var _script_editor: ScriptEditor
var _tree: Tree
var _list: ItemList
var _overlay: Control
var _refresh_count: int = 0
var _latest_snapshot: Dictionary = {}
var _filesystem_changed_count: int = 0
var _baseline_events: Array[Dictionary] = []
var _last_editor_status: String = ""
var _tree_originals: Dictionary = {}


func _enter_tree() -> void:
	# --import also starts EditorNode, but Godot strips the --import engine flag
	# from OS.get_cmdline_args(). Require an explicit user argument instead, so
	# only the actual editor process executes tests and creates the result file.
	if not OS.get_cmdline_user_args().has("--run-editor-integration"):
		return
	# Match the existing repository/status tests: initialize Godot 4.8's valid
	# String.chr(0) once on the main thread. Its known spurious Unicode-parser
	# diagnostic is suppressed only during that construction, never while actual
	# Git output is parsed. This keeps the captured editor output clean without
	# allowing any actual SCRIPT ERROR/ERROR or malformed Git status to pass.
	var messages_enabled: bool = Engine.print_error_messages
	Engine.print_error_messages = false
	GitStatus._nul_character()
	Engine.print_error_messages = messages_enabled
	# The runner's --quit-after 1800 is an iteration bound. Limit frame rate
	# here as well as in the generated project so it is also a useful wall bound.
	Engine.max_fps = 60
	_result_path = str(ProjectSettings.get_setting("git_source_control_test/result_path", "")).replace("\\", "/").simplify_path()
	if _result_path.is_empty() or not _result_path.is_absolute_path():
		printerr("EDITOR_TEST: configured result_path must be absolute")
		get_tree().quit(1)
		return
	_run_id += 1
	_deadline_msec = Time.get_ticks_msec() + int(WATCHDOG_SECONDS * 1000.0)
	call_deferred("_run")
	get_tree().create_timer(WATCHDOG_SECONDS, true, false, true).timeout.connect(_on_watchdog.bind(_run_id))


func _exit_tree() -> void:
	# The harness owns no worker threads, native controls, or Git repositories.
	# Its signal connections are explicitly released when EditorNode exits.
	if is_instance_valid(_repository):
		if _repository.refreshed.is_connected(_on_repository_refreshed):
			_repository.refreshed.disconnect(_on_repository_refreshed)
		if _repository.baseline_ready.is_connected(_on_baseline_ready):
			_repository.baseline_ready.disconnect(_on_baseline_ready)
	if is_instance_valid(_gutter_manager) and _gutter_manager.status_changed.is_connected(_on_editor_status_changed):
		_gutter_manager.status_changed.disconnect(_on_editor_status_changed)
	var filesystem: EditorFileSystem = EditorInterface.get_resource_filesystem()
	if is_instance_valid(filesystem) and filesystem.filesystem_changed.is_connected(_on_filesystem_changed):
		filesystem.filesystem_changed.disconnect(_on_filesystem_changed)


func _run() -> void:
	if not await _bootstrap():
		_finish()
		return
	await _test_repository_and_panel()
	if not _fatal:
		await _test_filesystem_badges()
	if not _fatal:
		await _test_clean_gutters_and_callback()
	if not _fatal:
		await _test_hover_and_rollback_popup()
	if not _fatal:
		await _test_live_diff_and_hunk_rollback()
	if not _fatal:
		await _test_deleted_line_rollback()
	if not _fatal:
		await _test_untracked_empty_baseline()
	if not _fatal:
		_test_shader_resource()
	if not _fatal:
		await _test_shader_editor_session_and_rollback()
	if not _fatal:
		await _test_panel_and_settings()
	if not _fatal:
		await _test_plugin_disable_and_reenable()
	_finish()


func _bootstrap() -> bool:
	_begin_phase("real editor bootstrap")
	await _wait_frames(3)
	var found: bool = await _wait_until(func() -> bool: return _find_main_plugin() != null, 6000, "main Git Source Control EditorPlugin appears under root/EditorNode")
	if not found:
		_fatal = true
		return false
	if not _bind_plugin_members():
		_fatal = true
		return false
	if not _expect(is_instance_valid(_script_editor) and _script_editor.is_inside_tree(), "EditorInterface returns the real ScriptEditor inside EditorNode"):
		_fatal = true
		return false
	_repository.refreshed.connect(_on_repository_refreshed)
	_repository.baseline_ready.connect(_on_baseline_ready)
	_gutter_manager.status_changed.connect(_on_editor_status_changed)
	EditorInterface.get_resource_filesystem().filesystem_changed.connect(_on_filesystem_changed)
	EditorInterface.get_resource_filesystem().scan()
	var ready: bool = await _wait_for_snapshot(func(snapshot: Dictionary) -> bool:
		return bool(snapshot.get("available", false)) and str(snapshot.get("branch", "")) == "main" and snapshot.get("files", {}).has(CHANGED_PATH)
	, 6000, "real repository discovery and status signals arrive in the editor")
	if not ready:
		_fatal = true
		return false
	_expect(_refresh_count > 0, "repository emits its real refreshed signal")
	_expect(_filesystem_changed_count > 0, "editor resource filesystem emits a real filesystem_changed signal after scan")
	return true


func _bind_plugin_members() -> bool:
	_plugin = _find_main_plugin()
	if not _expect(is_instance_valid(_plugin) and _plugin != self, "main add-on plugin is distinct from the test harness"):
		return false
	_repository = _plugin.get("_repository") as RefCounted
	_gutter_manager = _plugin.get("_gutter_manager") as Node
	_badges = _plugin.get("_filesystem_badges") as Node
	_panel = _plugin.get("_panel") as Control
	_dialog = _plugin.get("_settings_dialog") as ConfirmationDialog
	_dock = _plugin.get("_dock") as FileSystemDock
	_script_editor = EditorInterface.get_script_editor()
	var valid: bool = is_instance_valid(_repository) and is_instance_valid(_gutter_manager) \
			and is_instance_valid(_badges) and is_instance_valid(_panel) \
			and is_instance_valid(_dialog) and is_instance_valid(_dock)
	return _expect(valid, "real add-on repository, gutter manager, native badges, panel, settings dialog, and FileSystemDock are created")


func _find_main_plugin() -> EditorPlugin:
	var config := ConfigFile.new()
	if config.load(ADDON_CONFIG) != OK:
		return null
	var configured_script: String = str(config.get_value("plugin", "script", ""))
	var expected_path: String = ADDON_CONFIG.get_base_dir().path_join(configured_script).replace("\\", "/").simplify_path()
	var candidates: Array[Node] = []
	var editor_node: Node = null
	for child in get_tree().root.get_children():
		candidates.append(child)
		if str(child.name).contains("EditorNode"):
			editor_node = child
	if is_instance_valid(editor_node):
		candidates.append_array(editor_node.get_children())
	for candidate in candidates:
		var script: Script = candidate.get_script() as Script
		if script != null and script.resource_path.replace("\\", "/").simplify_path() == expected_path:
			return candidate as EditorPlugin
	return null


func _test_repository_and_panel() -> void:
	_begin_phase("repository status and source control panel")
	var snapshot: Dictionary = _repository.get_snapshot()
	_expect_equal(snapshot.get("available"), true, "repository is available")
	_expect_equal(snapshot.get("state"), "ready", "repository is ready")
	_expect_equal(snapshot.get("error"), "", "repository has no discovery/status error")
	_expect_equal(snapshot.get("branch"), "main", "real local repository is on main")
	_expect_equal(snapshot.get("detached"), false, "real repository has an attached HEAD")
	_expect_equal(snapshot.get("unborn"), false, "fixture has an actual commit")
	_expect_equal(snapshot.get("project_prefix"), "", "isolated project is the Git worktree root")
	_expect_equal(str(snapshot.get("repository_root", "")).replace("\\", "/").simplify_path().trim_suffix("/"), str(ProjectSettings.globalize_path("res://")).replace("\\", "/").simplify_path().trim_suffix("/"), "repository discovers the isolated source root, not the user's repository")
	_expect_controlled_statuses(snapshot, "initial real Git status")
	_expect_equal(_repository.get("_started"), true, "repository worker is started")
	_expect_equal(_repository.get("_runner").get("_running"), true, "real Git background runner is running")
	_expect(_panel.is_inside_tree() and _panel.get_parent() != null, "Git Source Control panel is created inside EditorNode")
	_expect_equal(_panel.name, "GitSourceControlPanel", "source control panel has its expected native node name")
	var branch_label: Label = _panel.get("_branch_label") as Label
	var status_label: Label = _panel.get("_status_label") as Label
	_expect(is_instance_valid(branch_label) and is_instance_valid(status_label), "source control panel creates branch and status labels")
	if is_instance_valid(branch_label):
		_expect_equal(branch_label.text, "Git · main", "source control panel displays the real main branch")
	if is_instance_valid(status_label):
		_expect(status_label.text.contains("4 changed files") and status_label.text.contains("Git index baseline"), "source control panel displays controlled count and index baseline; actual=" + status_label.text)
	_expect(is_instance_valid(_dialog) and _dialog.get_parent() == _panel, "settings dialog is created inside the real source control panel")
	if is_instance_valid(_dialog):
		_expect_equal((_dialog.get("_binary") as LineEdit).text, "git", "settings configure Git executable without error")
		_expect_equal((_dialog.get("_project_root") as LineEdit).text, "", "settings configure isolated project discovery without error")
		_expect_equal((_dialog.get("_interval") as SpinBox).value, 0.5, "settings configure the generated poll interval without error")
	print("EDITOR_TEST INFO: repository main; files=%d; native dock=%s" % [snapshot.get("files", {}).size(), _dock.get_class()])


func _test_filesystem_badges() -> void:
	_begin_phase("native filesystem badges and folder aggregation")
	_badges.call("_attach_views")
	var list_attached: bool = await _wait_until(func() -> bool:
		return _badges.get("_list") is ItemList and is_instance_valid(_badges.get("_overlay"))
	, 5000, "filesystem badges attach native FileSystemList and list overlay")
	_expect(_badges.get("_tree") is Tree, "filesystem_badges automatically attaches the real primary native dock Tree in Godot 4.8")
	if not (_badges.get("_tree") is Tree):
		# Automatic native attachment is expected and asserted above. If a future
		# regression removes it, keep independent editor coverage available with
		# this test-only fallback; it never replaces or suppresses that failure.
		var fallback_tree: Tree = _find_primary_native_tree()
		if not list_attached or not _expect(fallback_tree != null, "native FileSystemDock exposes its primary visible Tree for the test-only fallback"):
			printerr("EDITOR_TEST INFO: native attachment state: tree=%s list=%s overlay=%s; dock controls=%s" % [
				_describe_object(_badges.get("_tree")), _describe_object(_badges.get("_list")),
				_describe_object(_badges.get("_overlay")), _dock_control_dump(),
			])
			_fatal = true
			return
		_badges.set("_tree", fallback_tree)
		_badges.call("_update_tree")
		printerr("EDITOR_TEST REPRO: filesystem_badges._tree was null; test-only fallback assigned native dock Tree " + str(fallback_tree.name))
	elif not list_attached:
		_fatal = true
		return
	_tree = _badges.get("_tree") as Tree
	_list = _badges.get("_list") as ItemList
	_overlay = _badges.get("_overlay") as Control
	_expect(_tree.get_class() in ["Tree", "FileSystemTree"] and _tree.is_inside_tree(), "selected native dock tree is a real editor Tree, not a mock or hidden dialog tree")
	_expect(_list.is_class("FileSystemList"), "native dock list is actually FileSystemList, not a mock")
	_expect(_overlay.get_parent() == _list, "list badge overlay is attached as a child of native _list")
	_expect(_overlay.get("badges") == _badges, "native list overlay is connected to the actual filesystem_badges instance")
	_expect_equal(_badges.get("enabled"), true, "native filesystem badges are enabled")
	var scans_before: int = _filesystem_changed_count
	EditorInterface.get_resource_filesystem().scan()
	if not await _wait_until(func() -> bool: return _filesystem_changed_count > scans_before, 4000, "real filesystem scan signal reaches the running editor"):
		_fatal = true
		return
	_dock.navigate_to_path("res://scripts/")
	var native_ready: bool = await _wait_until(func() -> bool:
		return _tree.get_root() != null and _find_tree_item("res://scripts/") != null and _find_tree_item(CHANGED_PATH) != null and _find_tree_item(NEW_PATH) != null
	, 5000, "real native filesystem scan populates the selected dock Tree with controlled files")
	if not native_ready:
		printerr("EDITOR_TEST INFO: populated native tree state: " + _dock_control_dump())
		_fatal = true
		return
	_expand_native_tree()
	await _wait_frames(2)
	# Remove any decoration applied before the harness entered, allowing exact
	# original filename/suffix/overlay/color values to be captured from native UI.
	_badges.set_enabled(false)
	_badges.call("_update_tree")
	await _wait_frames(2)
	var required_paths: Array[String] = ["res://scripts/", CHANGED_PATH, NEW_PATH, CLEAN_PATH, RESTORED_PATH]
	for path in required_paths:
		var item: TreeItem = _find_tree_item(path)
		if not _expect(item != null, "native FileSystem tree contains " + path + "; text metadata=" + _tree_metadata_dump()):
			_fatal = true
			return
		_remember_tree_original(path, item)
	var ignored_item: TreeItem = _find_tree_item(IGNORED_PATH)
	if ignored_item != null:
		_remember_tree_original(IGNORED_PATH, ignored_item)
	else:
		print("EDITOR_TEST INFO: ignored.log is not listed by this native dock mode; its real Git status is checked after enabling ignored display")
	_badges.set_enabled(true)
	_badges.set_snapshot(_repository.get_snapshot())
	_badges.call("_update_tree")
	await _wait_frames(2)
	_expect_native_file_badge(CHANGED_PATH, "M", "modified")
	_expect_native_file_badge(NEW_PATH, "U", "untracked")
	_expect_original_tree_item(CLEAN_PATH, "clean file has no status decoration")
	var folder: TreeItem = _find_tree_item("res://scripts/")
	if _expect(folder != null, "affected native scripts folder remains present"):
		_expect_original_tree_item("res://scripts/", "folder filename/suffix/color are never rewritten", false)
		_expect(folder.get_icon_overlay(0) != null, "affected scripts folder has a native TreeItem icon_overlay")
	var snapshot: Dictionary = _repository.get_snapshot()
	_expect_equal(snapshot.get("directories", {}).get("res://scripts", {}).get("count"), 4, "affected folder aggregates modified, deleted, and untracked descendants")
	_expect_equal(snapshot.get("directories", {}).get("res://scripts", {}).get("statuses"), PackedStringArray(["deleted", "modified", "untracked"]), "folder aggregation retains every nonignored descendant status")
	_expect_equal(snapshot.get("directories", {}).get("res://scripts", {}).get("code"), "D", "folder aggregation uses documented deletion priority")
	if _list.get_item_count() > 0:
		_verify_native_list_metadata()
	await _test_clean_tree_restoration()
	print("EDITOR_TEST INFO: native tree/list attached; tree root=%s; list items=%d" % [str(_tree.get_root() != null), _list.get_item_count()])


func _verify_native_list_metadata() -> void:
	for path in [CHANGED_PATH, NEW_PATH]:
		var index: int = _find_list_item(path)
		if index >= 0:
			var expected_name: String = path.get_file()
			_expect_equal(_list.get_item_text(index), expected_name, "native list filename remains exact for " + path)
			var status: Dictionary = _badges.call("_list_path_status", index)
			_expect_equal(status.get("display_code"), "M" if path == CHANGED_PATH else "U", "native list resolves real Git status metadata for " + path)


func _test_clean_tree_restoration() -> void:
	_begin_phase("real modified-to-clean-to-restored filesystem badge transition")
	var original_disk: String = _read_disk(RESTORED_PATH)
	if not _expect_equal(original_disk, RESTORED_TEXT, "controlled restoration fixture starts with original disk content"):
		return
	var original_item: TreeItem = _find_tree_item(RESTORED_PATH)
	if not _expect(original_item != null, "native tree has the clean fixture before a real disk modification"):
		return
	_remember_tree_original(RESTORED_PATH, original_item)
	if not _write_disk(RESTORED_PATH, RESTORED_WORKING, "temporarily modify clean fixture on disk"):
		return
	var count_before: int = _refresh_count
	_repository.request_refresh(false)
	var modified: bool = await _wait_for_snapshot(func(snapshot: Dictionary) -> bool:
		return bool(snapshot.get("available", false)) and snapshot.get("files", {}).get(RESTORED_PATH, {}).get("display_code", "") == "M"
	, 4000, "real Git signal reports temporarily modified fixture", count_before)
	if not modified:
		return
	var filesystem: EditorFileSystem = EditorInterface.get_resource_filesystem()
	filesystem.scan()
	await _wait_frames(2)
	var decorated: bool = await _wait_until(func() -> bool:
		var item: TreeItem = _find_tree_item(RESTORED_PATH)
		return item != null and item.get_suffix(0) == "M"
	, 3000, "real repository refreshed signal applies native M suffix after disk modification")
	if not decorated:
		_badges.set_snapshot(_repository.get_snapshot())
		_badges.call("_update_tree")
	_expect_native_file_badge(RESTORED_PATH, "M", "temporarily modified clean fixture")
	if not _write_disk(RESTORED_PATH, original_disk, "restore controlled fixture to its exact committed disk content"):
		return
	count_before = _refresh_count
	_repository.request_refresh(false)
	var clean: bool = await _wait_for_snapshot(func(snapshot: Dictionary) -> bool:
		return bool(snapshot.get("available", false)) and not snapshot.get("files", {}).has(RESTORED_PATH) and not snapshot.get("files", {}).has("res://project.godot")
	, 4000, "real Git status becomes clean after fixture restoration", count_before)
	if not clean:
		return
	filesystem.scan()
	var restored: bool = await _wait_until(func() -> bool: return _tree_item_matches_original(RESTORED_PATH), 3000, "native tree badge is restored by the real clean repository signal")
	if not restored:
		_badges.set_snapshot(_repository.get_snapshot())
		_badges.call("_update_tree")
	_badges.set_snapshot(_repository.get_snapshot())
	_badges.call("_update_tree")
	_badges.call("_update_tree")
	_expect_original_tree_item(RESTORED_PATH, "restored clean file has its exact original filename, suffix, overlay, and color")
	var item: TreeItem = _find_tree_item(RESTORED_PATH)
	if item != null:
		_expect_equal(item.get_meta("_git_source_control_applied", false), false, "clean/restored native TreeItem is no longer marked as badge-applied")
	_expect_controlled_statuses(_repository.get_snapshot(), "status after clean/restored badge transition")


func _test_clean_gutters_and_callback() -> void:
	_begin_phase("ScriptEditor gutter attachment, baseline, custom draw, and scan idempotence")
	var context: Dictionary = await _open_script(CLEAN_PATH)
	if context.is_empty():
		_fatal = true
		return
	var editor: CodeEdit = context["editor"]
	var session: RefCounted = context["session"]
	_expect_baseline(session, CLEAN_TEXT, CLEAN_TEXT, CLEAN_PATH)
	_expect_diff(session.get("diff"), {}, {}, PackedStringArray(), "clean GDScript has an empty real Git diff")
	_expect_git_gutter(context, "clean editor")
	var current: ScriptEditorBase = _script_editor.get_current_editor()
	if _expect(current != null, "ScriptEditor exposes the actual ScriptEditorBase"):
		var has_edited_resource: bool = false
		for property in current.get_property_list():
			if str(property.get("name", "")) == "edited_resource":
				has_edited_resource = true
		_expect(not has_edited_resource, "Godot ScriptEditorBase has no edited_resource property, so GDScript discovery still uses the ordered open_scripts mapping")
	await _test_installed_custom_draw_callback()
	var clean_gutter_count: int = editor.get_gutter_count()
	await _wait_msec(450)
	for scan in range(3):
		_gutter_manager.call("_scan_editors")
		await _wait_frames(2)
	_expect_no_duplicate_gutter(editor, session, clean_gutter_count, "clean editor after automatic and repeated manual scans")
	print("EDITOR_TEST INFO: clean GDScript baseline and installed custom-draw callback checked")


func _test_installed_custom_draw_callback() -> void:
	_begin_phase("native custom gutter callback setup and validity")
	var probe := CodeEdit.new()
	probe.name = "GitGutterCallbackProbe"
	_gutter_manager.add_child(probe)
	# This is a new hidden native CodeEdit fixture, not an existing script tab.
	# Even its initial text uses the editor insertion API, preserving undo.
	probe.insert_text_at_caret(CLEAN_TEXT)
	_gutter_manager.call("_attach", probe, CLEAN_PATH)
	var probe_id: int = probe.get_instance_id()
	var sessions: Dictionary = _gutter_manager.get("_sessions") as Dictionary
	var session: RefCounted = sessions.get(probe_id) as RefCounted
	if _expect(session != null, "real GutterManager attaches a session to a native CodeEdit fixture"):
		_expect_equal(session.get("path"), CLEAN_PATH, "GutterManager installs gutter against the exact res:// path")
		var gutter: int = int(session.get("_gutter_index"))
		_expect(gutter >= 0 and gutter < probe.get_gutter_count(), "real CodeEdit receives a native gutter index")
		_expect_equal(probe.get_gutter_name(gutter), "git_source_control", "native CodeEdit gutter has the custom Git name")
		_expect_equal(probe.get_gutter_type(gutter), TextEdit.GUTTER_TYPE_CUSTOM, "native Git gutter uses GUTTER_TYPE_CUSTOM")
		_expect_equal(_count_named_gutters(probe, "git_source_control"), 1, "GutterManager adds exactly one custom gutter")
		# Godot 4.8 exposes set_gutter_custom_draw but no getter. Verify the
		# executed setup statement in the actual session plus the native custom
		# gutter properties and valid Callable; a headless subclass cannot prove
		# installation because GDScript resolves that native setter directly.
		var session_script: Script = session.get_script() as Script
		var source: String = str(session_script.get("source_code")) if session_script != null else ""
		_expect(source.contains("code_edit.set_gutter_custom_draw(_gutter_index, _draw_line)"), "GutterManager session setup installs _draw_line through native set_gutter_custom_draw")
		var callback: Callable = Callable(session, "_draw_line")
		_expect(callback.is_valid(), "configured native custom-draw Callable is valid")
		if callback.is_valid():
			_expect_equal(callback.get_object(), session, "native gutter callback targets the real gutter session")
			_expect_equal(callback.get_method(), "_draw_line", "native gutter callback is the actual _draw_line method")
			_invoke_draw_callback_safely(probe, session, gutter, "native custom gutter")
	_gutter_manager.call("_scan_editors")
	_expect(not sessions.has(probe_id), "normal manager scan disposes a non-open CodeEdit fixture without retaining a session")
	probe.queue_free()
	await _wait_frames(2)


func _test_hover_and_rollback_popup() -> void:
	_begin_phase("visible GDScript hover arrow and real rollback PopupMenu")
	var context: Dictionary = await _open_script(CHANGED_PATH)
	if context.is_empty():
		_fatal = true
		return
	var editor: CodeEdit = context["editor"]
	var session: RefCounted = context["session"]
	_expect_baseline(session, CHANGED_BASELINE, CHANGED_WORKING, CHANGED_PATH)
	_expect_diff(session.get("diff"), {
		3: {"kind": "modified", "hunk": 0},
		9: {"kind": "modified", "hunk": 1},
	}, {}, PackedStringArray(["modified", "modified"]), "controlled modified GDScript has both hoverable hunks")
	EditorInterface.set_main_screen_editor("Script")
	await _wait_frames(2)
	_expect(_script_editor.is_visible_in_tree(), "Script main screen is visible before the hover regression")
	_expect_git_gutter(context, "hover regression modified editor")
	if not _expect_equal(editor.text, CHANGED_WORKING, "hover regression starts with the exact controlled modified buffer"):
		return

	var hovered_line: int = 3
	var gutter: int = int(session.get("_gutter_index"))
	var line_rect: Rect2 = Rect2(
		Vector2(0.0, 0.0),
		Vector2(maxf(14.0, float(editor.get_gutter_width(gutter))), float(editor.get_line_height()))
	)
	# Populate the real session's visible-line map exactly as a native gutter
	# draw does before showing hover; no mouse-event or mock-control shortcut.
	session.call("_draw_line", hovered_line, gutter, line_rect)
	var hunk_index: int = int(session.call("_hunk_at_line", hovered_line))
	if not _expect(hunk_index >= 0, "controlled hover line has a real Git hunk"):
		return
	var text_before: String = editor.text
	session.call("_show_hover", hovered_line)
	var hover_line: int = int(session.get("_hover_line"))
	_expect_equal(hover_line, hovered_line, "_show_hover sets the requested controlled line")
	_expect(hover_line >= 0 and hover_line < editor.get_line_count(), "_show_hover leaves a valid hovered line inside the real CodeEdit")
	var hover_button: Button = session.get("_hover_button") as Button
	if not _expect(is_instance_valid(hover_button), "hover session owns a real native Button"):
		return
	_expect(hover_button.is_inside_tree() and hover_button.visible, "_show_hover shows the rollback Button flag inside the real editor tree")
	_expect(hover_button.is_visible_in_tree(), "_show_hover makes the rollback Button visible in the real ScriptEditor tree")
	_expect_equal(hover_button.z_index, 1, "rollback hover Button remains above the CodeEdit canvas with z_index=1")
	_expect_equal(hover_button.get_parent(), editor, "rollback hover Button is attached to the actual GDScript CodeEdit")
	_expect(hover_button.size.x > 0.0 and hover_button.size.y > 0.0, "shown hover Button has a real nonzero gutter hit area")
	var icon: Texture2D = hover_button.icon
	_expect(icon != null and icon.get_rid().is_valid(), "hover rollback arrow has a valid native texture RID")

	# Exercise both the hover branch of the native gutter callback and the icon
	# drawing helper itself. RenderingServer errors are failures of the runner.
	session.call("_draw_line", hovered_line, gutter, line_rect)
	var draw_icon: Callable = Callable(session, "_draw_rollback_icon")
	_expect(draw_icon.is_valid(), "real hover rollback icon draw callback is valid")
	if draw_icon.is_valid():
		draw_icon.call(editor.get_canvas_item(), line_rect, EditorInterface.get_editor_scale())

	var menu: PopupMenu = session.get("_menu") as PopupMenu
	if not _expect(is_instance_valid(menu) and menu.is_inside_tree(), "rollback session owns a real PopupMenu inside the editor tree"):
		return
	_expect_equal(menu.get_class(), "PopupMenu", "rollback menu is the native PopupMenu class")
	_expect_equal(menu.get_parent(), editor, "rollback PopupMenu is attached to the actual GDScript CodeEdit")
	menu.hide()
	session.call("_on_gutter_clicked", hovered_line, gutter)
	var opened: bool = await _wait_until(func() -> bool: return menu.visible, 2000, "gutter click opens the real rollback PopupMenu")
	_expect(opened, "_on_gutter_clicked makes the rollback PopupMenu visible")
	if opened:
		_expect_equal(menu.get_item_count(), 1, "rollback PopupMenu has its real single action")
		if menu.get_item_count() == 1:
			_expect(menu.get_item_text(0).contains("Rollback this change to Git index"), "rollback PopupMenu describes the real Git-index action; actual=" + menu.get_item_text(0))
		_expect_equal(int(session.get("_selected_hunk")), hunk_index, "open rollback PopupMenu selected the clicked Git hunk")
	_expect_equal(editor.text, text_before, "opening the real rollback PopupMenu does not change the GDScript buffer")
	await _wait_frames(2)
	_expect_equal(editor.text, text_before, "visible rollback PopupMenu still leaves the controlled buffer byte-for-byte unchanged")
	menu.hide()
	await _wait_frames(1)
	session.call("_clear_hover")
	_expect(not menu.visible, "rollback PopupMenu is hidden after the regression check")
	_expect(not hover_button.visible, "rollback hover Button is hidden again after the regression check")
	_expect_equal(int(session.get("_hover_line")), -1, "clearing the completed hover restores the no-hover state")
	_expect_equal(editor.text, text_before, "hiding the PopupMenu and hover Button does not change editor.text")
	_expect_equal(_read_disk(CHANGED_PATH), CHANGED_WORKING, "hover and rollback-menu checks never write the controlled GDScript on disk")


func _test_live_diff_and_hunk_rollback() -> void:
	_begin_phase("live unsaved CodeEdit diff and independently undoable hunk rollback")
	var context: Dictionary = await _open_script(CHANGED_PATH)
	if context.is_empty():
		_fatal = true
		return
	var editor: CodeEdit = context["editor"]
	var session: RefCounted = context["session"]
	_expect_baseline(session, CHANGED_BASELINE, CHANGED_WORKING, CHANGED_PATH)
	_expect_diff(session.get("diff"), {
		3: {"kind": "modified", "hunk": 0},
		9: {"kind": "modified", "hunk": 1},
	}, {}, PackedStringArray(["modified", "modified"]), "initial modified disk file has exact changed line markers")
	_expect_git_gutter(context, "modified editor")
	if not _expect_equal(editor.text, CHANGED_WORKING, "ScriptEditor loads the controlled modified disk buffer exactly"):
		return
	var request_id_before: int = int(session.get("_request_id"))
	if not _replace_buffer_line(editor, 3, LIVE_FIRST_LINE) or not _replace_buffer_line(editor, 9, LIVE_LAST_LINE):
		return
	_expect_equal(editor.text, LIVE_CHANGED_TEXT, "selection-based buffer insertions produce the exact unsaved text without assignment")
	_expect(editor.has_undo(), "selection-based CodeEdit edits preserve the actual undo stack")
	_expect(editor.get_saved_version() != editor.get_version(), "CodeEdit version records the live unsaved change")
	_expect_equal(_read_disk(CHANGED_PATH), CHANGED_WORKING, "live editor edits have not changed the disk file")
	await _wait_msec(250)
	var live_ready: bool = await _wait_until(func() -> bool:
		return session.get("_dirty") == false and session.get("diff") == {
			"hunks": session.get("diff").get("hunks", []),
			"line_markers": {3: {"kind": "modified", "hunk": 0}, 9: {"kind": "modified", "hunk": 1}},
			"deleted_markers": {},
			"truncated": false,
		}
	, 1500, "real GutterManager._process recomputes live unsaved diff after more than 0.2 seconds")
	_expect(live_ready, "live unsaved diff updates through actual editor process frames, not a manual recomputation")
	_expect_equal(editor.text, LIVE_CHANGED_TEXT, "live buffer remains unsaved and exact after debounce")
	_expect_diff(session.get("diff"), {
		3: {"kind": "modified", "hunk": 0},
		9: {"kind": "modified", "hunk": 1},
	}, {}, PackedStringArray(["modified", "modified"]), "live unsaved line_markers update independently of disk status")
	_expect_equal(int(session.get("_request_id")), request_id_before, "unsaved buffer editing does not require replacing the Git baseline")
	_expect_equal(session.get("_dirty"), false, "live diff debounce has completed")
	editor.set_caret_line(3, false)
	_expect_equal(_gutter_manager.call("_current_code_edit"), editor, "GutterManager finds the real active CodeEdit")
	var rollback: Dictionary = session.call("revert_hunk_at_line", 3)
	_expect_equal(rollback.get("ok"), true, "revert_hunk_at_line succeeds through the real editor session; error=" + str(rollback.get("error", "")))
	_expect_equal(rollback.get("error"), "", "successful hunk rollback has no error")
	_expect(str(rollback.get("message", "")).contains("Ctrl+Z"), "hunk rollback explains undo")
	_expect_equal(editor.text, ROLLED_BACK_CHANGED_TEXT, "rollback restores the original first hunk but preserves the unrelated live last-line edit")
	_expect_equal(editor.get_line(6), "\treturn \"keep middle\"", "unrelated middle function remains intact after per-hunk rollback")
	_expect_equal(editor.get_line(9), LIVE_LAST_LINE, "unrelated unsaved last-line edit remains intact after per-hunk rollback")
	_expect_diff(session.get("diff"), {9: {"kind": "modified", "hunk": 0}}, {}, PackedStringArray(["modified"]), "post-rollback diff contains only the remaining unrelated hunk")
	_expect(editor.has_undo(), "hunk rollback remains a native undoable CodeEdit operation")
	editor.undo()
	_expect_equal(editor.text, LIVE_CHANGED_TEXT, "code_edit.undo restores the exact buffer immediately before rollback")
	_expect(editor.has_redo(), "CodeEdit exposes redo after undoing rollback")
	await _wait_msec(200)
	_expect_diff(session.get("diff"), {3: {"kind": "modified", "hunk": 0}, 9: {"kind": "modified", "hunk": 1}}, {}, PackedStringArray(["modified", "modified"]), "undo also restores live diff for both unsaved hunks")
	editor.redo()
	_expect_equal(editor.text, ROLLED_BACK_CHANGED_TEXT, "code_edit.redo restores the exact hunk rollback")
	await _wait_msec(200)
	_expect_diff(session.get("diff"), {9: {"kind": "modified", "hunk": 0}}, {}, PackedStringArray(["modified"]), "redo restores the remaining unrelated-only diff")
	_expect_equal(_read_disk(CHANGED_PATH), CHANGED_WORKING, "rollback, undo, and redo never write or run destructive Git commands")


func _test_deleted_line_rollback() -> void:
	_begin_phase("deleted-line boundary marker and undoable rollback")
	var context: Dictionary = await _open_script(DELETED_LINES_PATH)
	if context.is_empty():
		_fatal = true
		return
	var editor: CodeEdit = context["editor"]
	var session: RefCounted = context["session"]
	_expect_baseline(session, DELETED_LINES_BASELINE, DELETED_LINES_WORKING, DELETED_LINES_PATH)
	_expect_diff(session.get("diff"), {}, {4: 0}, PackedStringArray(["deleted"]), "deleted content has no line marker and has exact deletion boundary line 4")
	var hunks: Array = session.get("diff").get("hunks", [])
	if _expect(hunks.size() == 1, "deleted-line test has exactly one native session hunk"):
		var hunk: Dictionary = hunks[0]
		_expect_equal(hunk.get("old_start"), 4, "deleted hunk starts at the committed line index")
		_expect_equal(hunk.get("new_start"), 4, "deleted hunk has the current insertion boundary")
		_expect_equal(hunk.get("old_lines"), PackedStringArray(["# REMOVE_THIS_LINE\n"]), "deleted hunk retains exact original content-line token, including its separating LF")
		_expect_equal(hunk.get("new_lines"), PackedStringArray(), "deleted hunk has no replacement lines")
	_expect_equal(_gutter_manager.call("_current_code_edit"), editor, "deleted-line fixture is the actual active CodeEdit")
	var rollback: Dictionary = session.call("revert_hunk_at_line", 4)
	_expect_equal(rollback.get("ok"), true, "deleted-line rollback succeeds; error=" + str(rollback.get("error", "")))
	_expect_equal(editor.text, DELETED_LINES_BASELINE, "deleted-line rollback restores the exact original line and surrounding text")
	_expect_diff(session.get("diff"), {}, {}, PackedStringArray(), "restored deleted line produces an empty native diff")
	_expect_equal(_read_disk(DELETED_LINES_PATH), DELETED_LINES_WORKING, "deleted-line rollback changes only the unsaved editor buffer")
	editor.undo()
	_expect_equal(editor.text, DELETED_LINES_WORKING, "undo restores the deleted-line buffer before rollback")
	await _wait_msec(200)
	_expect_diff(session.get("diff"), {}, {4: 0}, PackedStringArray(["deleted"]), "undo restores the real deletion marker")
	editor.redo()
	_expect_equal(editor.text, DELETED_LINES_BASELINE, "redo restores the deleted-line rollback")
	await _wait_msec(200)
	_expect_diff(session.get("diff"), {}, {}, PackedStringArray(), "redo clears the deletion marker")
	editor.undo()
	_expect_equal(editor.text, DELETED_LINES_WORKING, "deleted-line test leaves a reversible unsaved deletion buffer without saving it")


func _test_untracked_empty_baseline() -> void:
	_begin_phase("untracked GDScript empty baseline and safe added-line removal")
	var status_ready: bool = await _wait_for_snapshot(func(snapshot: Dictionary) -> bool:
		return bool(snapshot.get("available", false)) and snapshot.get("files", {}).get(NEW_PATH, {}).get("display_code", "") == "U"
	, 3000, "real repository discovers controlled untracked GDScript")
	if not status_ready:
		_fatal = true
		return
	var context: Dictionary = await _open_script(NEW_PATH)
	if context.is_empty():
		_fatal = true
		return
	var editor: CodeEdit = context["editor"]
	var session: RefCounted = context["session"]
	_expect_baseline(session, "", UNTRACKED_TEXT, NEW_PATH)
	_expect_equal(session.get("baseline_is_new"), true, "untracked file is explicitly identified as having no Git baseline")
	var status_text: String = str(session.call("get_status_text"))
	_expect(status_text.contains("no Git baseline"), "untracked gutter status explains the missing Git baseline; actual=" + status_text)
	var added_markers: Dictionary = {
		0: {"kind": "added", "hunk": 0}, 1: {"kind": "added", "hunk": 0},
		2: {"kind": "added", "hunk": 0}, 3: {"kind": "added", "hunk": 0},
	}
	_expect_diff(session.get("diff"), added_markers, {}, PackedStringArray(["added"]), "untracked empty baseline marks each actual added line")
	if not _replace_buffer_line(editor, 1, "# NEW LIVE"):
		return
	await _wait_msec(250)
	var live_text: String = editor.text
	_expect_equal(live_text, UNTRACKED_LIVE, "untracked buffer edit is a native undoable selection insertion")
	_expect_diff(session.get("diff"), added_markers, {}, PackedStringArray(["added"]), "untracked live diff updates against a stable empty baseline")
	var rollback: Dictionary = session.call("revert_hunk_at_line", 0)
	_expect_equal(rollback.get("ok"), true, "untracked added-line rollback succeeds; error=" + str(rollback.get("error", "")))
	_expect_equal(editor.text, "", "untracked rollback empties only the CodeEdit buffer against its empty Git baseline")
	_expect_equal(FileAccess.file_exists(ProjectSettings.globalize_path(NEW_PATH)), true, "untracked rollback never deletes the file on disk")
	_expect_equal(_read_disk(NEW_PATH), UNTRACKED_TEXT, "untracked disk contents remain exact and unmodified")
	_expect_equal(session.get("baseline_is_new"), true, "untracked empty baseline stays marked is_new after rollback")
	_expect_diff(session.get("diff"), {}, {}, PackedStringArray(), "empty untracked buffer has no added-line markers")
	editor.undo()
	_expect_equal(editor.text, UNTRACKED_LIVE, "undo recovers the untracked buffer before removal")
	await _wait_msec(200)
	_expect_diff(session.get("diff"), added_markers, {}, PackedStringArray(["added"]), "undo recovers empty-baseline added markers")
	editor.redo()
	_expect_equal(editor.text, "", "redo removes only the untracked editor buffer again")
	await _wait_msec(200)
	_expect_diff(session.get("diff"), {}, {}, PackedStringArray(), "redo clears untracked buffer markers")
	editor.undo()
	_expect_equal(editor.text, UNTRACKED_LIVE, "untracked test leaves the disk file intact and the unsaved buffer reversible")


func _test_shader_resource() -> void:
	_begin_phase("controlled shader import")
	var shader: Shader = load(SHADER_PATH) as Shader
	_expect(shader != null, "controlled .gdshader loads as a real Godot Shader resource")
	if shader != null:
		_expect_equal(shader.resource_path, SHADER_PATH, "controlled shader has the exact res:// path")
		_expect_equal(shader.get("code"), SHADER_TEXT, "controlled clean shader imports with exact source code")
	print("EDITOR_TEST INFO: controlled GDScripts and required clean .gdshader imported; native shader editor coverage follows")


func _test_shader_editor_session_and_rollback() -> void:
	_begin_phase("real ShaderTextEditor fallback discovery and undoable rollback")
	var shader: Shader = load(SHADER_PATH) as Shader
	if not _expect(shader != null and shader.resource_path == SHADER_PATH, "controlled shader is loaded for real native editing"):
		_fatal = true
		return
	_expect_equal(shader.get("code"), SHADER_TEXT, "shader resource starts with the exact controlled source")
	var gdscript_context: Dictionary = await _open_script(CHANGED_PATH)
	if gdscript_context.is_empty():
		_fatal = true
		return
	var gdscript_editor: CodeEdit = gdscript_context["editor"]
	var gdscript_text_before: String = gdscript_editor.text
	_expect_gdscript_open_scripts_mapping(CHANGED_PATH, gdscript_editor, "before opening the shader editor")

	EditorInterface.set_main_screen_editor("Script")
	await _wait_frames(2)
	_expect(_script_editor.is_visible_in_tree(), "Script main screen exposes the real ScriptEditor for shader editing")
	# In Godot 4.8 EditorInterface.edit_resource() targets InspectorDock rather
	# than opening a ShaderTextEditor. Activate the real native dock item so
	# its item_activated signal runs the same load_resource path as double-click.
	if not await _activate_controlled_file(SHADER_PATH):
		_fatal = true
		return
	EditorInterface.set_main_screen_editor("Script")
	var editor_ready: bool = await _wait_until(func() -> bool: return _find_visible_shader_text_editor() != null, 5000, "native Shader Editor dock opens demo.gdshader with a visible CodeEdit")
	if not editor_ready:
		_fatal = true
		return
	var shader_text_editor: ScriptEditorBase = _find_visible_shader_text_editor()
	if not _expect(shader_text_editor != null, "controlled shader has a real native ShaderTextEditor"):
		_fatal = true
		return
	var base: Control = shader_text_editor.get_base_editor()
	if not _expect(base is CodeEdit, "ShaderTextEditor exposes its real native CodeEdit"):
		_fatal = true
		return
	var shader_editor: CodeEdit = base as CodeEdit
	if not _expect_equal(shader_editor.text, SHADER_TEXT, "native shader CodeEdit initially contains the exact controlled shader"):
		_fatal = true
		return
	var fallback_path: String = str(_gutter_manager.call("_path_from_editor_name", shader_text_editor, shader_editor))
	if not _expect_equal(fallback_path, SHADER_PATH, "GutterManager fallback basename discovery resolves the actual demo.gdshader editor"):
		_fatal = true
		return
	shader_editor.grab_focus()
	await _wait_frames(1)
	var session_ready: bool = await _wait_until(func() -> bool:
		var sessions: Dictionary = _gutter_manager.get("_sessions") as Dictionary
		var current_session: RefCounted = sessions.get(shader_editor.get_instance_id()) as RefCounted
		return current_session != null and current_session.get("path") == SHADER_PATH and current_session.get("baseline_loaded") == true and current_session.get("_dirty") == false
	, 5000, "GutterManager fallback discovery attaches the shader CodeEdit and loads its real Git baseline")
	if not session_ready:
		_fatal = true
		return
	var sessions: Dictionary = _gutter_manager.get("_sessions") as Dictionary
	var session: RefCounted = sessions.get(shader_editor.get_instance_id()) as RefCounted
	_expect_baseline(session, SHADER_TEXT, SHADER_TEXT, SHADER_PATH)
	_expect_equal(session.get("baseline_is_new"), false, "committed shader has a real existing Git baseline")
	_expect_diff(session.get("diff"), {}, {}, PackedStringArray(), "clean native shader session starts with an empty Git diff")
	var shader_context: Dictionary = {"editor": shader_editor, "session": session}
	_expect_git_gutter(shader_context, "native shader editor")
	_expect_equal(_gutter_manager.call("_current_code_edit"), shader_editor, "GutterManager recognizes the actual current shader CodeEdit")

	# Opening a non-Script resource must not invalidate the existing ordered
	# open_scripts association for an already-open GDScript tab.
	_expect_gdscript_open_scripts_mapping(CHANGED_PATH, gdscript_editor, "while the native shader editor is current")
	_expect_equal(gdscript_editor.text, gdscript_text_before, "opening the shader editor does not modify the open GDScript buffer")

	if not _replace_buffer_line(shader_editor, 3, SHADER_LIVE_LINE):
		return
	_expect_equal(shader_editor.text, SHADER_LIVE_TEXT, "selection-based shader edit produces the exact harmless valid live buffer")
	_expect(shader_editor.has_undo(), "shader selection insertion uses the actual native undo stack")
	_expect_equal(_read_disk(SHADER_PATH), SHADER_TEXT, "live shader editing never writes demo.gdshader on disk")
	var live_ready: bool = await _wait_until(func() -> bool:
		var live_diff: Dictionary = session.get("diff") as Dictionary
		return session.get("_dirty") == false and live_diff.get("line_markers") == {
			3: {"kind": "modified", "hunk": 0},
		}
	, 2000, "native shader live edit debounces into the exact modified line marker")
	_expect(live_ready, "shader live diff updates through real editor process frames")
	_expect_diff(session.get("diff"), {
		3: {"kind": "modified", "hunk": 0},
	}, {}, PackedStringArray(["modified"]), "shader live buffer has the exact modified line marker")

	var rollback: Dictionary = session.call("revert_hunk_at_line", 3)
	if not _expect_equal(rollback.get("ok"), true, "native shader hunk rollback succeeds; error=" + str(rollback.get("error", ""))):
		return
	_expect_equal(rollback.get("error"), "", "successful shader rollback has no error")
	_expect(str(rollback.get("message", "")).contains("Ctrl+Z"), "shader rollback explains native undo")
	_expect_equal(shader_editor.text, SHADER_TEXT, "shader rollback restores the exact real Git baseline text")
	_expect_diff(session.get("diff"), {}, {}, PackedStringArray(), "rolled-back shader has no remaining line markers")
	_expect(shader_editor.has_undo(), "shader rollback is a native undoable CodeEdit operation")
	shader_editor.undo()
	_expect_equal(shader_editor.text, SHADER_LIVE_TEXT, "CodeEdit.undo restores the exact live shader buffer before rollback")
	_expect(shader_editor.has_redo(), "native shader undo exposes the rollback redo operation")
	await _wait_msec(200)
	_expect_diff(session.get("diff"), {
		3: {"kind": "modified", "hunk": 0},
	}, {}, PackedStringArray(["modified"]), "undoing shader rollback restores the modified line marker")

	# Undo the original harmless insertion too, leaving the shader clean without
	# saving or touching its controlled disk bytes.
	shader_editor.undo()
	_expect_equal(shader_editor.text, SHADER_TEXT, "second native undo removes the original harmless shader edit")
	await _wait_msec(200)
	_expect_diff(session.get("diff"), {}, {}, PackedStringArray(), "fully undone shader buffer returns to its clean baseline")
	_expect_equal(_read_disk(SHADER_PATH), SHADER_TEXT, "shader rollback and undo never modify the controlled disk file")

	var returned_context: Dictionary = await _open_script(CHANGED_PATH)
	if returned_context.is_empty():
		_fatal = true
		return
	var returned_editor: CodeEdit = returned_context["editor"]
	_expect_equal(returned_editor, gdscript_editor, "returning from shader editing recovers the same native GDScript CodeEdit")
	_expect_gdscript_open_scripts_mapping(CHANGED_PATH, returned_editor, "after returning from the shader editor")
	_expect_equal(_gutter_manager.call("_current_code_edit"), returned_editor, "GutterManager current CodeEdit returns to the controlled GDScript")
	var current_script: Script = _script_editor.get_current_script()
	_expect(current_script != null and current_script.resource_path == CHANGED_PATH, "ScriptEditor current GDScript returns to changed.gd after shader regression")
	print("EDITOR_TEST INFO: native shader fallback baseline, live diff, rollback/undo, and GDScript mapping checked")


func _test_panel_and_settings() -> void:
	_begin_phase("panel toggles and actual settings apply/save/configure round trip")
	var context: Dictionary = await _open_script(CHANGED_PATH)
	if context.is_empty():
		_fatal = true
		return
	var session: RefCounted = context["session"]
	var original_settings: Dictionary = _plugin.get("_settings").duplicate(true)
	var project_path: String = str(ProjectSettings.globalize_path("res://project.godot"))
	var original_project_text: String = _read_disk(project_path)
	if not _expect(not original_project_text.is_empty(), "isolated project.godot can be captured before settings writes"):
		return
	var gutter_toggle: CheckBox = _panel.get("_gutter_toggle") as CheckBox
	var filesystem_toggle: CheckBox = _panel.get("_filesystem_toggle") as CheckBox
	if not _expect(gutter_toggle != null and filesystem_toggle != null, "real source control panel has both native quick-setting CheckBoxes"):
		return
	gutter_toggle.button_pressed = false
	_expect_equal(_gutter_manager.get("gutters_enabled"), false, "panel gutter toggle disables the real GutterManager")
	_expect_equal(session.get("enabled"), false, "panel gutter toggle disables the actual open gutter session")
	gutter_toggle.button_pressed = true
	_expect_equal(_gutter_manager.get("gutters_enabled"), true, "panel gutter toggle re-enables the real GutterManager")
	if not await _wait_until(func() -> bool: return session.get("enabled") == true and session.get("baseline_loaded") == true, 4000, "enabled gutter session reloads its real baseline after panel toggle"):
		return
	_expect_equal((_panel.get("_gutter_toggle") as CheckBox).button_pressed, true, "panel gutter CheckBox remains consistent after apply_settings")
	filesystem_toggle.button_pressed = false
	_expect_equal(_badges.get("enabled"), false, "panel filesystem toggle disables actual native badges")
	_expect_original_tree_item(CHANGED_PATH, "disabling native badges restores original changed filename/suffix/overlay/color")
	var folder: TreeItem = _find_tree_item("res://scripts/")
	if folder != null:
		_expect_equal(folder.get_icon_overlay(0), _tree_originals.get("res://scripts/", {}).get("overlay"), "disabling native badges restores original folder overlay")
	filesystem_toggle.button_pressed = true
	_expect_equal(_badges.get("enabled"), true, "panel filesystem toggle re-enables actual native badges")
	_badges.set_snapshot(_repository.get_snapshot())
	_badges.call("_update_tree")
	_expect_native_file_badge(CHANGED_PATH, "M", "modified badge after filesystem toggle")
	_plugin.call("_show_settings")
	await _wait_frames(1)
	_dialog.hide()
	_dialog.call("configure", original_settings)
	_expect_equal((_dialog.get("_binary") as LineEdit).text, "git", "real settings dialog configures without error")
	_expect_equal((_dialog.get("_baseline") as OptionButton).selected, 0, "real settings dialog configures index baseline without error")
	(_dialog.get("_baseline") as OptionButton).select(1)
	(_dialog.get("_ignored") as CheckBox).button_pressed = true
	(_dialog.get("_untracked") as CheckBox).button_pressed = true
	(_dialog.get("_interval") as SpinBox).value = 1.0
	_dialog.call("_on_confirmed")
	_expect_equal(_plugin.get("_settings").get("baseline"), "head", "settings Apply signal configures HEAD baseline")
	_expect_equal(_repository.get("baseline"), "head", "settings Apply signal configures the real repository baseline")
	_expect_equal(_repository.get("include_ignored"), true, "settings Apply signal enables real ignored-file status")
	_expect_equal(_repository.get("show_untracked"), true, "settings preserve untracked support")
	_expect_equal(_repository.get("poll_interval"), 1.0, "settings Apply signal configures real repository polling")
	var saved_project_text: String = _read_disk(project_path)
	_expect(saved_project_text.contains("gutter/baseline=\"head\""), "actual plugin Settings.save_settings writes the changed project setting without error")
	var count_before: int = _refresh_count
	_repository.request_refresh(true)
	var configured: bool = await _wait_for_snapshot(func(snapshot: Dictionary) -> bool:
		return bool(snapshot.get("available", false)) and str(snapshot.get("baseline", "")) == "head" and snapshot.get("files", {}).has(IGNORED_PATH) and snapshot.get("files", {}).has(NEW_PATH)
	, 4000, "real repository refreshes HEAD baseline and newly enabled ignored status", count_before)
	if configured:
		_expect_file_status(_repository.get_snapshot(), IGNORED_PATH, "!", "!", "I", "enabled real ignored-file status")
		_badges.set_snapshot(_repository.get_snapshot())
		_badges.call("_update_tree")
		var ignored_item: TreeItem = _find_tree_item(IGNORED_PATH)
		if ignored_item != null:
			_expect_equal(ignored_item.get_text(0), _tree_originals.get(IGNORED_PATH, {}).get("text"), "ignored-file badge leaves the native filename exact")
			_expect_equal(ignored_item.get_suffix(0), "I", "enabled ignored-file status appears as native I suffix")
	# Settings really saved to the isolated project. Restore both the in-memory
	# settings and the exact generated fixture bytes so enable/disable tests and
	# the final real Git status remain deterministic and contain no project noise.
	_plugin.call("_apply_settings", original_settings)
	if not _write_disk(project_path, original_project_text, "restore exact isolated project.godot after actual settings round trip"):
		return
	_dialog.call("configure", original_settings)
	_panel.call("set_settings", original_settings)
	EditorInterface.get_resource_filesystem().scan()
	count_before = _refresh_count
	_repository.request_refresh(true)
	var restored: bool = await _wait_for_snapshot(func(snapshot: Dictionary) -> bool:
		return bool(snapshot.get("available", false)) and str(snapshot.get("baseline", "")) == "index" and not snapshot.get("files", {}).has(IGNORED_PATH) and not snapshot.get("files", {}).has("res://project.godot") and snapshot.get("files", {}).size() == 4
	, 4000, "original settings and exact fixture bytes restore deterministic real Git status", count_before)
	_expect(restored, "settings round trip completes with original index baseline and controlled repository status")
	if restored:
		_expect_controlled_statuses(_repository.get_snapshot(), "final deterministic status after settings round trip")
		_expect_equal(_repository.get("baseline"), "index", "original index baseline is restored")
		_expect_equal(_repository.get("include_ignored"), false, "original ignored-file display setting is restored")
		_expect_equal(_repository.get("show_untracked"), true, "original untracked support is restored")
		_expect_equal(_repository.get("poll_interval"), 0.5, "original poll interval is restored")


func _test_plugin_disable_and_reenable() -> void:
	_begin_phase("actual add-on shutdown, native-child cleanup, and re-enable")
	var original_project_text: String = _read_disk(str(ProjectSettings.globalize_path("res://project.godot")))
	var original_settings: Dictionary = _plugin.get("_settings").duplicate(true)
	var old_panel: Control = _panel
	var old_gutter_manager: Node = _gutter_manager
	var old_badges: Node = _badges
	var old_repository: RefCounted = _repository
	var old_overlay: Control = _overlay
	var old_changed_editor: CodeEdit = _editor_for_path(CHANGED_PATH)
	if not _expect(old_changed_editor != null, "cleanup test has the actual modified script CodeEdit"):
		return
	_expect_equal(_count_named_gutters(old_changed_editor, "git_source_control"), 1, "cleanup starts with exactly one Git gutter")
	EditorInterface.set_plugin_enabled(MAIN_PLUGIN_DIRECTORY, false)
	await _wait_frames(3)
	_expect_equal(EditorInterface.is_plugin_enabled(MAIN_PLUGIN_DIRECTORY), false, "real EditorInterface disables the main add-on by directory name")
	_expect(_find_main_plugin() == null, "disabled add-on is removed from root/EditorNode")
	_expect(not is_instance_valid(old_panel), "add-on exit frees its bottom source control panel")
	_expect(not is_instance_valid(old_gutter_manager), "add-on exit frees its gutter manager node")
	_expect(not is_instance_valid(old_badges), "add-on exit frees its filesystem_badges node")
	_expect_equal(old_repository.get("_started"), false, "add-on exit stops its repository worker")
	_expect_equal(old_repository.get("_runner"), null, "add-on exit joins and releases the real Git runner thread")
	_expect_equal(_count_named_gutters(old_changed_editor, "git_source_control"), 0, "add-on exit removes every Git gutter from open native CodeEdits")
	for path in [CHANGED_PATH, NEW_PATH, RESTORED_PATH, "res://scripts/"]:
		var item: TreeItem = _find_tree_item(path)
		if item != null and _tree_originals.has(path):
			_expect_original_tree_item(path, "add-on disable restores native tree decoration")
			_expect_equal(item.get_meta("_git_source_control_applied", false), false, "add-on disable clears the native badge-applied marker for " + path)
	var overlay_leaked: bool = is_instance_valid(old_overlay) and old_overlay.get_parent() == _list
	_expect(not overlay_leaked, "add-on disable removes ListBadgeOverlay from native FileSystemList; an orphaned native child survives plugin deletion otherwise")
	if overlay_leaked:
		# Keep independent re-enable and process-exit checks deterministic after
		# recording the real add-on defect. This is cleanup of an observed orphan
		# in the isolated editor, not a modification of add-on source code.
		_list.remove_child(old_overlay)
		old_overlay.queue_free()
		await _wait_frames(1)
	_repository.refreshed.disconnect(_on_repository_refreshed)
	_repository.baseline_ready.disconnect(_on_baseline_ready)
	EditorInterface.set_plugin_enabled(MAIN_PLUGIN_DIRECTORY, true)
	var reenabled: bool = await _wait_until(func() -> bool: return _find_main_plugin() != null, 4000, "real EditorInterface re-enables Git Source Control")
	if not _expect(reenabled, "main add-on returns after disable/enable cleanup"):
		_fatal = true
		return
	if not _bind_plugin_members():
		_fatal = true
		return
	_repository.refreshed.connect(_on_repository_refreshed)
	_repository.baseline_ready.connect(_on_baseline_ready)
	_gutter_manager.status_changed.connect(_on_editor_status_changed)
	_expect_equal(EditorInterface.is_plugin_enabled(MAIN_PLUGIN_DIRECTORY), true, "main add-on is enabled again")
	_expect_equal(_repository.get("_started"), true, "re-enabled add-on starts a fresh repository worker")
	_expect(_panel.is_inside_tree() and _panel.name == "GitSourceControlPanel", "re-enabled add-on creates a live source control panel")
	_expect(is_instance_valid(_badges.get("_overlay")) and _badges.get("_overlay").get_parent() == _list, "re-enabled add-on creates a fresh native list badge overlay")
	_expect_equal(get_tree().root.find_children("GitSourceControlPanel", "Control", true, false).size(), 1, "re-enable does not duplicate the source control panel")
	# EditorNode can persist the enabled-plugin list after set_plugin_enabled
	# returns. Let those queued writes finish before restoring exact fixture bytes.
	await _wait_frames(3)
	if not await _write_disk(str(ProjectSettings.globalize_path("res://project.godot")), original_project_text, "restore isolated project bytes after EditorInterface plugin enable/disable persistence"):
		return
	_plugin.call("_apply_settings", original_settings)
	if not await _write_disk(str(ProjectSettings.globalize_path("res://project.godot")), original_project_text, "preserve exact isolated fixture bytes after re-enabled settings configure"):
		return
	await _wait_frames(3)
	_expect_equal(_read_disk(str(ProjectSettings.globalize_path("res://project.godot"))), original_project_text, "queued EditorNode plugin persistence does not overwrite restored fixture bytes")
	EditorInterface.get_resource_filesystem().scan()
	_repository.request_refresh(true)
	var ready: bool = await _wait_for_snapshot(func(snapshot: Dictionary) -> bool:
		return bool(snapshot.get("available", false)) and str(snapshot.get("branch", "")) == "main" and snapshot.get("files", {}).size() == 4 and not snapshot.get("files", {}).has("res://project.godot")
	, 4000, "re-enabled real repository discovers main and the exact controlled status set")
	_expect(ready, "re-enabled add-on completes real repository discovery and controlled status refresh")
	if not ready:
		return
	var context: Dictionary = await _open_script(CHANGED_PATH)
	if not context.is_empty():
		_expect_git_gutter(context, "re-enabled modified editor")
		_expect_baseline(context["session"], CHANGED_BASELINE, context["editor"].text, CHANGED_PATH)
	await _wait_frames(2)


func _open_script(path: String) -> Dictionary:
	var script: Script = load(path) as Script
	if not _expect(script != null and script.resource_path == path, "controlled GDScript loads at exact " + path):
		return {}
	EditorInterface.edit_script(script, 0, 0, true)
	await _wait_frames(2)
	if is_instance_valid(_gutter_manager):
		_gutter_manager.call("_scan_editors")
	var ready: bool = await _wait_until(func() -> bool:
		var code_edit: CodeEdit = _editor_for_path(path)
		if code_edit == null or not is_instance_valid(_gutter_manager):
			return false
		var sessions: Dictionary = _gutter_manager.get("_sessions") as Dictionary
		var session: RefCounted = sessions.get(code_edit.get_instance_id()) as RefCounted
		return session != null and session.get("path") == path and session.get("baseline_loaded") == true and session.get("_dirty") == false
	, 5000, "actual ScriptEditor opens " + path + " and GutterManager maps its CodeEdit by ordered open_scripts")
	if not ready:
		return {}
	var editor: CodeEdit = _editor_for_path(path)
	var sessions: Dictionary = _gutter_manager.get("_sessions") as Dictionary
	var session: RefCounted = sessions.get(editor.get_instance_id()) as RefCounted
	var current_script: Script = _script_editor.get_current_script()
	_expect(current_script != null and current_script.resource_path == path, "EditorInterface.edit_script makes the exact controlled GDScript current")
	return {"editor": editor, "session": session}


func _expect_gdscript_open_scripts_mapping(path: String, expected_editor: CodeEdit, label: String) -> void:
	var editors: Array = _script_editor.get_open_script_editors()
	var scripts: Array = _script_editor.get_open_scripts()
	var script_index: int = -1
	for index in range(scripts.size()):
		var resource: Resource = scripts[index] as Resource
		if resource != null and resource.resource_path.replace("\\", "/").simplify_path() == path:
			script_index = index
			break
	if not _expect(script_index >= 0 and script_index < editors.size(), label + ": ordered open_scripts contains the exact GDScript with a corresponding editor"):
		return
	var base_editor: ScriptEditorBase = editors[script_index] as ScriptEditorBase
	if not _expect(base_editor != null, label + ": corresponding open-script editor is a real ScriptEditorBase"):
		return
	_expect_equal(base_editor.get_base_editor(), expected_editor, label + ": ordered GDScript entry maps to the actual expected CodeEdit")
	_expect_equal(_editor_for_path(path), expected_editor, label + ": path-based GDScript lookup remains intact")
	var sessions: Dictionary = _gutter_manager.get("_sessions") as Dictionary
	var session: RefCounted = sessions.get(expected_editor.get_instance_id()) as RefCounted
	_expect(session != null and session.get("path") == path, label + ": mapped GDScript keeps its exact gutter-session path")


func _editor_for_path(path: String) -> CodeEdit:
	if not is_instance_valid(_script_editor):
		return null
	var editors: Array = _script_editor.get_open_script_editors()
	var scripts: Array = _script_editor.get_open_scripts()
	for index in range(mini(editors.size(), scripts.size())):
		var resource: Resource = scripts[index] as Resource
		var base_editor: ScriptEditorBase = editors[index] as ScriptEditorBase
		if resource != null and base_editor != null and resource.resource_path.replace("\\", "/").simplify_path() == path:
			var base: Control = base_editor.get_base_editor()
			if base is CodeEdit:
				return base as CodeEdit
	return null


func _expect_baseline(session: RefCounted, original: String, buffer: String, path: String) -> void:
	if not _expect(session != null, "gutter session exists for " + path):
		return
	_expect_equal(session.get("path"), path, "gutter session has exact res:// path " + path)
	_expect_equal(session.get("baseline_loaded"), true, "Git baseline is loaded for " + path)
	_expect_equal(session.get("baseline_is_new"), original.is_empty(), "baseline new-file flag is exact for " + path)
	_expect_equal(session.get("baseline_error"), "", "Git baseline has no error for " + path)
	_expect_equal(session.get("original_text"), original, "real Git baseline text is exact for " + path)
	var editor: CodeEdit = session.get("code_edit") as CodeEdit
	_expect(editor != null and editor.text == buffer, "actual CodeEdit buffer is exact for " + path)


func _expect_git_gutter(context: Dictionary, label: String) -> void:
	var editor: CodeEdit = context["editor"]
	var session: RefCounted = context["session"]
	var gutter: int = int(session.get("_gutter_index"))
	_expect(gutter >= 0 and gutter < editor.get_gutter_count(), label + ": real CodeEdit has a valid Git gutter index")
	_expect_equal(editor.get_gutter_name(gutter), "git_source_control", label + ": native gutter name is exact")
	_expect_equal(editor.get_gutter_type(gutter), TextEdit.GUTTER_TYPE_CUSTOM, label + ": native gutter type is custom")
	_expect_equal(editor.is_gutter_drawn(gutter), true, label + ": native Git gutter is enabled")
	_expect_equal(editor.is_gutter_clickable(gutter), true, label + ": native Git gutter is clickable")
	_expect(editor.get_gutter_width(gutter) > 0, label + ": native Git gutter has a nonzero configured width")
	_expect_equal(_count_named_gutters(editor, "git_source_control"), 1, label + ": exactly one named Git gutter exists")
	_invoke_draw_callback_safely(editor, session, gutter, label)


func _invoke_draw_callback_safely(editor: CodeEdit, session: RefCounted, gutter: int, label: String) -> void:
	var callback: Callable = Callable(session, "_draw_line")
	_expect(callback.is_valid(), label + ": real session's custom-draw callback is valid")
	if not callback.is_valid():
		return
	_expect_equal(callback.get_method(), "_draw_line", label + ": custom-draw callback has the actual _draw_line method")
	var session_script: Script = session.get_script() as Script
	var source: String = str(session_script.get("source_code")) if session_script != null else ""
	var missing_engine_api: bool = not editor.has_method("get_text_canvas_item") and source.contains("get_text_canvas_item")
	_expect(not missing_engine_api, label + ": _draw_line uses a canvas API present in Godot 4.8; CodeEdit lacks get_text_canvas_item, while Control.get_canvas_item is available")
	if missing_engine_api:
		# If a future regression reintroduces get_text_canvas_item, record that
		# exact API defect without deliberately producing a SCRIPT ERROR. The
		# current callback uses Control.get_canvas_item and is really invoked below.
		return
	callback.call(0, gutter, Rect2(0, 0, 14, 18))


func _expect_no_duplicate_gutter(editor: CodeEdit, session: RefCounted, original_count: int, label: String) -> void:
	_expect_equal(editor.get_gutter_count(), original_count, label + ": total native gutter count stays stable")
	_expect_equal(_count_named_gutters(editor, "git_source_control"), 1, label + ": custom Git gutter is not duplicated")
	_expect_equal(_connection_count(editor, "gutter_clicked", Callable(session, "_on_gutter_clicked")), 1, label + ": gutter click callback is connected once")
	_expect_equal(_connection_count(editor, "text_changed", Callable(session, "_on_text_changed")), 1, label + ": text-change callback is connected once")


func _expect_diff(value: Variant, line_markers: Dictionary, deleted_markers: Dictionary, hunk_kinds: PackedStringArray, label: String) -> void:
	if not _expect(typeof(value) == TYPE_DICTIONARY, label + ": diff is a Dictionary"):
		return
	var diff: Dictionary = value
	_expect_equal(diff.get("line_markers"), line_markers, label + ": exact line_markers")
	_expect_equal(diff.get("deleted_markers"), deleted_markers, label + ": exact deleted_markers")
	_expect_equal(diff.get("truncated"), false, label + ": diff is not truncated")
	var hunks: Array = diff.get("hunks", [])
	_expect_equal(hunks.size(), hunk_kinds.size(), label + ": exact hunk count")
	for index in range(mini(hunks.size(), hunk_kinds.size())):
		var hunk: Dictionary = hunks[index]
		_expect_equal(hunk.get("kind"), hunk_kinds[index], label + ": hunk kind %d" % index)


func _replace_buffer_line(editor: CodeEdit, line: int, replacement: String) -> bool:
	if not _expect(line >= 0 and line < editor.get_line_count(), "selection insertion line is inside actual CodeEdit buffer"):
		return false
	editor.remove_secondary_carets()
	editor.select(line, 0, line, editor.get_line(line).length())
	editor.insert_text_at_caret(replacement)
	editor.deselect()
	return true


func _expect_controlled_statuses(snapshot: Dictionary, label: String) -> void:
	var files: Dictionary = snapshot.get("files", {})
	_expect_equal(snapshot.get("changed_count"), 4, label + ": changed_count excludes ignored.log")
	_expect_equal(files.size(), 4, label + ": exactly four controlled nonignored file statuses")
	var paths: Array = files.keys()
	paths.sort()
	_expect_equal(paths, [CHANGED_PATH, DELETED_LINES_PATH, NEW_PATH, "res://scripts/to_delete.gd"], label + ": exact controlled status paths")
	_expect_file_status(snapshot, CHANGED_PATH, " ", "M", "M", label + " modified")
	_expect_file_status(snapshot, NEW_PATH, "?", "?", "U", label + " untracked")
	_expect_file_status(snapshot, "res://scripts/to_delete.gd", " ", "D", "D", label + " deleted")
	_expect_file_status(snapshot, DELETED_LINES_PATH, " ", "M", "M", label + " deleted-line file")
	_expect(not files.has(IGNORED_PATH), label + ": ignored file is excluded while show_ignored=false")
	_expect(FileAccess.file_exists(ProjectSettings.globalize_path(IGNORED_PATH)), label + ": controlled ignored file really exists on disk")
	var directories: Dictionary = snapshot.get("directories", {})
	var directory_paths: Array = directories.keys()
	directory_paths.sort()
	_expect_equal(directory_paths, ["res://", "res://scripts"], label + ": exact affected ancestor directories")
	for path in ["res://", "res://scripts"]:
		_expect_equal(directories.get(path, {}).get("count"), 4, label + ": folder aggregation count for " + path)
		_expect_equal(directories.get(path, {}).get("statuses"), PackedStringArray(["deleted", "modified", "untracked"]), label + ": aggregated status kinds for " + path)
		_expect_equal(directories.get(path, {}).get("code"), "D", label + ": deletion-priority directory code for " + path)


func _expect_file_status(snapshot: Dictionary, path: String, index_code: String, worktree_code: String, display_code: String, label: String) -> void:
	var files: Dictionary = snapshot.get("files", {})
	if not _expect(files.has(path), label + ": status exists for " + path):
		return
	var entry: Dictionary = files[path]
	_expect_equal(entry.get("index_code"), index_code, label + ": real index_code")
	_expect_equal(entry.get("worktree_code"), worktree_code, label + ": real worktree_code")
	_expect_equal(entry.get("display_code"), display_code, label + ": real display_code")
	_expect_equal(entry.get("orig_path"), "", label + ": no unexpected rename origin")
	_expect_equal(entry.get("untracked"), display_code == "U", label + ": untracked flag")
	_expect_equal(entry.get("ignored"), display_code == "I", label + ": ignored flag")


func _expect_native_file_badge(path: String, code: String, label: String) -> void:
	var item: TreeItem = _find_tree_item(path)
	if not _expect(item != null, label + ": native tree file exists " + path):
		return
	var original: Dictionary = _tree_originals.get(path, {})
	_expect_equal(item.get_text(0), original.get("text"), label + ": TreeItem filename remains byte-for-byte original")
	_expect_equal(item.get_suffix(0), code, label + ": native status suffix is " + code)
	_expect(item.get_suffix(0).contains(code), label + ": suffix contains requested status code")
	_expect_equal(item.get_custom_color(0) != original.get("color"), true, label + ": modified native text color actually changes")


func _remember_tree_original(path: String, item: TreeItem) -> void:
	_tree_originals[path] = {
		"text": item.get_text(0),
		"suffix": item.get_suffix(0),
		"overlay": item.get_icon_overlay(0),
		"color": item.get_custom_color(0),
	}


func _tree_item_matches_original(path: String) -> bool:
	var item: TreeItem = _find_tree_item(path)
	if item == null:
		return false
	var original: Dictionary = _tree_originals.get(path, {})
	return item.get_text(0) == original.get("text") and item.get_suffix(0) == original.get("suffix") \
			and item.get_custom_color(0) == original.get("color") and item.get_icon_overlay(0) == original.get("overlay")


func _expect_original_tree_item(path: String, label: String, check_overlay: bool = true) -> void:
	var item: TreeItem = _find_tree_item(path)
	if not _expect(item != null, label + ": native tree item exists " + path):
		return
	var original: Dictionary = _tree_originals.get(path, {})
	_expect_equal(item.get_text(0), original.get("text"), label + ": exact original native filename")
	_expect_equal(item.get_suffix(0), original.get("suffix"), label + ": exact original native status suffix")
	if check_overlay:
		_expect_equal(item.get_icon_overlay(0), original.get("overlay"), label + ": exact original native icon_overlay")
	_expect_equal(item.get_custom_color(0), original.get("color"), label + ": exact original native custom color")


func _find_tree_item(path: String) -> TreeItem:
	if not is_instance_valid(_tree) or _tree.get_root() == null:
		return null
	var stack: Array[TreeItem] = [_tree.get_root()]
	while not stack.is_empty():
		var item: TreeItem = stack.pop_back()
		if _same_metadata_path(str(item.get_metadata(0)), path):
			return item
		var child: TreeItem = item.get_first_child()
		while child != null:
			stack.append(child)
			child = child.get_next()
	return null


func _find_list_item(path: String) -> int:
	if not is_instance_valid(_list):
		return -1
	for index in range(_list.get_item_count()):
		if _same_metadata_path(str(_list.get_item_metadata(index)), path):
			return index
	return -1


func _activate_controlled_file(path: String) -> bool:
	if not _expect(is_instance_valid(_dock) and is_instance_valid(_tree), "native dock and file tree are available for controlled file activation"):
		return false
	_dock.navigate_to_path(path)
	await _wait_frames(2)
	var ready: bool = await _wait_until(func() -> bool:
		return _find_tree_item(path) != null or _find_list_item(path) >= 0
	, 3000, "native file system dock locates controlled file " + path)
	if not ready:
		return false
	var item: TreeItem = _find_tree_item(path)
	if item != null:
		_tree.deselect_all()
		item.select(0)
		_tree.emit_signal("item_activated")
	else:
		var index: int = _find_list_item(path)
		if not _expect(index >= 0, "native file list contains controlled file " + path):
			return false
		_list.select(index)
		_list.emit_signal("item_activated", index)
	return true


func _same_metadata_path(left: String, right: String) -> bool:
	var normalized_left: String = left.replace("\\", "/").simplify_path()
	var normalized_right: String = right.replace("\\", "/").simplify_path()
	if normalized_left != "res://":
		normalized_left = normalized_left.trim_suffix("/")
	if normalized_right != "res://":
		normalized_right = normalized_right.trim_suffix("/")
	return normalized_left == normalized_right


func _expand_native_tree() -> void:
	if not is_instance_valid(_tree) or _tree.get_root() == null:
		return
	var stack: Array[TreeItem] = [_tree.get_root()]
	while not stack.is_empty():
		var item: TreeItem = stack.pop_back()
		item.set_collapsed(false)
		var child: TreeItem = item.get_first_child()
		while child != null:
			stack.append(child)
			child = child.get_next()


func _tree_metadata_dump() -> String:
	if not is_instance_valid(_tree) or _tree.get_root() == null:
		return "<no native tree root>"
	var paths: PackedStringArray = PackedStringArray()
	var stack: Array[TreeItem] = [_tree.get_root()]
	while not stack.is_empty() and paths.size() < 80:
		var item: TreeItem = stack.pop_back()
		paths.append(str(item.get_metadata(0)))
		var child: TreeItem = item.get_first_child()
		while child != null:
			stack.append(child)
			child = child.get_next()
	return ", ".join(paths)


func _find_primary_native_tree() -> Tree:
	if not is_instance_valid(_dock):
		return null
	# In the supplied Godot 4.8 build the actual file tree is a native Tree,
	# not a ClassDB FileSystemTree, and its generated name is @Tree@<id>. The
	# first visible Tree in this dock is the primary file tree; the create-script
	# and resource dialogs' Tree instances are hidden. Root metadata is checked
	# after the real filesystem scan below, so this is not a mock replacement.
	for node in _dock.find_children("*", "Tree", true, false):
		if node.is_class("FileSystemTree"):
			return node as Tree
	for node in _dock.find_children("*", "Tree", true, false):
		if node.get_class() == "Tree" and node.is_visible_in_tree():
			return node as Tree
	return null


func _find_visible_shader_text_editor() -> ScriptEditorBase:
	var base_control: Control = EditorInterface.get_base_control()
	if not is_instance_valid(base_control):
		return null
	for node in base_control.find_children("*", "ShaderTextEditor", true, false):
		var editor: ScriptEditorBase = node as ScriptEditorBase
		if editor == null:
			continue
		var base: Control = editor.get_base_editor()
		if base is CodeEdit and base.is_visible_in_tree():
			return editor
	return null


func _describe_object(value: Variant) -> String:
	if value == null:
		return "null"
	if not is_instance_valid(value):
		return "<freed>"
	var object: Object = value as Object
	if object is Node:
		var node: Node = object as Node
		return "%s(name=%s,class=%s,inside_tree=%s,children=%d)" % [node, str(node.name), node.get_class(), node.is_inside_tree(), node.get_child_count()]
	if object is Resource:
		var resource: Resource = object as Resource
		return str(object) + ":" + object.get_class() + ":path=" + resource.resource_path
	return str(object) + ":" + object.get_class()


func _dock_control_dump() -> String:
	if not is_instance_valid(_dock):
		return "<no dock>"
	var descriptions: PackedStringArray = PackedStringArray()
	for node in _dock.find_children("*", "Control", true, false):
		if node is Tree or node is ItemList or str(node.name).to_lower().contains("file"):
			var detail: String = "%s:%s:%s" % [str(node.name), node.get_class(), str(node.is_visible_in_tree())]
			if node is Tree:
				var tree_node: Tree = node as Tree
				var root_item: TreeItem = tree_node.get_root()
				detail += ":script=" + _describe_object(tree_node.get_script())
				if root_item != null:
					detail += ":root_text=" + root_item.get_text(0).c_escape() + ":root_metadata=" + str(root_item.get_metadata(0))
			descriptions.append(detail)
	return "; ".join(descriptions)


func _count_named_gutters(editor: CodeEdit, name_to_count: String) -> int:
	var count: int = 0
	for index in range(editor.get_gutter_count()):
		if editor.get_gutter_name(index) == name_to_count:
			count += 1
	return count


func _connection_count(object: Object, signal_name: StringName, callback: Callable) -> int:
	var count: int = 0
	for connection in object.get_signal_connection_list(signal_name):
		if connection.get("callable") == callback:
			count += 1
	return count


func _object_has_property(object: Object, property_name: String) -> bool:
	for property in object.get_property_list():
		if str(property.get("name", "")) == property_name:
			return true
	return false


func _wait_for_snapshot(predicate: Callable, timeout_ms: int, label: String, after_refresh_count: int = -1) -> bool:
	var deadline: int = mini(Time.get_ticks_msec() + timeout_ms, _deadline_msec - 500)
	while Time.get_ticks_msec() < deadline:
		var snapshot: Dictionary = _repository.get_snapshot()
		if (after_refresh_count < 0 or _refresh_count > after_refresh_count) and bool(predicate.call(snapshot)):
			return true
		await get_tree().process_frame
	_expect(false, label + " timed out after %d ms; refresh_count=%d; snapshot=%s" % [timeout_ms, _refresh_count, JSON.stringify(_repository.get_snapshot())])
	return false


func _wait_until(predicate: Callable, timeout_ms: int, label: String) -> bool:
	var deadline: int = mini(Time.get_ticks_msec() + timeout_ms, _deadline_msec - 500)
	while Time.get_ticks_msec() < deadline:
		if bool(predicate.call()):
			return true
		await get_tree().process_frame
	_expect(false, label + " timed out after %d ms" % timeout_ms)
	return false


func _wait_frames(count: int) -> void:
	for frame in range(count):
		await get_tree().process_frame


func _wait_msec(milliseconds: int) -> int:
	var started: int = Time.get_ticks_msec()
	var deadline: int = mini(started + milliseconds, _deadline_msec - 500)
	while Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	return Time.get_ticks_msec() - started


func _read_disk(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	return FileAccess.get_file_as_string(path)


func _write_disk(path: String, text: String, label: String) -> bool:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if not _expect(file != null, label + ": open isolated fixture " + path):
		return false
	var bytes: PackedByteArray = text.to_utf8_buffer()
	file.store_buffer(bytes)
	var error: Error = file.get_error()
	var position: int = file.get_position()
	file.close()
	return _expect(error == OK and position == bytes.size(), label + ": write exact isolated fixture bytes")


func _on_repository_refreshed(snapshot: Dictionary) -> void:
	_refresh_count += 1
	_latest_snapshot = snapshot.duplicate(true)


func _on_filesystem_changed() -> void:
	_filesystem_changed_count += 1


func _on_baseline_ready(path: String, request_id: int, result: Dictionary) -> void:
	_baseline_events.append({"path": path, "request_id": request_id, "result": result.duplicate(true)})


func _on_editor_status_changed(message: String) -> void:
	_last_editor_status = message


func _on_watchdog(run_id: int) -> void:
	if _finished or run_id != _run_id:
		return
	_expect(false, "editor harness exceeded its independent 25-second wall-clock bound during " + _phase)
	_fatal = true
	_finish()


func _begin_phase(name: String) -> void:
	_phase = name
	print("EDITOR_TEST RUN: " + name)


func _expect(condition: bool, label: String) -> bool:
	_assertions += 1
	if condition:
		return true
	_failures.append("[" + _phase + "] " + label)
	printerr("EDITOR_TEST FAIL [" + _phase + "]: " + label)
	return false


func _expect_equal(actual: Variant, expected: Variant, label: String) -> bool:
	_assertions += 1
	if actual == expected:
		return true
	_failures.append("[%s] %s\n  expected: %s\n  actual:   %s" % [_phase, label, str(expected), str(actual)])
	printerr("EDITOR_TEST FAIL [%s]: %s\n  expected: %s\n  actual:   %s" % [_phase, label, str(expected), str(actual)])
	return false


func _finish() -> void:
	if _finished:
		return
	_finished = true
	_prevent_fixture_autosave_on_shutdown()
	var failed: int = _failures.size()
	var result: Dictionary = {
		"passed": _assertions - failed,
		"failed": failed,
		"assertions": _assertions,
		"failures": _failures.duplicate(),
	}
	var exit_code: int = 0 if failed == 0 else 1
	var file: FileAccess = FileAccess.open(_result_path, FileAccess.WRITE)
	if file == null:
		printerr("EDITOR_TEST: could not open absolute JSON result path " + _result_path)
		exit_code = 1
	else:
		file.store_string(JSON.stringify(result, "\t") + "\n")
		var error: Error = file.get_error()
		file.close()
		if error != OK:
			printerr("EDITOR_TEST: could not write absolute JSON result path " + _result_path + ": " + error_string(error))
			exit_code = 1
	print("EDITOR_TEST RESULT: passed=%d failed=%d assertions=%d" % [_assertions - failed, failed, _assertions])
	get_tree().quit(exit_code)


func _prevent_fixture_autosave_on_shutdown() -> void:
	# EditorNode's headless exit can auto-save every dirty script tab. The test
	# buffers are intentionally unsaved, so mark their existing undo versions
	# saved only after all assertions, preventing fixture disk changes at quit.
	# This does not clear undo/redo or invoke any Git/add-on save operation.
	if not is_instance_valid(_script_editor):
		return
	for base_editor in _script_editor.get_open_script_editors():
		if not is_instance_valid(base_editor):
			continue
		var base: Control = base_editor.get_base_editor()
		if base is CodeEdit:
			(base as CodeEdit).tag_saved_version()
