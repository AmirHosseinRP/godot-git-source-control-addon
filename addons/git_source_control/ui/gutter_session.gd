@tool
extends RefCounted
## One native CodeEdit gutter. All edits go through CodeEdit's own undo stack;
## rollback never writes a file or runs a destructive Git command.
##
## This session owns three editor features for one open file:
## 1. Coloured change indicators in the native gutter (added, modified, deleted).
## 2. Clicking a coloured stripe opens a per-change popup with light red/green
##    line tints, stronger changed-word highlights, and an undoable rollback button.
## 3. Inline blame text in gray after the selected line:
##    "contributor, relative time, commit summary".

signal notice(message: String, is_error: bool)

const LineDiff = preload("res://addons/git_source_control/core/line_diff.gd")
const GitBlame = preload("res://addons/git_source_control/core/git_blame.gd")
const GitColors = preload("res://addons/git_source_control/ui/git_colors.gd")
const ChangePopup = preload("res://addons/git_source_control/ui/change_popup.gd")
const GUTTER_NAME := "git_source_control"

var path := ""
var code_edit: CodeEdit
var repository: RefCounted
var enabled := true
var inline_blame_enabled := true
var original_text := ""
var baseline_loaded := false
var baseline_is_new := false
var baseline_error := ""
var diff: Dictionary = {"hunks": [], "line_markers": {}, "deleted_markers": {}, "truncated": false}

var blame_loaded := false
var blame_error := ""
var blame_lines: Array = []
var head_blame_lines: Array = []
var head_blame_text := ""

var _gutter_index := -1
var _request_id := 0
var _requested_generation := -1
var _blame_request_id := 0
var _blame_requested_generation := -1
var _disposed := false
var _dirty := false
var _edit_timer := 0.0
var _dark_theme := true
var _visible_rects: Dictionary = {}
var _draw_pass_last_line := -1
var _gutter_x := 0.0
var _gutter_width := 14.0
var _selected_hunk := -1
var _selected_hunk_signature: Dictionary = {}
var _selected_hunk_old_start := -1
var _selected_hunk_new_start := -1
var _change_popup: PopupPanel
var _new_file_dialog: ConfirmationDialog
var _new_file_hunk := -1
var _new_file_signature: Dictionary = {}
var _new_file_old_start := -1
var _new_file_new_start := -1
var _caret_line := -1
var _blame_line := -1
var _blame_text := ""
var _editor_font: Font
var _editor_font_size := 16
var _blame_text_x := -1.0
var _blame_mapping_dirty := true
var _blame_line_map: Dictionary = {}
var _disk_text := ""
var _disk_text_loaded := false


func setup(editor: CodeEdit, repository_ref: RefCounted, resource_path: String) -> void:
	code_edit = editor
	repository = repository_ref
	path = resource_path
	_dark_theme = EditorInterface.get_editor_theme().get_color("font_color", "Editor").get_luminance() > 0.5
	_gutter_width = maxf(14.0, roundf(14.0 * EditorInterface.get_editor_scale()))
	_editor_font = code_edit.get_theme_font("font")
	_editor_font_size = code_edit.get_theme_font_size("font_size")
	_gutter_index = _find_gutter()
	if _gutter_index == -1:
		_gutter_index = _line_number_gutter()
		code_edit.add_gutter(_gutter_index)
	code_edit.set_gutter_name(_gutter_index, GUTTER_NAME)
	code_edit.set_gutter_type(_gutter_index, TextEdit.GUTTER_TYPE_CUSTOM)
	code_edit.set_gutter_clickable(_gutter_index, true)
	code_edit.set_gutter_overwritable(_gutter_index, false)
	code_edit.set_gutter_custom_draw(_gutter_index, _draw_line)
	code_edit.set_gutter_width(_gutter_index, int(_gutter_width if enabled else 0))
	code_edit.set_gutter_draw(_gutter_index, enabled)
	code_edit.gutter_clicked.connect(_on_gutter_clicked)
	code_edit.text_changed.connect(_on_text_changed)
	code_edit.caret_changed.connect(_on_caret_changed)
	code_edit.gutter_added.connect(_on_gutter_layout_changed)
	code_edit.gutter_removed.connect(_on_gutter_layout_changed)
	code_edit.get_v_scroll_bar().value_changed.connect(_on_scrolled)
	code_edit.get_h_scroll_bar().value_changed.connect(_on_scrolled)
	_create_controls()
	request_baseline()
	request_blame()


func tick(delta: float) -> void:
	if _disposed:
		return
	if _dirty:
		_edit_timer += delta
		if _edit_timer >= 0.12:
			_recompute_diff()


