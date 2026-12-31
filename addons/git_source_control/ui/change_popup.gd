@tool
extends PopupPanel
## Shows one Git change: removed lines in red, added lines in green, and the
## rollback action at the top. Changed words receive a stronger colour inside
## the lighter whole-line tint.
##
## Opening this window never changes any text. The rollback button at the top
## emits rollback_requested, and the gutter session performs the actual, fully
## undoable rollback.

signal rollback_requested

const GitColors = preload("res://addons/git_source_control/ui/git_colors.gd")
const InlineDiff = preload("res://addons/git_source_control/core/inline_diff.gd")

const MAX_DIFF_LINES: int = 80
const SCREEN_SIZE_RATIO: float = 0.8
const MIN_DESIRED_SIZE := Vector2i(80, 60)
const MAX_FIT_PASSES: int = 8
const MAX_ALIGNMENT_OFFSET: int = 4

var _dark_theme := true
var _scale := 1.0
var _hunk: Dictionary = {}
var _baseline_is_new := false
var _baseline_name := "Git index"
var _line_entries: Array[Dictionary] = []
var _header_label: Label
var _rollback_button: Button
var _close_button: Button
var _summary_label: Label
var _margin: MarginContainer
var _info_row: HBoxContainer
var _separator: HSeparator
var _scroll: ScrollContainer
var _lines_box: VBoxContainer
var _code_font: Font
var _code_font_size := 16
var _built := false
var _fit_passes := 0
var _anchor_position := Vector2i.ZERO
var _script_area_size := Vector2i.ZERO
var _usable_screen_rect := Rect2i()
var _popup_bounds := Rect2i()
var _size_limit := Vector2i.ZERO


func _init() -> void:
	name = "GitSourceControlChangeWindow"
	_built = true
	var margin := MarginContainer.new()
	margin.custom_minimum_size = Vector2.ZERO
	margin.add_theme_constant_override("margin_left", 6)
	margin.add_theme_constant_override("margin_right", 6)
	margin.add_theme_constant_override("margin_top", 6)
	margin.add_theme_constant_override("margin_bottom", 6)
	# A Window does not stretch its children on its own; anchoring to the full
	# rect is what lets the diff area actually use the window's height.
	add_child(margin)
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_margin = margin
	var content := VBoxContainer.new()
	content.custom_minimum_size = Vector2.ZERO
	content.add_theme_constant_override("separation", 4)
	margin.add_child(content)

	# The rollback action owns the very top row of the window, above everything
	# else, exactly as requested.
	var action_row := HBoxContainer.new()
	action_row.custom_minimum_size = Vector2.ZERO
	action_row.add_theme_constant_override("separation", 6)
	content.add_child(action_row)
	_rollback_button = Button.new()
	_rollback_button.name = "RollbackButton"
	_rollback_button.text = "Rollback this change"
	_rollback_button.custom_minimum_size = Vector2.ZERO
	_rollback_button.flat = false
	_rollback_button.clip_text = true
	_rollback_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_rollback_button.focus_mode = Control.FOCUS_NONE
	_rollback_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rollback_button.pressed.connect(_on_rollback_pressed)
	action_row.add_child(_rollback_button)
	_close_button = Button.new()
	_close_button.name = "CloseButton"
	_close_button.custom_minimum_size = Vector2.ZERO
	_close_button.flat = true
	_close_button.focus_mode = Control.FOCUS_NONE
	_close_button.tooltip_text = "Close"
	_close_button.pressed.connect(_on_close_pressed)
	action_row.add_child(_close_button)

	# The line/commit information gets its own row so nothing is squeezed.
	var info_row := HBoxContainer.new()
	info_row.custom_minimum_size = Vector2.ZERO
	info_row.add_theme_constant_override("separation", 8)
	content.add_child(info_row)
	_info_row = info_row
	_header_label = Label.new()
	_header_label.text = ""
	_header_label.custom_minimum_size = Vector2.ZERO
	_header_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info_row.add_child(_header_label)
	_summary_label = Label.new()
	_summary_label.text = ""
	_summary_label.custom_minimum_size = Vector2.ZERO
	_summary_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_summary_label.size_flags_horizontal = Control.SIZE_SHRINK_END
	info_row.add_child(_summary_label)

	var separator := HSeparator.new()
	separator.custom_minimum_size = Vector2.ZERO
	content.add_child(separator)
	_separator = separator

	_scroll = ScrollContainer.new()
	_scroll.name = "DiffScroll"
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.custom_minimum_size = Vector2.ZERO
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	content.add_child(_scroll)
	_lines_box = VBoxContainer.new()
	_lines_box.name = "DiffLines"
	_lines_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lines_box.add_theme_constant_override("separation", 1)
	_scroll.add_child(_lines_box)