func set_enabled(value: bool) -> void:
	if enabled == value:
		return
	enabled = value
	if not is_instance_valid(code_edit):
		return
	_sync_gutter_index()
	if _gutter_index < 0:
		return
	code_edit.set_gutter_draw(_gutter_index, enabled)
	code_edit.set_gutter_width(_gutter_index, int(_gutter_width if enabled else 0))
	_visible_rects.clear()
	_draw_pass_last_line = -1
	if enabled:
		request_baseline()
		request_blame()
	else:
		baseline_loaded = false
		baseline_error = ""
		blame_loaded = false
		blame_lines = []
		diff = {"hunks": [], "line_markers": {}, "deleted_markers": {}, "truncated": false}
		_blame_text = ""
		_refresh_gutter()
		code_edit.queue_redraw()


func set_inline_blame_enabled(value: bool) -> void:
	if inline_blame_enabled == value:
		return
	inline_blame_enabled = value
	if inline_blame_enabled:
		request_blame()
		_refresh_blame_text()
	else:
		_blame_text = ""
		_blame_line = -1
	if is_instance_valid(code_edit):
		code_edit.queue_redraw()


func set_dark_theme(value: bool) -> void:
	if _dark_theme == value:
		return
	_dark_theme = value
	if is_instance_valid(code_edit):
		code_edit.queue_redraw()


func set_path(resource_path: String) -> void:
	if path == resource_path:
		return
	path = resource_path
	original_text = ""
	baseline_loaded = false
	baseline_is_new = false
	baseline_error = ""
	blame_loaded = false
	blame_error = ""
	blame_lines = []
	head_blame_lines = []
	head_blame_text = ""
	_blame_requested_generation = -1
	_blame_text = ""
	_blame_line = -1
	_disk_text = ""
	_disk_text_loaded = false
	_blame_mapping_dirty = true
	diff = {"hunks": [], "line_markers": {}, "deleted_markers": {}, "truncated": false}
	_refresh_gutter()
	_request_id += 1
	_blame_request_id += 1
	request_baseline()


func on_repository_refreshed(snapshot: Dictionary) -> void:
	if not enabled:
		return
	if not snapshot.get("available", false):
		baseline_loaded = false
		baseline_error = str(snapshot.get("error", "No Git repository."))
		original_text = ""
		blame_loaded = false
		blame_lines = []
		head_blame_lines = []
		head_blame_text = ""
		blame_error = str(snapshot.get("error", "No Git repository."))
		_blame_text = ""
		diff = {"hunks": [], "line_markers": {}, "deleted_markers": {}, "truncated": false}
		_refresh_gutter()
		code_edit.queue_redraw()
		return
	var generation := int(snapshot.get("baseline_generation", 0))
	if generation != _requested_generation or not baseline_loaded:
		request_baseline()
	if inline_blame_enabled:
		var blame_generation := int(repository.get("_blame_generation"))
		if blame_generation != _blame_requested_generation or not blame_loaded:
			request_blame()


func apply_baseline(request_id: int, result: Dictionary) -> void:
	if _disposed or request_id != _request_id:
		return
	if not result.get("available", false):
		baseline_loaded = false
		baseline_is_new = false
		baseline_error = str(result.get("error", "No Git baseline is available for this file."))
		original_text = ""
		diff = {"hunks": [], "line_markers": {}, "deleted_markers": {}, "truncated": false}
		_refresh_gutter()
		code_edit.queue_redraw()
		return
	original_text = str(result.get("text", "")).trim_prefix("﻿")
	baseline_loaded = true
	baseline_is_new = bool(result.get("is_new", false))
	baseline_error = ""
	_blame_mapping_dirty = true
	_recompute_diff()


func request_baseline() -> void:
	if _disposed or not enabled or not is_instance_valid(code_edit):
		return
	if path.is_empty():
		apply_baseline(_request_id, {"available": false, "error": "Save this script to compare it with Git."})
		return
	_request_id += 1
	_requested_generation = int(repository.get_snapshot().get("baseline_generation", 0))
	baseline_error = ""
	repository.request_baseline(path, _request_id)


## Ask the repository for per-line commit information. Cheap and cached:
## moving the caret inside one file reuses one Git result.
func request_blame() -> void:
	if _disposed or not inline_blame_enabled or not is_instance_valid(code_edit):
		return
	if path.is_empty():
		blame_loaded = false
		blame_lines = []
		head_blame_lines = []
		head_blame_text = ""
		blame_error = "Save this script to see who changed its lines."
		return
	_blame_request_id += 1
	_blame_requested_generation = int(repository.get("_blame_generation"))
	blame_error = ""
	repository.request_blame(path, _blame_request_id)


func apply_blame(request_id: int, result: Dictionary) -> void:
	if _disposed or request_id != _blame_request_id:
		return
	if not result.get("available", false):
		blame_loaded = false
		blame_lines = []
		head_blame_lines = []
		head_blame_text = ""
		blame_error = str(result.get("error", "Git has no history for this file."))
		_blame_text = ""
		_blame_line = -1
		if is_instance_valid(code_edit):
			code_edit.queue_redraw()
		return
	blame_loaded = true
	blame_error = ""
	blame_lines = result.get("lines", [])
	head_blame_lines = result.get("head_lines", [])
	head_blame_text = str(result.get("head_text", ""))
	_blame_mapping_dirty = true
	_refresh_blame_text()


func get_status_text() -> String:
	if not enabled:
		return "Gutter disabled"
	if not baseline_loaded:
		return baseline_error if not baseline_error.is_empty() else "Loading Git baseline…"
	if diff.get("truncated", false):
		return "Large diff: showing a whole-file modified marker"
	var count: int = diff.get("line_markers", {}).size() + diff.get("deleted_markers", {}).size()
	var baseline_name := "HEAD" if repository.baseline == "head" else "Git index"
	if baseline_is_new:
		return "%d changed line%s · no Git baseline" % [count, "" if count == 1 else "s"]
	if count == 0:
		return "No line changes against " + baseline_name
	return "%d changed line%s against %s" % [count, "" if count == 1 else "s", baseline_name]


func revert_at_caret() -> Dictionary:
	if not is_instance_valid(code_edit):
		return {"ok": false, "error": "The editor is no longer open."}
	return revert_hunk_at_line(code_edit.get_caret_line())


## Rollback used by the "Rollback First Change in File" editor command. The
## caret's change is the target when there is one; otherwise the first change in
## the file is used. There is no gutter rollback button.
func revert_at_gutter_top() -> Dictionary:
	if not is_instance_valid(code_edit):
		return {"ok": false, "error": "The editor is no longer open."}
	var caret_line := code_edit.get_caret_line()
	if _hunk_at_line(caret_line) >= 0:
		return revert_hunk_at_line(caret_line)
	var first_line := _first_changed_line()
	if first_line < 0:
		return {"ok": false, "error": "There is no Git change to roll back in this file."}
	var hunk_index := _hunk_at_line(first_line)
	if hunk_index < 0:
		return {"ok": false, "error": "There is no Git change to roll back in this file."}
	return revert_hunk(hunk_index, "Rolled back the first change in this file. Press Ctrl+Z to undo.")


func revert_hunk_at_line(line: int) -> Dictionary:
	var hunk_index := _hunk_at_line(line)
	if hunk_index < 0:
		return {"ok": false, "error": "There is no Git change at the caret."}
	return revert_hunk(hunk_index)


func revert_hunk(hunk_index: int, custom_message: String = "") -> Dictionary:
	if not enabled or not baseline_loaded or hunk_index < 0 or hunk_index >= diff.get("hunks", []).size():
		return {"ok": false, "error": "No Git baseline is available for this change."}
	if not is_instance_valid(code_edit):
		return {"ok": false, "error": "The editor is no longer open."}
	var current_raw := code_edit.text
	var had_bom := current_raw.begins_with("﻿")
	var result: Dictionary = LineDiff.rollback(original_text, current_raw.trim_prefix("﻿"), diff["hunks"][hunk_index])
	if not result.get("ok", false):
		_recompute_diff()
		return {"ok": false, "error": str(result.get("error", "This change has moved; no text was changed."))}
	var restored := str(result.get("text", ""))
	if had_bom:
		restored = "﻿" + restored
	var caret_line := code_edit.get_caret_line()
	var caret_column := code_edit.get_caret_column()
	var vertical_scroll := code_edit.scroll_vertical
	code_edit.begin_complex_operation()
	code_edit.remove_secondary_carets()
	code_edit.select(0, 0, code_edit.get_line_count() - 1, code_edit.get_line(code_edit.get_line_count() - 1).length())
	if restored.is_empty():
		code_edit.delete_selection()
	else:
		code_edit.insert_text_at_caret(restored)
	code_edit.deselect()
	var last_line := code_edit.get_line_count() - 1
	code_edit.set_caret_line(clampi(caret_line, 0, last_line), false)
	code_edit.set_caret_column(clampi(caret_column, 0, code_edit.get_line(code_edit.get_caret_line()).length()), false)
	code_edit.scroll_vertical = vertical_scroll
	code_edit.end_complex_operation()
	_refresh_gutter()
	_recompute_diff()
	var message := custom_message if not custom_message.is_empty() else "Rolled back the change. Press Ctrl+Z to undo."
	return {"ok": true, "error": "", "message": message}