## Apply the editor theme once the control is inside the editor tree.
func configure(dark_theme: bool, scale_factor: float = 1.0) -> void:
	_dark_theme = dark_theme
	_scale = maxf(scale_factor, 0.5)
	var theme := EditorInterface.get_editor_theme() if is_inside_tree() and Engine.is_editor_hint() else null
	if theme != null:
		var font: Font = theme.get_font("source", "EditorFonts")
		if font != null:
			_code_font = font
		_code_font_size = theme.get_font_size("source_size", "EditorFonts")
		if _code_font_size <= 0:
			_code_font_size = 16
		_rollback_button.icon = theme.get_icon("Reload", "EditorIcons")
		_close_button.icon = theme.get_icon("Close", "EditorIcons")
	if _code_font == null:
		_code_font = ThemeDB.fallback_font
	if _close_button.icon == null:
		_close_button.text = "×"
	_update_header_font_sizes()
	for entry in _line_entries:
		_apply_line_style(entry)


## Show one hunk's previous and new lines. anchor_position is in screen
## coordinates, as returned by Control.get_screen_position(). The optional
## script_area_size is the visible CodeEdit area; the popup is also capped at 80%
## of the usable screen. Scrollbars appear only when content exceeds those caps.
func show_hunk(
	hunk: Dictionary,
	baseline_is_new: bool,
	baseline_name: String,
	anchor_position: Vector2i,
	script_area_size: Vector2i = Vector2i.ZERO
) -> void:
	_hunk = hunk.duplicate(true)
	_baseline_is_new = baseline_is_new
	_baseline_name = baseline_name
	_anchor_position = anchor_position
	_script_area_size = script_area_size
	if _code_font == null:
		_code_font = ThemeDB.fallback_font
	_rebuild_lines()
	_update_labels()
	_usable_screen_rect = _screen_rect_at(anchor_position)
	_popup_bounds = popup_position_bounds(_usable_screen_rect, _parent_window_size())
	_size_limit = calculate_size_limit(_script_area_size, _usable_screen_rect.size)
	_apply_layout_density()
	_update_rollback_button()
	if _is_compact_layout():
		_rollback_button.text = "Rollback"
	_update_header_font_sizes()
	max_size = _size_limit
	min_size = Vector2i.ZERO
	var target_size := fit_size(_desired_size(), _size_limit)
	var target_position := clamped_popup_position(anchor_position, target_size, _popup_bounds)
	popup(Rect2i(target_position, target_size))
	grab_focus()
	_scroll.scroll_vertical = 0
	_scroll.scroll_horizontal = 0
	# Font metrics include the code, but the final control layout and popup
	# stylebox margins are only known after opening. Correct from measured
	# content, never from an arbitrary 640px/460px ceiling.
	_fit_passes = 0
	call_deferred("_fit_to_content")


## The script area and 80%-of-screen limits are independent. A zero component
## means that limit is unknown and does not constrain the corresponding axis.
static func calculate_size_limit(script_area_size: Vector2i, screen_size: Vector2i) -> Vector2i:
	var screen_limit := Vector2i.ZERO
	if screen_size.x > 0:
		screen_limit.x = maxi(1, int(floor(float(screen_size.x) * SCREEN_SIZE_RATIO)))
	if screen_size.y > 0:
		screen_limit.y = maxi(1, int(floor(float(screen_size.y) * SCREEN_SIZE_RATIO)))
	var result := screen_limit
	if script_area_size.x > 0:
		result.x = script_area_size.x if result.x <= 0 else mini(result.x, script_area_size.x)
	if script_area_size.y > 0:
		result.y = script_area_size.y if result.y <= 0 else mini(result.y, script_area_size.y)
	return result