func dispose() -> void:
	if _disposed:
		return
	_disposed = true
	_request_id += 1
	_blame_request_id += 1
	if is_instance_valid(_change_popup):
		_change_popup.queue_free()
	if is_instance_valid(_new_file_dialog):
		_new_file_dialog.queue_free()
	if is_instance_valid(code_edit):
		if code_edit.gutter_clicked.is_connected(_on_gutter_clicked):
			code_edit.gutter_clicked.disconnect(_on_gutter_clicked)
		if code_edit.text_changed.is_connected(_on_text_changed):
			code_edit.text_changed.disconnect(_on_text_changed)
		if code_edit.caret_changed.is_connected(_on_caret_changed):
			code_edit.caret_changed.disconnect(_on_caret_changed)
		if code_edit.gutter_added.is_connected(_on_gutter_layout_changed):
			code_edit.gutter_added.disconnect(_on_gutter_layout_changed)
		if code_edit.gutter_removed.is_connected(_on_gutter_layout_changed):
			code_edit.gutter_removed.disconnect(_on_gutter_layout_changed)
		if is_instance_valid(code_edit.get_v_scroll_bar()) and code_edit.get_v_scroll_bar().value_changed.is_connected(_on_scrolled):
			code_edit.get_v_scroll_bar().value_changed.disconnect(_on_scrolled)
		if is_instance_valid(code_edit.get_h_scroll_bar()) and code_edit.get_h_scroll_bar().value_changed.is_connected(_on_scrolled):
			code_edit.get_h_scroll_bar().value_changed.disconnect(_on_scrolled)
		var gutter := _find_gutter()
		if gutter != -1:
			code_edit.set_gutter_custom_draw(gutter, Callable())
			code_edit.remove_gutter(gutter)
			code_edit.queue_redraw()


func _create_controls() -> void:
	_change_popup = ChangePopup.new()
	_change_popup.name = "GitSourceControlChangeWindow"
	_change_popup.rollback_requested.connect(_on_change_popup_rollback)
	_change_popup.popup_hide.connect(_on_change_popup_hidden)
	code_edit.add_child(_change_popup)
	_change_popup.configure(_dark_theme, EditorInterface.get_editor_scale())
	_new_file_dialog = ConfirmationDialog.new()
	_new_file_dialog.name = "GitSourceControlNewFileRollback"
	_new_file_dialog.title = "No Git baseline"
	_new_file_dialog.dialog_text = "This file is untracked and has no Git baseline.\n\nRemove these added lines from the editor buffer?\nThe file on disk will not be deleted. You can undo with Ctrl+Z."
	_new_file_dialog.ok_button_text = "Remove added lines"
	_new_file_dialog.confirmed.connect(_confirm_new_file_revert)
	code_edit.add_child(_new_file_dialog)


func _recompute_diff() -> void:
	_dirty = false
	_edit_timer = 0.0
	_blame_mapping_dirty = true
	_refresh_blame_text()
	if not enabled or not baseline_loaded or not is_instance_valid(code_edit):
		if is_instance_valid(code_edit):
			code_edit.queue_redraw()
		return
	diff = LineDiff.diff(original_text, code_edit.text.trim_prefix("﻿"))
	_refresh_gutter()
	code_edit.queue_redraw()


## The native custom-draw callback. Godot calls it once per visible line while
## painting the gutter, and the rect it passes is in CodeEdit local coordinates
## — the same space used for the change window's screen anchor.
func _draw_line(line: int, _gutter: int, rect: Rect2) -> void:
	if not is_instance_valid(code_edit) or not enabled:
		return
	# Godot calls this once per visible line, in ascending line order, every time
	# the gutter is painted. Any discontinuity starts a new paint pass, including
	# a jump-scroll to a later line, so no stale gutter rectangles survive.
	if line != _draw_pass_last_line + 1:
		_visible_rects.clear()
	_draw_pass_last_line = line
	_visible_rects[line] = rect
	_gutter_x = rect.position.x
	if rect.size.x > 0.0:
		_gutter_width = rect.size.x
	var canvas: RID = code_edit.get_canvas_item()
	var scale_factor := EditorInterface.get_editor_scale()
	var marker: Dictionary = diff.get("line_markers", {}).get(line, {})
	var deleted_here: bool = diff.get("deleted_markers", {}).has(line)
	if not marker.is_empty():
		_draw_change_strip(canvas, rect, str(marker.get("kind", "modified")), scale_factor)
	if deleted_here:
		_draw_deletion_marker(canvas, rect, scale_factor)
	_draw_inline_blame(canvas, line, rect, scale_factor)


func _draw_change_strip(canvas: RID, rect: Rect2, kind: String, scale_factor: float) -> void:
	var color := GitColors.color_for(kind, _dark_theme)
	var strip_width := maxf(3.0, 4.0 * scale_factor)
	var inset := 1.0 * scale_factor
	RenderingServer.canvas_item_add_rect(
		canvas,
		Rect2(rect.position.x + inset, rect.position.y, strip_width, rect.size.y),
		color
	)


## Deletions have no line of their own in the editor, so the boundary line gets
## a red wedge pointing at the removed text and a red line marker.
func _draw_deletion_marker(canvas: RID, rect: Rect2, scale_factor: float) -> void:
	var color := GitColors.color_for("deleted", _dark_theme)
	var x := rect.position.x + 1.0 * scale_factor
	var y := rect.position.y + 2.0 * scale_factor
	var width := maxf(7.0, 8.0 * scale_factor)
	var height := maxf(5.0, 6.0 * scale_factor)
	var triangle := PackedVector2Array([
		Vector2(x, y),
		Vector2(x + width, y),
		Vector2(x + width * 0.5, y + height),
	])
	RenderingServer.canvas_item_add_polygon(canvas, triangle, PackedColorArray([color]))
	var bar_height := maxf(2.0, 3.0 * scale_factor)
	RenderingServer.canvas_item_add_rect(
		canvas,
		Rect2(rect.position.x + 1.0 * scale_factor, rect.position.y + rect.size.y - bar_height, maxf(rect.size.x - 2.0 * scale_factor, 2.0 * scale_factor), bar_height),
		color
	)