static func fit_size(desired: Vector2i, limit: Vector2i) -> Vector2i:
	var result := Vector2i(maxi(1, desired.x), maxi(1, desired.y))
	if limit.x > 0:
		result.x = mini(result.x, limit.x)
	if limit.y > 0:
		result.y = mini(result.y, limit.y)
	return result


static func clamped_popup_position(anchor: Vector2i, popup_size: Vector2i, bounds: Rect2i) -> Vector2i:
	if bounds.size.x <= 0 or bounds.size.y <= 0:
		return anchor
	var max_x := maxi(bounds.position.x, bounds.position.x + bounds.size.x - popup_size.x)
	var max_y := maxi(bounds.position.y, bounds.position.y + bounds.size.y - popup_size.y)
	return Vector2i(clampi(anchor.x, bounds.position.x, max_x), clampi(anchor.y, bounds.position.y, max_y))


## Godot 4.8's embedded controls and popups share parent-local coordinates, while
## native popups use the screen rectangle. Keep position clamping in the same
## coordinate space as the anchor instead of applying a second window offset.
static func popup_position_bounds(screen_bounds: Rect2i, parent_window_size: Vector2i) -> Rect2i:
	if parent_window_size.x > 0 and parent_window_size.y > 0:
		return Rect2i(Vector2i.ZERO, parent_window_size)
	return screen_bounds


## Converge on the measured content size after layout, stopping at the script/screen
## limits. This can correct both an undersized first layout and an oversized one.
func _fit_to_content() -> void:
	if not visible or not is_instance_valid(_scroll) or not is_instance_valid(_lines_box):
		return
	_fit_passes += 1
	var fitted := fit_size(_desired_size(), _size_limit)
	if fitted != size:
		size = fitted
		position = clamped_popup_position(_anchor_position, size, _popup_bounds)
		if _fit_passes < MAX_FIT_PASSES:
			call_deferred("_fit_to_content")


## Every rendered diff line as text, kind, changed character spans, and the
## unchanged/changed text segments used to render it. Used by integration tests.
func get_line_entries() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for entry in _line_entries:
		var kind := str(entry.get("kind", ""))
		var spans: Array = entry.get("changed_spans", [])
		var segments: Array = []
		if kind == "removed" or kind == "added":
			segments = InlineDiff.segments(str(entry.get("text", "")), spans)
		result.append({
			"text": str(entry.get("text", "")),
			"kind": kind,
			"changed_spans": spans.duplicate(true),
			"segments": segments,
			"rendered_text": str(entry.get("rendered_text", entry.get("text", ""))),
		})
	return result


func get_rollback_button() -> Button:
	return _rollback_button


func get_size_limit() -> Vector2i:
	return _size_limit


func get_usable_screen_rect() -> Rect2i:
	return _usable_screen_rect


func get_diff_scroll_container() -> ScrollContainer:
	return _scroll


func is_showing_change() -> bool:
	return visible and not _line_entries.is_empty()


func get_summary_text() -> String:
	return _summary_label.text


func get_header_text() -> String:
	return _header_label.text


func _rebuild_lines() -> void:
	for child in _lines_box.get_children():
		_lines_box.remove_child(child)
		child.queue_free()
	_line_entries = []
	var old_lines: PackedStringArray = _hunk.get("old_lines", PackedStringArray())
	var new_lines: PackedStringArray = _hunk.get("new_lines", PackedStringArray())
	var highlight_data := _changed_spans_for_hunk(old_lines, new_lines, str(_hunk.get("kind", "modified")))
	var removed_spans: Array = highlight_data.get("removed", [])
	var added_spans: Array = highlight_data.get("added", [])
	var display_counts := _display_line_counts(old_lines.size(), new_lines.size())
	var removed_to_show := display_counts.x
	var added_to_show := display_counts.y
	var shown := 0
	for index in range(removed_to_show):
		var spans: Array = removed_spans[index] if index < removed_spans.size() else []
		_add_line(_strip_newline(str(old_lines[index])), "removed", spans)
		shown += 1
	for index in range(added_to_show):
		var spans: Array = added_spans[index] if index < added_spans.size() else []
		_add_line(_strip_newline(str(new_lines[index])), "added", spans)
		shown += 1
	var hidden: int = (old_lines.size() + new_lines.size()) - shown
	if hidden > 0:
		_add_line("… %d more line%s" % [hidden, "" if hidden == 1 else "s"], "note")


## Keep both sides visible in large hunks. Each side gets up to half the budget;
## unused rows from a short side go to the other side, and small hunks show all.
func _display_line_counts(old_count: int, new_count: int) -> Vector2i:
	if old_count + new_count <= MAX_DIFF_LINES:
		return Vector2i(old_count, new_count)
	var half_budget := int(MAX_DIFF_LINES / 2)
	var removed := mini(old_count, half_budget)
	var added := mini(new_count, MAX_DIFF_LINES - removed)
	if removed + added < MAX_DIFF_LINES:
		removed = mini(old_count, MAX_DIFF_LINES - added)
	return Vector2i(removed, added)


func _changed_spans_for_hunk(old_lines: PackedStringArray, new_lines: PackedStringArray, kind: String) -> Dictionary:
	# Highlight computation is bounded before alignment. A truncated whole-file
	# hunk can contain thousands of lines even though only 80 are rendered.
	if old_lines.size() > MAX_DIFF_LINES:
		old_lines = old_lines.slice(0, MAX_DIFF_LINES)
	if new_lines.size() > MAX_DIFF_LINES:
		new_lines = new_lines.slice(0, MAX_DIFF_LINES)
	var removed: Array = []
	var added: Array = []
	removed.resize(old_lines.size())
	added.resize(new_lines.size())
	if kind == "added":
		for index in range(new_lines.size()):
			added[index] = _whole_line_spans(_strip_newline(str(new_lines[index])))
		return {"removed": removed, "added": added}
	if kind == "deleted":
		for index in range(old_lines.size()):
			removed[index] = _whole_line_spans(_strip_newline(str(old_lines[index])))
		return {"removed": removed, "added": added}

	# Corresponding replacement lines normally have the same index. For unequal
	# hunks, choose the best aligned offset so an inserted line does not make
	# every following word look changed. Each rendered line is bounded by
	# MAX_DIFF_LINES, keeping this work small and deterministic.
	var offset := 0
	if old_lines.size() != new_lines.size() and not old_lines.is_empty() and not new_lines.is_empty():
		offset = _best_line_offset(old_lines, new_lines)
	var pair_count := mini(old_lines.size(), new_lines.size()) if old_lines.size() == new_lines.size() else 0
	if old_lines.size() == new_lines.size():
		for index in range(pair_count):
			_set_line_pair_spans(old_lines, new_lines, index, index, removed, added)
	else:
		var paired_new: Dictionary = {}
		for old_index in range(old_lines.size()):
			var new_index: int = old_index + offset
			if new_index < 0 or new_index >= new_lines.size():
				continue
			var old_text := _strip_newline(str(old_lines[old_index]))
			var new_text := _strip_newline(str(new_lines[new_index]))
			if old_text == new_text or _line_similarity(old_text, new_text) >= 0.25:
				_set_line_pair_spans(old_lines, new_lines, old_index, new_index, removed, added)
				paired_new[new_index] = true
		for old_index in range(old_lines.size()):
			if removed[old_index] == null:
				removed[old_index] = _whole_line_spans(_strip_newline(str(old_lines[old_index])))
		for new_index in range(new_lines.size()):
			if not paired_new.has(new_index):
				added[new_index] = _whole_line_spans(_strip_newline(str(new_lines[new_index])))
	return {"removed": removed, "added": added}