## Gray inline origin text after the selected line's content, for example
## "a.rezapanah, 4 days ago, initial commit".
##
## Everything that needs the CodeEdit layout is computed here from the rect the
## native gutter draw callback just handed over. get_pos_at_line_column() cannot
## be used inside that callback — Godot returns (-1, -1) there — so the
## horizontal end-of-text position is cached by _update_blame_position().
func _draw_inline_blame(canvas: RID, line: int, rect: Rect2, scale_factor: float) -> void:
	if not inline_blame_enabled or _blame_line != line or _blame_text.is_empty():
		return
	if _editor_font == null:
		_editor_font = code_edit.get_theme_font("font")
	if _editor_font == null:
		return
	# Never call get_pos_at_line_column() from inside the native draw callback:
	# Godot returns (-1, -1) there and can log a p_column error. The cached x is
	# maintained by _refresh_blame_text() and _on_scrolled(), both of which run
	# outside drawing.
	if _blame_text_x < 0.0:
		return
	var line_height: float = float(code_edit.get_line_height())
	var font_height: float = _editor_font.get_height(_editor_font_size)
	var ascent: float = _editor_font.get_ascent(_editor_font_size)
	# Centre the font's own line box inside the drawn gutter cell for this line,
	# which keeps the text on the exact baseline of the code beside it.
	var baseline: float = rect.position.y + (line_height - font_height) * 0.5 + ascent
	var origin := Vector2(_blame_text_x + 12.0 * scale_factor, baseline)
	if origin.x >= code_edit.size.x:
		return
	var color := code_edit.get_theme_color("font_color")
	color.a = 0.5
	var available: float = maxf(code_edit.size.x - origin.x - 4.0 * scale_factor, 0.0)
	if available <= 0.0:
		return
	_editor_font.draw_string(
		canvas,
		origin,
		_blame_text,
		HORIZONTAL_ALIGNMENT_LEFT,
		available,
		_editor_font_size,
		color
	)


## Recompute where the blamed line's text ends. This runs outside the native
## draw callback, where get_pos_at_line_column() works correctly.
func _update_blame_position() -> void:
	_blame_text_x = -1.0
	if not is_instance_valid(code_edit) or _blame_line < 0 or _blame_line >= code_edit.get_line_count():
		return
	var line_text: String = code_edit.get_line(_blame_line)
	# get_pos_at_line_column() is inclusive of the end of a line, but clamp the
	# column anyway: passing a column past the end logs an engine error.
	var column: int = clampi(line_text.length(), 0, line_text.length())
	var text_pos: Vector2i = code_edit.get_pos_at_line_column(_blame_line, column)
	if text_pos.x < 0:
		return
	_blame_text_x = float(text_pos.x)


func _on_text_changed() -> void:
	_dirty = true
	_edit_timer = 0.0
	_blame_mapping_dirty = true
	_refresh_gutter()


func _on_scrolled(_value: float) -> void:
	_update_blame_position()
	if is_instance_valid(code_edit):
		code_edit.queue_redraw()


func _on_caret_changed() -> void:
	if _disposed or not is_instance_valid(code_edit):
		return
	var caret_line := code_edit.get_caret_line()
	if caret_line != _caret_line:
		_caret_line = caret_line
		_refresh_blame_text()
		if is_instance_valid(code_edit):
			code_edit.queue_redraw()


func _refresh_gutter() -> void:
	if is_instance_valid(code_edit):
		code_edit.queue_redraw()


## Clicking the coloured stripe opens the change window: previous code in red,
## new code in green, and the rollback button at the top. No rollback button is
## drawn in the gutter.
func _on_gutter_clicked(line: int, gutter: int) -> void:
	if not enabled or gutter != _find_gutter():
		return
	var hunk_index := _hunk_at_line(line)
	if hunk_index >= 0:
		open_change_window(hunk_index, line)


## Open the change window for one hunk. Public so the editor integration tests
## can drive exactly the same path a click on the stripe takes.
func open_change_window(hunk_index: int, clicked_line: int = -1) -> void:
	if hunk_index < 0 or hunk_index >= diff.get("hunks", []).size():
		return
	if not is_instance_valid(_change_popup) or not is_instance_valid(code_edit):
		return
	_selected_hunk = hunk_index
	var hunk: Dictionary = diff["hunks"][hunk_index]
	_selected_hunk_signature = _hunk_signature(hunk)
	_selected_hunk_old_start = int(hunk.get("old_start", -1))
	_selected_hunk_new_start = int(hunk.get("new_start", -1))
	_change_popup.configure(_dark_theme, EditorInterface.get_editor_scale())
	var anchor := _change_window_anchor(hunk_index, clicked_line)
	var baseline_name := "HEAD" if repository.baseline == "head" else "Git index"
	_change_popup.show_hunk(hunk, baseline_is_new, baseline_name, anchor, _change_window_script_size())
	code_edit.queue_redraw()