func _set_line_pair_spans(
	old_lines: PackedStringArray,
	new_lines: PackedStringArray,
	old_index: int,
	new_index: int,
	removed: Array,
	added: Array
) -> void:
	var comparison := InlineDiff.changed_spans(
		_strip_newline(str(old_lines[old_index])),
		_strip_newline(str(new_lines[new_index]))
	)
	removed[old_index] = comparison.get("original", [])
	added[new_index] = comparison.get("modified", [])


func _best_line_offset(old_lines: PackedStringArray, new_lines: PackedStringArray) -> int:
	var best_offset := 0
	var best_score := -1.0
	var divisor := float(maxi(old_lines.size(), new_lines.size()))
	var first_offset := maxi(-old_lines.size(), -MAX_ALIGNMENT_OFFSET)
	var last_offset := mini(new_lines.size(), MAX_ALIGNMENT_OFFSET)
	for candidate_offset in range(first_offset, last_offset + 1):
		var total := 0.0
		var pairs := 0
		for old_index in range(old_lines.size()):
			var new_index: int = old_index + candidate_offset
			if new_index < 0 or new_index >= new_lines.size():
				continue
			total += _line_similarity(
				_strip_newline(str(old_lines[old_index])),
				_strip_newline(str(new_lines[new_index]))
			)
			pairs += 1
		if pairs == 0:
			continue
		var score := total / divisor
		if score > best_score or (is_equal_approx(score, best_score) and abs(candidate_offset) < abs(best_offset)):
			best_score = score
			best_offset = candidate_offset
	return best_offset


func _line_similarity(original: String, modified: String) -> float:
	if original == modified:
		return 2.0
	# Alignment only needs a cheap similarity score, not another LCS. Common
	# prefix/suffix length is linear and keeps opening a large popup responsive.
	var longest := maxi(original.length(), modified.length())
	if longest == 0:
		return 2.0
	var prefix := 0
	var shared_limit := mini(original.length(), modified.length())
	while prefix < shared_limit and original.unicode_at(prefix) == modified.unicode_at(prefix):
		prefix += 1
	var suffix := 0
	var original_end := original.length()
	var modified_end := modified.length()
	while original_end > prefix and modified_end > prefix \
			and original.unicode_at(original_end - 1) == modified.unicode_at(modified_end - 1):
		original_end -= 1
		modified_end -= 1
		suffix += 1
	return float(prefix + suffix) / float(longest)


func _whole_line_spans(text: String) -> Array:
	if text.is_empty():
		return []
	return [{"start": 0, "end": text.length()}]


func _strip_newline(line: String) -> String:
	var text := line
	if text.ends_with("\r\n"):
		text = text.substr(0, text.length() - 2)
	elif text.ends_with("\n"):
		text = text.substr(0, text.length() - 1)
	elif text.ends_with("\r"):
		text = text.substr(0, text.length() - 1)
	return text


func _add_line(text: String, kind: String, changed_spans: Array = []) -> void:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var label := RichTextLabel.new()
	label.name = "DiffText"
	label.bbcode_enabled = true
	label.fit_content = true
	label.scroll_active = false
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	label.tab_size = 4
	label.selection_enabled = true
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.add_child(label)
	_lines_box.add_child(panel)
	var entry := {
		"text": text,
		"kind": kind,
		"changed_spans": changed_spans.duplicate(true),
		"panel": panel,
		"label": label,
		"rendered_text": text,
		"segments": [],
	}
	_line_entries.append(entry)
	_apply_line_style(entry)