func _change_window_anchor(hunk_index: int, clicked_line: int = -1) -> Vector2i:
	var position := code_edit.get_screen_position()
	var line := clicked_line if clicked_line >= 0 else int(diff["hunks"][hunk_index].get("new_start", 0))
	var line_rect: Rect2 = _visible_rects.get(line, Rect2())
	if line_rect.size.x > 0.0:
		position += Vector2(line_rect.end.x + 6.0, line_rect.position.y)
	else:
		var editor_line := clampi(line, 0, maxi(code_edit.get_line_count() - 1, 0))
		var text_pos := code_edit.get_pos_at_line_column(editor_line, 0)
		var line_y := float(text_pos.y) if text_pos.y >= 0 else 0.0
		position += Vector2(_gutter_x + _gutter_width + 6.0, line_y)
	return Vector2i(position)


## The visible CodeEdit area is passed to the change window as a fallback size
## cap, used only when screen metrics are unavailable (headless runs). The
## window's real caps are 80% of the usable screen and the editor window, so a
## tall diff never collapses into a small scrolling strip while the screen
## still has room.
func _change_window_script_size() -> Vector2i:
	if not is_instance_valid(code_edit):
		return Vector2i.ZERO
	var available := Vector2i(code_edit.size)
	var viewport := code_edit.get_viewport()
	if viewport != null:
		var visible_rect := code_edit.get_global_rect().intersection(viewport.get_visible_rect())
		if visible_rect.size.x > 0.0:
			available.x = mini(available.x, int(visible_rect.size.x))
		if visible_rect.size.y > 0.0:
			available.y = mini(available.y, int(visible_rect.size.y))
	return available


func _change_window_visible() -> bool:
	return is_instance_valid(_change_popup) and _change_popup.visible


func _on_change_popup_rollback() -> void:
	var hunk_index := _selected_hunk_index_for_current_diff()
	if hunk_index < 0:
		notice.emit("This change has moved; no text was changed. Close the window and click the stripe again.", true)
		return
	_selected_hunk = hunk_index
	var hunk: Dictionary = diff["hunks"][hunk_index]
	if baseline_is_new and is_instance_valid(_new_file_dialog):
		_new_file_hunk = hunk_index
		_new_file_signature = _selected_hunk_signature.duplicate(true)
		_new_file_old_start = _selected_hunk_old_start
		_new_file_new_start = _selected_hunk_new_start
		_change_popup.hide()
		_new_file_dialog.popup_centered()
	else:
		var result := revert_hunk(hunk_index)
		if result.get("ok", false):
			if is_instance_valid(_change_popup):
				_change_popup.hide()
		else:
			notice.emit(str(result.get("error", "Could not roll back this change.")), true)


func _on_change_popup_hidden() -> void:
	_selected_hunk = -1
	_selected_hunk_signature = {}
	_selected_hunk_old_start = -1
	_selected_hunk_new_start = -1
	_refresh_gutter()


func _confirm_new_file_revert() -> void:
	if _new_file_hunk >= 0:
		var hunk_index := _resolve_hunk_index(
			_new_file_signature,
			_new_file_old_start,
			_new_file_new_start
		)
		if hunk_index < 0:
			notice.emit("This change has moved; no text was changed. Close the window and click the stripe again.", true)
		else:
			var result := revert_hunk(hunk_index)
			if not result.get("ok", false):
				notice.emit(str(result.get("error", "Could not roll back this change.")), true)
	_new_file_hunk = -1
	_new_file_signature = {}
	_new_file_old_start = -1
	_new_file_new_start = -1


func _hunk_signature(hunk: Dictionary) -> Dictionary:
	var old_lines: PackedStringArray = hunk.get("old_lines", PackedStringArray())
	var new_lines: PackedStringArray = hunk.get("new_lines", PackedStringArray())
	return {
		"kind": str(hunk.get("kind", "")),
		"old_count": int(hunk.get("old_count", 0)),
		"new_count": int(hunk.get("new_count", 0)),
		"old_lines": old_lines.duplicate(),
		"new_lines": new_lines.duplicate(),
		"has_boundary_before": bool(hunk.get("has_boundary_before", false)),
		"old_boundary_line": str(hunk.get("old_boundary_line", "")),
		"new_boundary_line": str(hunk.get("new_boundary_line", "")),
	}


func _hunk_matches_signature(hunk: Dictionary, signature: Dictionary) -> bool:
	return not signature.is_empty() and _hunk_signature(hunk) == signature


func _selected_hunk_index_for_current_diff() -> int:
	return _resolve_hunk_index(
		_selected_hunk_signature,
		_selected_hunk_old_start,
		_selected_hunk_new_start
	)


func _resolve_hunk_index(signature: Dictionary, old_start: int, new_start: int) -> int:
	if signature.is_empty():
		return -1
	var hunks: Array = diff.get("hunks", [])
	var candidates: Array[int] = []
	for index in range(hunks.size()):
		if _hunk_matches_signature(hunks[index], signature):
			candidates.append(index)
	if candidates.is_empty():
		return -1
	if candidates.size() == 1:
		return candidates[0]
	for index in candidates:
		var hunk: Dictionary = hunks[index]
		if int(hunk.get("old_start", -1)) == old_start and int(hunk.get("new_start", -1)) == new_start:
			return index
	return -1


func _hunk_at_line(line: int) -> int:
	if line < 0 or not enabled or not baseline_loaded:
		return -1
	var marker: Dictionary = diff.get("line_markers", {}).get(line, {})
	if not marker.is_empty():
		return int(marker.get("hunk", -1))
	if diff.get("deleted_markers", {}).has(line):
		return int(diff["deleted_markers"][line])
	return -1


func _first_changed_line() -> int:
	var best := -1
	for line in diff.get("line_markers", {}):
		var candidate := int(line)
		if best < 0 or candidate < best:
			best = candidate
	for line in diff.get("deleted_markers", {}):
		var candidate := int(line)
		if best < 0 or candidate < best:
			best = candidate
	return best


func _on_gutter_layout_changed(_gutter: int) -> void:
	_sync_gutter_index.call_deferred()


func _sync_gutter_index() -> void:
	if _disposed or not is_instance_valid(code_edit):
		return
	var index := _find_gutter()
	if index == -1 and enabled:
		_gutter_index = _line_number_gutter()
		code_edit.add_gutter(_gutter_index)
		code_edit.set_gutter_name(_gutter_index, GUTTER_NAME)
		code_edit.set_gutter_type(_gutter_index, TextEdit.GUTTER_TYPE_CUSTOM)
		code_edit.set_gutter_clickable(_gutter_index, true)
		code_edit.set_gutter_overwritable(_gutter_index, false)
		code_edit.set_gutter_custom_draw(_gutter_index, _draw_line)
		code_edit.set_gutter_width(_gutter_index, int(_gutter_width))
		code_edit.set_gutter_draw(_gutter_index, true)
	else:
		_gutter_index = index


func _find_gutter() -> int:
	for index in range(code_edit.get_gutter_count()):
		if code_edit.get_gutter_name(index) == GUTTER_NAME:
			return index
	return -1


func _line_number_gutter() -> int:
	for index in range(code_edit.get_gutter_count()):
		if code_edit.get_gutter_name(index) == "line_numbers":
			return index
	return 0


# --- Inline blame -----------------------------------------------------------

## The gray text shown after the caret line, for example
## "a.rezapanah, 4 days ago, initial commit". Empty when there is no history.
func get_blame_text() -> String:
	return _blame_text


func _refresh_blame_text() -> void:
	_blame_line = -1
	_blame_text = ""
	if not inline_blame_enabled or not blame_loaded or not is_instance_valid(code_edit):
		if is_instance_valid(code_edit):
			code_edit.queue_redraw()
		return
	var line := _blame_target_line()
	if line < 0 or line >= code_edit.get_line_count():
		return
	var info: Dictionary = _blame_info_for_editor_line(line)
	if info.is_empty():
		return
	_blame_text = GitBlame.format_inline(info)
	_blame_line = line if not _blame_text.is_empty() else -1
	_update_blame_position()
	code_edit.queue_redraw()


## The selected line wins over the caret line, so selecting a line (or a range
## starting on it) always shows its origin. Otherwise the caret line is used.
func _blame_target_line() -> int:
	if not is_instance_valid(code_edit):
		return -1
	if code_edit.has_selection():
		var from_line: int = code_edit.get_selection_from_line()
		var to_line: int = code_edit.get_selection_to_line()
		if from_line >= 0:
			return mini(from_line, to_line)
	return code_edit.get_caret_line()


func _blame_info_for_editor_line(editor_line: int) -> Dictionary:
	if blame_lines.is_empty():
		return {}
	var blame_line := _editor_line_to_blame_line(editor_line)
	if blame_line < 0:
		return {}
	var info := _blame_entry(blame_lines, blame_line)
	if info.is_empty():
		return {}
	if not GitBlame.is_uncommitted(info):
		return info
	# The line was changed in the working tree, so it has no commit of its own.
	# Fall back to the same line's origin in HEAD, which still answers "who last
	# touched this line, when, and in which commit".
	var head_info := _head_blame_info_for_editor_line(editor_line)
	if head_info.is_empty():
		return info
	return head_info


func _blame_entry(source: Array, blame_line: int) -> Dictionary:
	for entry in source:
		if int(entry.get("line", -1)) == blame_line:
			return entry
	return {}