func _apply_line_style(entry: Dictionary) -> void:
	var panel: PanelContainer = entry.get("panel") as PanelContainer
	var label: RichTextLabel = entry.get("label") as RichTextLabel
	if not is_instance_valid(panel) or not is_instance_valid(label):
		return
	var kind := str(entry.get("kind", "added"))
	var colors := GitColors.diff_colors_for(kind, _dark_theme)
	var background: Color = colors["line_background"]
	var line_text: Color = colors["line_text"]
	if kind == "note":
		background = Color(0.0, 0.0, 0.0, 0.0)
	var style := StyleBoxFlat.new()
	style.bg_color = background
	style.set_corner_radius_all(int(roundf(3.0 * _scale)))
	style.content_margin_left = int(roundf(6.0 * _scale))
	style.content_margin_right = int(roundf(6.0 * _scale))
	style.content_margin_top = int(roundf(1.0 * _scale))
	style.content_margin_bottom = int(roundf(1.0 * _scale))
	panel.add_theme_stylebox_override("panel", style)

	label.modulate = Color.WHITE
	label.add_theme_color_override("default_color", line_text)
	if _code_font != null:
		label.add_theme_font_override("normal_font", _code_font)
		label.add_theme_font_override("mono_font", _code_font)
	label.add_theme_font_size_override("normal_font_size", _code_font_size)
	label.add_theme_font_size_override("mono_font_size", _code_font_size)

	if kind == "note":
		var note_color := GitColors.color_for("ignored", _dark_theme)
		label.add_theme_color_override("default_color", note_color)
		label.text = _escape_bbcode(str(entry.get("text", "")))
		entry["rendered_text"] = str(entry.get("text", ""))
		entry["segments"] = []
	else:
		var prefix := "- " if kind == "removed" else "+ "
		var text := str(entry.get("text", ""))
		var spans: Array = entry.get("changed_spans", [])
		var segments: Array = InlineDiff.segments(text, spans)
		var rendered := _escape_bbcode(prefix)
		for segment in segments:
			var segment_text := _escape_bbcode(str(segment.get("text", "")))
			if bool(segment.get("changed", false)):
				rendered += "[color=#%s][bgcolor=#%s]%s[/bgcolor][/color]" % [
					colors["word_text"].to_html(false),
					colors["word_background"].to_html(false),
					segment_text,
				]
			else:
				rendered += segment_text
		label.text = rendered
		entry["rendered_text"] = prefix + text
		entry["segments"] = segments
	_update_line_minimum_size(entry)


func _update_line_minimum_size(entry: Dictionary) -> void:
	var label: RichTextLabel = entry.get("label") as RichTextLabel
	if not is_instance_valid(label):
		return
	var rendered_text := str(entry.get("rendered_text", entry.get("text", "")))
	var width := _measure_code_text(rendered_text)
	var height := _code_line_height()
	label.custom_minimum_size = Vector2(ceil(width), ceil(height))
	label.update_minimum_size()
	if is_instance_valid(_lines_box):
		_lines_box.update_minimum_size()


func _escape_bbcode(text: String) -> String:
	# Code can contain arbitrary tags. Only the word-highlight BBCode generated
	# by this script is allowed to be interpreted by RichTextLabel.
	return text.replace("[", "[lb]")


func _update_header_font_sizes() -> void:
	var header_font_size := maxi(11, int(roundf(float(_code_font_size) * 0.72)))
	_header_label.add_theme_font_size_override("font_size", header_font_size)
	_summary_label.add_theme_font_size_override("font_size", header_font_size)
	_rollback_button.add_theme_font_size_override("font_size", header_font_size)
	var secondary := GitColors.secondary_text_color(_dark_theme)
	_header_label.add_theme_color_override("font_color", secondary)
	_summary_label.add_theme_color_override("font_color", secondary)
	_header_label.modulate = Color.WHITE
	_summary_label.modulate = Color.WHITE


func _update_labels() -> void:
	var kind := str(_hunk.get("kind", "modified"))
	var old_count := int(_hunk.get("old_count", 0))
	var new_count := int(_hunk.get("new_count", 0))
	var line_number := int(_hunk.get("new_start", 0)) + 1
	match kind:
		"added":
			_header_label.text = "Added line %d" % line_number
		"deleted":
			_header_label.text = "Deleted at line %d" % line_number
		_:
			_header_label.text = "Change at line %d" % line_number
	var parts := PackedStringArray()
	if old_count > 0:
		parts.append("%d removed" % old_count)
	if new_count > 0:
		parts.append("%d added" % new_count)
	if parts.is_empty():
		_summary_label.text = "No lines"
	else:
		_summary_label.text = ", ".join(parts) + " · vs " + _baseline_name
	_header_label.tooltip_text = _header_label.text
	_summary_label.tooltip_text = _summary_label.text


func _is_compact_layout() -> bool:
	return (_size_limit.x > 0 and _size_limit.x < 180) or (_size_limit.y > 0 and _size_limit.y < 100)


func _apply_layout_density() -> void:
	var compact := _is_compact_layout()
	var margin_size := 2 if compact else 6
	_margin.add_theme_constant_override("margin_left", margin_size)
	_margin.add_theme_constant_override("margin_right", margin_size)
	_margin.add_theme_constant_override("margin_top", margin_size)
	_margin.add_theme_constant_override("margin_bottom", margin_size)
	_info_row.visible = not compact
	_separator.visible = not compact
	_close_button.visible = not compact
	_rollback_button.custom_minimum_size = Vector2.ZERO
	_margin.custom_minimum_size = Vector2.ZERO


func _update_rollback_button() -> void:
	if not is_instance_valid(_rollback_button):
		return
	var kind := str(_hunk.get("kind", "modified"))
	var old_count := int(_hunk.get("old_count", 0))
	var new_count := int(_hunk.get("new_count", 0))
	if _baseline_is_new:
		_rollback_button.text = "Remove added lines"
		_rollback_button.tooltip_text = "This file is untracked. Clear these added lines from the editor buffer (Ctrl+Z to undo). The file on disk is not deleted."
	elif kind == "deleted":
		_rollback_button.text = "Restore %d deleted line%s" % [old_count, "" if old_count == 1 else "s"]
		_rollback_button.tooltip_text = "Restore the deleted lines in the editor buffer (Ctrl+Z to undo)."
	elif kind == "added":
		_rollback_button.text = "Roll back %d added line%s" % [new_count, "" if new_count == 1 else "s"]
		_rollback_button.tooltip_text = "Remove the added lines from the editor buffer (Ctrl+Z to undo)."
	else:
		_rollback_button.text = "Rollback to " + _baseline_name
		_rollback_button.tooltip_text = "Replace these lines with the " + _baseline_name + " version in the editor buffer (Ctrl+Z to undo)."


## Size from the real font metrics and control minimums. The editor font size
## already includes UI scale, so it is not multiplied by that scale again.
func _desired_size() -> Vector2i:
	var popup_chrome := _popup_chrome_size()
	var chrome := _content_chrome_height()
	var lines_min := _lines_box.get_combined_minimum_size() if is_instance_valid(_lines_box) else Vector2.ZERO
	var minimum_diff_height := _scroll.custom_minimum_size.y if is_instance_valid(_scroll) else 0.0
	var diff_height := maxf(maxf(lines_min.y, _estimated_lines_height()), minimum_diff_height)
	var horizontal_chrome := popup_chrome.x + 4.0
	if is_instance_valid(_margin):
		horizontal_chrome += _margin.get_theme_constant("margin_left") + _margin.get_theme_constant("margin_right")
	if is_instance_valid(_scroll) and size.x > 0 and _scroll.size.x > 0:
		var measured_chrome := float(size.x) - _scroll.size.x
		if measured_chrome > 0.0:
			horizontal_chrome = measured_chrome + 2.0
	var required_diff_width := maxf(lines_min.x, _longest_line_width())
	var width := maxf(_content_chrome_width(), required_diff_width) + horizontal_chrome
	var height := chrome + diff_height + popup_chrome.y + 4.0
	return Vector2i(
		maxi(MIN_DESIRED_SIZE.x, int(ceil(width))),
		maxi(MIN_DESIRED_SIZE.y, int(ceil(height)))
	)


func _content_chrome_width() -> float:
	if not is_instance_valid(_margin) or _margin.get_child_count() == 0:
		return 0.0
	var result := 0.0
	var content := _margin.get_child(0) as VBoxContainer
	if not is_instance_valid(content):
		return result
	for child in content.get_children():
		if child == _scroll or not child is Control or not (child as Control).visible:
			continue
		result = maxf(result, (child as Control).get_combined_minimum_size().x)
	return result