func _head_blame_info_for_editor_line(editor_line: int) -> Dictionary:
	if head_blame_lines.is_empty():
		return {}
	var head_line := _editor_line_to_head_line(editor_line)
	if head_line < 0:
		return {}
	var info := _blame_entry(head_blame_lines, head_line)
	if info.is_empty() or GitBlame.is_uncommitted(info):
		return {}
	return info


## Map a line in the live editor buffer onto the line number that
## `git blame` reported. They are identical while the buffer matches the file
## on disk; unsaved edits are mapped through the real line diff against disk.
func _editor_line_to_blame_line(editor_line: int) -> int:
	var line_count := blame_lines.size()
	if not _blame_mapping_dirty:
		return int(_blame_line_map.get(editor_line, -1))
	_blame_line_map = {}
	_blame_mapping_dirty = false
	var buffer_text: String = code_edit.text.trim_prefix("﻿")
	if not _disk_text_loaded:
		_disk_text = FileAccess.get_file_as_string(path) if not path.is_empty() and FileAccess.file_exists(path) else ""
		_disk_text = _disk_text.replace("\r\n", "\n").replace("\r", "\n").trim_prefix("﻿")
		_disk_text_loaded = true
	var buffer_lines: PackedStringArray = _simple_lines(buffer_text)
	var disk_lines: PackedStringArray = _simple_lines(_disk_text)
	if buffer_lines == disk_lines:
		for index in range(maxi(buffer_lines.size(), line_count)):
			_blame_line_map[index] = index + 1
	else:
		var mapping: Dictionary = _map_lines_to_disk(buffer_lines, disk_lines)
		for editor_index in mapping:
			_blame_line_map[int(editor_index)] = int(mapping[editor_index])
	return int(_blame_line_map.get(editor_line, -1))


## Map editor line indices (0-based) onto line numbers (1-based) in another
## version of the same file. Unchanged lines map one to one. A modified line
## maps positionally onto the line it replaced, so editing a line still reports
## the commit that last touched it. A pure insertion has no counterpart and is
## deliberately left out of the result.
func _map_lines_to_disk(buffer_lines: PackedStringArray, disk_lines: PackedStringArray) -> Dictionary:
	var mapping: Dictionary = {}
	if buffer_lines == disk_lines:
		for index in range(buffer_lines.size()):
			mapping[index] = index + 1
		return mapping
	var original := "\n".join(disk_lines)
	var modified := "\n".join(buffer_lines)
	var result: Dictionary = LineDiff.diff(original, modified)
	var hunks: Array = result.get("hunks", [])
	if bool(result.get("truncated", false)) or hunks.is_empty():
		# Fall back to an identity mapping only when the two texts have the same
		# shape; otherwise blame stays hidden instead of pointing at a wrong line.
		if buffer_lines.size() == disk_lines.size():
			for index in range(buffer_lines.size()):
				mapping[index] = index + 1
		return mapping
	var editor_cursor := 0
	var disk_cursor := 0
	for hunk in hunks:
		var old_start := int(hunk.get("old_start", 0))
		var new_start := int(hunk.get("new_start", 0))
		while editor_cursor < new_start and disk_cursor < old_start:
			mapping[editor_cursor] = disk_cursor + 1
			editor_cursor += 1
			disk_cursor += 1
		var new_count := int(hunk.get("new_count", 0))
		var old_count := int(hunk.get("old_count", 0))
		if old_count > 0 and new_count > 0:
			for offset in range(new_count):
				var replaced: int = old_start + mini(offset, old_count - 1)
				mapping[new_start + offset] = replaced + 1
		editor_cursor = new_start + new_count
		disk_cursor = old_start + old_count
	while editor_cursor < buffer_lines.size() and disk_cursor < disk_lines.size():
		mapping[editor_cursor] = disk_cursor + 1
		editor_cursor += 1
		disk_cursor += 1
	return mapping


## Map a live editor line onto the same line number in the HEAD version of the
## file, so a locally edited line can still show its last committed origin.
func _editor_line_to_head_line(editor_line: int) -> int:
	if head_blame_lines.is_empty() or head_blame_text.is_empty():
		return -1
	var buffer_text: String = code_edit.text.trim_prefix("﻿")
	var buffer_lines: PackedStringArray = _simple_lines(buffer_text)
	var head_lines: PackedStringArray = _simple_lines(head_blame_text)
	if editor_line < 0 or editor_line >= buffer_lines.size():
		return -1
	var mapping: Dictionary = _map_lines_to_disk(buffer_lines, head_lines)
	return int(mapping.get(editor_line, -1))


func _simple_lines(text: String) -> PackedStringArray:
	var normalized := text.replace("\r\n", "\n").replace("\r", "\n")
	var parts: PackedStringArray = normalized.split("\n", true)
	if not normalized.is_empty() and normalized.ends_with("\n"):
		parts.remove_at(parts.size() - 1)
	return parts