func _content_chrome_height() -> float:
	if not is_instance_valid(_margin) or _margin.get_child_count() == 0:
		return 0.0
	var result: float = _margin.get_theme_constant("margin_top") + _margin.get_theme_constant("margin_bottom")
	var content := _margin.get_child(0) as VBoxContainer
	if not is_instance_valid(content):
		return result
	var children := content.get_children()
	var visible_children := 0
	for child in children:
		if not child is Control or not (child as Control).visible:
			continue
		visible_children += 1
		if child != _scroll:
			result += (child as Control).get_combined_minimum_size().y
	if visible_children > 1:
		result += content.get_theme_constant("separation") * (visible_children - 1)
	return result


func _longest_line_width() -> float:
	var longest := 0.0
	for entry in _line_entries:
		var rendered_text := str(entry.get("rendered_text", entry.get("text", "")))
		longest = maxf(longest, _measure_code_text(rendered_text) + 2.0 * _line_horizontal_padding())
	return longest


func _estimated_lines_height() -> float:
	var height := 0.0
	for entry in _line_entries:
		height += _code_line_height() + 2.0 * _line_vertical_padding()
	if _line_entries.size() > 1:
		height += float(_line_entries.size() - 1)
	return height


func _measure_code_text(text: String) -> float:
	if _code_font == null:
		_code_font = ThemeDB.fallback_font
	# RichTextLabel expands tabs to tab_size spaces. Measuring the equivalent
	# spaces makes the initial width accurate for ordinary indented code too.
	var measured_text := text.replace("\t", "    ")
	return _code_font.get_string_size(measured_text, HORIZONTAL_ALIGNMENT_LEFT, -1, maxi(_code_font_size, 10)).x


func _code_line_height() -> float:
	if _code_font == null:
		_code_font = ThemeDB.fallback_font
	return maxf(_code_font.get_height(maxi(_code_font_size, 10)), float(maxi(_code_font_size, 10)) + 2.0)


func _line_horizontal_padding() -> float:
	return roundf(6.0 * _scale)


func _line_vertical_padding() -> float:
	return roundf(1.0 * _scale)


func _popup_chrome_size() -> Vector2:
	var result := Vector2.ZERO
	var popup_style := get_theme_stylebox("panel")
	if popup_style != null:
		result.x = popup_style.get_margin(SIDE_LEFT) + popup_style.get_margin(SIDE_RIGHT)
		result.y = popup_style.get_margin(SIDE_TOP) + popup_style.get_margin(SIDE_BOTTOM)
	return result


func _parent_window_size() -> Vector2i:
	var parent := get_parent()
	var editor_window: Window = parent.get_window() if is_instance_valid(parent) else null
	if is_instance_valid(editor_window) and editor_window.gui_embed_subwindows:
		return editor_window.size
	return Vector2i.ZERO


func _screen_rect_at(anchor: Vector2i) -> Rect2i:
	var screen_anchor := anchor
	var parent := get_parent()
	var editor_window: Window = parent.get_window() if is_instance_valid(parent) else null
	if is_instance_valid(editor_window) and editor_window.gui_embed_subwindows:
		screen_anchor += editor_window.position
	var closest := Rect2i()
	var closest_distance := INF
	for screen in range(DisplayServer.get_screen_count()):
		var rect := DisplayServer.screen_get_usable_rect(screen)
		if rect.size.x <= 0 or rect.size.y <= 0:
			continue
		if rect.has_point(screen_anchor):
			return rect
		var center := Vector2(rect.position) + Vector2(rect.size) * 0.5
		var distance := center.distance_squared_to(Vector2(screen_anchor))
		if distance < closest_distance:
			closest = rect
			closest_distance = distance
	if closest.size.x > 0 and closest.size.y > 0:
		return closest
	return DisplayServer.screen_get_usable_rect()


func _on_rollback_pressed() -> void:
	rollback_requested.emit()


func _on_close_pressed() -> void:
	hide()
