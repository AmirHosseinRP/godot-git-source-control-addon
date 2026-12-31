extends SceneTree

const ChangePopup = preload("res://addons/git_source_control/ui/change_popup.gd")
const GitColors = preload("res://addons/git_source_control/ui/git_colors.gd")

var _assertions: int = 0
var _failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_test_size_limits_and_position()
	_test_changes_status_colors()
	await _test_changed_word_rendering()
	await _test_code_brackets_are_literal()
	await _test_added_and_deleted_hunks_render_content()
	await _test_content_fit_and_scroll_limits()
	await _test_multiline_alignment()
	await _test_large_diff_is_bounded()
	var exit_code: int = 0 if _failures == 0 else 1
	print("change_popup_test: %d passed, %d failed, %d assertions" % [
		_assertions - _failures, _failures, _assertions
	])
	quit(exit_code)


func _expect(condition: bool, label: String) -> bool:
	_assertions += 1
	if condition:
		return true
	_failures += 1
	printerr("FAIL: " + label)
	return false


func _expect_equal(actual: Variant, expected: Variant, label: String) -> bool:
	_assertions += 1
	if actual == expected:
		return true
	_failures += 1
	printerr("FAIL: %s\n  expected: %s\n  actual: %s" % [label, str(expected), str(actual)])
	return false


func _test_size_limits_and_position() -> void:
	_expect_equal(
		ChangePopup.calculate_size_limit(Vector2i(1200, 900), Vector2i(1920, 1080)),
		Vector2i(1536, 864),
		"popup limit is 80% of the screen even when the script area is smaller"
	)
	_expect_equal(
		ChangePopup.calculate_size_limit(Vector2i(800, 500), Vector2i(1920, 1080)),
		Vector2i(1536, 864),
		"the script area no longer caps the popup below the screen limit"
	)
	_expect_equal(
		ChangePopup.calculate_size_limit(Vector2i(700, 0), Vector2i(1920, 0)),
		Vector2i(1536, 0),
		"screen-known axes use the screen ratio independently of the script area"
	)
	_expect_equal(
		ChangePopup.calculate_size_limit(Vector2i(700, 400), Vector2i.ZERO),
		Vector2i(700, 400),
		"known script area remains a limit when screen metrics are unavailable"
	)
	_expect_equal(
		ChangePopup.calculate_size_limit(Vector2i.ZERO, Vector2i(1000, 500)),
		Vector2i(800, 400),
		"screen limit is exactly 80% when no script area is supplied"
	)
	_expect_equal(
		ChangePopup.calculate_size_limit(Vector2i.ZERO, Vector2i.ZERO),
		Vector2i.ZERO,
		"unknown metrics do not impose the old fixed small-window cap"
	)
	_expect_equal(
		ChangePopup.fit_size(Vector2i(1500, 1000), Vector2i(800, 400)),
		Vector2i(800, 400),
		"oversized desired content is clamped to the available limits"
	)
	_expect_equal(
		ChangePopup.fit_size(Vector2i(1500, 1000), Vector2i.ZERO),
		Vector2i(1500, 1000),
		"unknown limits do not truncate desired content"
	)
	_expect_equal(
		ChangePopup.clamped_popup_position(Vector2i(900, 700), Vector2i(400, 300), Rect2i(0, 0, 1000, 800)),
		Vector2i(600, 500),
		"wide popup moves left and up to stay on its screen"
	)
	_expect_equal(
		ChangePopup.clamped_popup_position(Vector2i(-50, -20), Vector2i(400, 300), Rect2i(0, 0, 1000, 800)),
		Vector2i(0, 0),
		"popup position never starts above or left of the usable screen"
	)
	_expect_equal(
		ChangePopup.clamped_popup_position(Vector2i(12, 34), Vector2i(400, 300), Rect2i()),
		Vector2i(12, 34),
		"unknown screen bounds leave the stripe anchor unchanged"
	)
	_expect_equal(
		ChangePopup.popup_position_bounds(Rect2i(0, 0, 1920, 1080), Vector2i(1100, 650)),
		Rect2i(0, 0, 1100, 650),
		"embedded popup clamps in the editor window's local coordinate space"
	)
	_expect_equal(
		ChangePopup.popup_position_bounds(Rect2i(0, 0, 1920, 1080), Vector2i.ZERO),
		Rect2i(0, 0, 1920, 1080),
		"native popup clamps against the usable screen rectangle"
	)


func _test_changes_status_colors() -> void:
	for dark_theme in [true, false]:
		_expect_equal(GitColors.for_change_entry({"display_code": "M", "color_key": "staged", "staged_only": true}, dark_theme), GitColors.color_for("modified", dark_theme), "staged-only modified M is blue in dark/light theme=" + str(dark_theme))
		_expect_equal(GitColors.for_change_entry({"display_code": "U", "untracked": true}, dark_theme), GitColors.color_for("untracked", dark_theme), "untracked U is green in dark/light theme=" + str(dark_theme))
		_expect_equal(GitColors.for_change_entry({"display_code": "D", "color_key": "deleted"}, dark_theme), GitColors.color_for("deleted", dark_theme), "deleted D is red in dark/light theme=" + str(dark_theme))
		_expect_equal(GitColors.for_change_entry({"display_code": "R", "color_key": "added"}, dark_theme), GitColors.color_for("added", dark_theme), "renamed R uses the added colour in dark/light theme=" + str(dark_theme))
		_expect_equal(GitColors.for_change_entry({"display_code": "C", "conflict": true}, dark_theme), GitColors.color_for("conflict", dark_theme), "conflict C uses the conflict colour in dark/light theme=" + str(dark_theme))
		_expect_equal(GitColors.for_change_entry({"display_code": "I", "ignored": true}, dark_theme), GitColors.color_for("ignored", dark_theme), "ignored I is muted in dark/light theme=" + str(dark_theme))
	_expect(GitColors.secondary_text_color(true).get_luminance() > GitColors.secondary_text_color(false).get_luminance(), "secondary text is light on dark themes and dark on light themes")
	_expect(GitColors.warning_text_color(true).get_luminance() > GitColors.warning_text_color(false).get_luminance(), "warning text is readable in dark and light themes")


func _test_changed_word_rendering() -> void:
	var popup: PopupPanel = await _new_popup()
	var hunk := _modified_hunk("var answer = 41\n", "var answer = 42\n")
	popup.call("show_hunk", hunk, false, "Git index", Vector2i(20, 20), Vector2i(1200, 700))
	await _wait_frames(3)

	var entries: Array = popup.call("get_line_entries")
	if _expect_equal(entries.size(), 2, "single-line modification renders removed and added rows"):
		_expect_equal(entries[0].get("text"), "var answer = 41", "removed line retains its exact code")
		_expect_equal(entries[1].get("text"), "var answer = 42", "added line retains its exact code")
		for entry in entries:
			var segments: Array = entry.get("segments", [])
			var reconstructed := ""
			var has_changed := false
			var has_unchanged := false
			for segment in segments:
				reconstructed += str(segment.get("text", ""))
				has_changed = has_changed or bool(segment.get("changed", false))
				has_unchanged = has_unchanged or not bool(segment.get("changed", false))
			_expect_equal(reconstructed, entry.get("text"), "inline segments reconstruct the exact " + str(entry.get("kind")) + " line")
			_expect(has_changed and has_unchanged, str(entry.get("kind")) + " line separates changed words from unchanged code")
			_expect(not (entry.get("changed_spans", []) as Array).is_empty(), str(entry.get("kind")) + " line exposes changed character spans")
			_expect((entry.get("rendered_text", "") as String).begins_with("- " if entry.get("kind") == "removed" else "+ "), "diff line retains its +/- prefix")

	var lines_box: VBoxContainer = popup.get("_lines_box") as VBoxContainer
	if _expect(lines_box.get_child_count() == 2, "both diff rows are real native panels"):
		var removed_panel: PanelContainer = lines_box.get_child(0) as PanelContainer
		var added_panel: PanelContainer = lines_box.get_child(1) as PanelContainer
		var removed_label: RichTextLabel = removed_panel.get_child(0) as RichTextLabel
		var added_label: RichTextLabel = added_panel.get_child(0) as RichTextLabel
		if _expect(is_instance_valid(removed_label) and is_instance_valid(added_label), "diff rows use RichTextLabel for inline word styling"):
			_expect(removed_label.bbcode_enabled and added_label.bbcode_enabled, "inline diff BBCode is enabled")
			_expect(removed_label.autowrap_mode == TextServer.AUTOWRAP_OFF and added_label.autowrap_mode == TextServer.AUTOWRAP_OFF, "diff code never wraps into misleading extra lines")
			_expect(removed_label.text.contains("[color=#") and removed_label.text.contains("[bgcolor=#"), "removed changed word has stronger foreground and background tags")
			_expect(added_label.text.contains("[color=#") and added_label.text.contains("[bgcolor=#"), "added changed word has stronger foreground and background tags")
		var removed_style: StyleBoxFlat = removed_panel.get_theme_stylebox("panel") as StyleBoxFlat
		var added_style: StyleBoxFlat = added_panel.get_theme_stylebox("panel") as StyleBoxFlat
		_expect_equal(removed_style.bg_color, GitColors.diff_colors_for("removed", true)["line_background"], "removed row uses the light red line background")
		_expect_equal(added_style.bg_color, GitColors.diff_colors_for("added", true)["line_background"], "added row uses the light green line background")

	var added_colors: Dictionary = GitColors.diff_colors_for("added", true)
	var removed_colors: Dictionary = GitColors.diff_colors_for("removed", true)
	_expect((added_colors["line_text"] as Color).g > (added_colors["line_text"] as Color).r, "added line text is light green")
	_expect((removed_colors["line_text"] as Color).r > (removed_colors["line_text"] as Color).g, "removed line text is light red")
	var added_line_color: Color = added_colors["line_background"]
	var added_word_color: Color = added_colors["word_background"]
	var removed_line_color: Color = removed_colors["line_background"]
	var removed_word_color: Color = removed_colors["word_background"]
	_expect((added_word_color.g - added_word_color.r) > (added_line_color.g - added_line_color.r), "added word background is more green than its line")
	_expect((removed_word_color.r - removed_word_color.g) > (removed_line_color.r - removed_line_color.g), "removed word background is more red than its line")

	var rollback: Button = popup.call("get_rollback_button") as Button
	_expect(is_instance_valid(rollback) and rollback.get_parent().get_index() == 0, "rollback button remains in the first row of the actual window")
	popup.hide()
	popup.queue_free()
	await _wait_frames(2)


func _test_code_brackets_are_literal() -> void:
	var popup: PopupPanel = await _new_popup()
	var hunk := _modified_hunk("var tags = [old_color]\n", "var tags = [new_color]\n")
	popup.call("show_hunk", hunk, false, "Git index", Vector2i.ZERO, Vector2i(900, 400))
	await _wait_frames(2)
	var lines_box: VBoxContainer = popup.get("_lines_box") as VBoxContainer
	if _expect(lines_box.get_child_count() == 2, "code containing brackets still renders both diff rows"):
		var removed_label: RichTextLabel = (lines_box.get_child(0) as PanelContainer).get_child(0) as RichTextLabel
		var added_label: RichTextLabel = (lines_box.get_child(1) as PanelContainer).get_child(0) as RichTextLabel
		_expect_equal(removed_label.get_parsed_text(), "- var tags = [old_color]", "removed code brackets are displayed literally rather than parsed as BBCode")
		_expect_equal(added_label.get_parsed_text(), "+ var tags = [new_color]", "added code brackets are displayed literally rather than parsed as BBCode")
	popup.hide()
	popup.queue_free()
	await _wait_frames(2)


func _test_content_fit_and_scroll_limits() -> void:
	var popup: PopupPanel = await _new_popup()
	var medium_line := "var value = \"" + "x".repeat(100) + "\"\n"
	var medium_hunk := _modified_hunk("var value = \"old\"\n", medium_line)
	popup.call("show_hunk", medium_hunk, false, "Git index", Vector2i(10, 10), Vector2i(1200, 600))
	await _wait_frames(4)
	var limit: Vector2i = popup.call("get_size_limit")
	var scroll: ScrollContainer = popup.call("get_diff_scroll_container") as ScrollContainer
	_expect(popup.size.x > 0 and popup.size.y > 0, "change window opens with a real content-fitted size")
	_expect(not scroll.get_v_scroll_bar().visible, "content that fits the available space does not scroll vertically; size=" + str(popup.size))
	if limit.x > 760:
		_expect(popup.size.x > 640, "long line grows beyond the old fixed 640px width when the script and screen have room; actual=" + str(popup.size) + " limit=" + str(limit))
		_expect(not scroll.get_h_scroll_bar().visible, "content that fits the available space does not scroll horizontally")
	if limit.x > 0:
		_expect(popup.size.x <= limit.x, "change window never exceeds its horizontal limit; actual=" + str(popup.size) + " limit=" + str(limit))
	if limit.y > 0:
		_expect(popup.size.y <= limit.y, "change window never exceeds its vertical limit; actual=" + str(popup.size) + " limit=" + str(limit))

	var very_long_line := "var value = \"" + "y".repeat(450) + "\"\n"
	var small_hunk := _modified_hunk("var value = \"old\"\n", very_long_line)
	popup.call("show_hunk", small_hunk, false, "Git index", Vector2i(10, 10), Vector2i(480, 320))
	await _wait_frames(4)
	limit = popup.call("get_size_limit")
	_expect(popup.size.x <= 480, "very long code is capped at the smaller script-window width; actual=" + str(popup.size))
	_expect(popup.size.y <= 320, "popup remains within the script-window height; actual=" + str(popup.size))
	if limit.x > 0:
		_expect(popup.size.x <= limit.x, "very long code stays within the combined script/screen limit")
	_expect(scroll.get_h_scroll_bar().visible, "horizontal scrollbar appears only when the line exceeds the available limit")

	var old_lines := PackedStringArray()
	var new_lines := PackedStringArray()
	for index in range(100):
		old_lines.append("var old_%d = %d\n" % [index, index])
		new_lines.append("var new_%d = %d\n" % [index, index])
	var tall_hunk := {
		"kind": "modified",
		"old_start": 0,
		"old_count": old_lines.size(),
		"new_start": 0,
		"new_count": new_lines.size(),
		"old_lines": old_lines,
		"new_lines": new_lines,
	}
	popup.call("show_hunk", tall_hunk, false, "Git index", Vector2i(10, 10), Vector2i(900, 240))
	await _wait_frames(4)
	_expect(popup.size.y <= 240, "tall diff is capped at the script-window height; actual=" + str(popup.size))
	_expect(scroll.get_v_scroll_bar().visible, "vertical scrollbar appears when the complete diff exceeds the available height")

	var tiny_hunk := _modified_hunk("var old_value = 1\n", "var new_value = 2\n")
	popup.call("show_hunk", tiny_hunk, false, "Git index", Vector2i(10, 10), Vector2i(150, 90))
	await _wait_frames(4)
	_expect(popup.size.x <= 150 and popup.size.y <= 90, "tiny script area uses compact layout and never forces an oversized window; actual=" + str(popup.size))
	var compact_rollback: Button = popup.call("get_rollback_button") as Button
	_expect(is_instance_valid(compact_rollback) and compact_rollback.is_visible_in_tree(), "compact popup retains a visible rollback button")
	popup.hide()
	popup.queue_free()
	await _wait_frames(2)


func _test_added_and_deleted_hunks_render_content() -> void:
	# Pure added and deleted hunks once rendered as empty tinted rows: their
	# whole-line highlight spans were untyped arrays, which aborted row
	# rendering inside InlineDiff.segments() before the label text was set.
	var popup: PopupPanel = await _new_popup()
	var added_hunk := {
		"kind": "added",
		"old_start": 0,
		"old_count": 0,
		"new_start": 2,
		"new_count": 2,
		"old_lines": PackedStringArray(),
		"new_lines": PackedStringArray(["\tprint(\"brand new\")\n", "\tvar tags = [a]\n"]),
	}
	popup.call("show_hunk", added_hunk, false, "Git index", Vector2i(20, 20), Vector2i(1200, 700))
	await _wait_frames(3)
	var entries: Array = popup.call("get_line_entries")
	if _expect_equal(entries.size(), 2, "pure added hunk renders one row per added line"):
		for index in range(entries.size()):
			var entry: Dictionary = entries[index]
			_expect_equal(str(entry.get("kind", "")), "added", "added row %d keeps its kind" % index)
			_expect((entry.get("rendered_text", "") as String).begins_with("+ "), "added row %d keeps its + prefix" % index)
			_expect(not (entry.get("changed_spans", []) as Array).is_empty(), "added row %d exposes whole-line changed spans" % index)
		_expect_equal(str(entries[0].get("text", "")), "\tprint(\"brand new\")", "first added row keeps its exact code")
		_expect_equal(str(entries[1].get("text", "")), "\tvar tags = [a]", "second added row keeps its exact bracketed code")
		var lines_box: VBoxContainer = popup.get("_lines_box") as VBoxContainer
		if _expect(lines_box.get_child_count() == 2, "pure added hunk renders both real rows"):
			var first_label: RichTextLabel = (lines_box.get_child(0) as PanelContainer).get_child(0) as RichTextLabel
			var second_label: RichTextLabel = (lines_box.get_child(1) as PanelContainer).get_child(0) as RichTextLabel
			if _expect(is_instance_valid(first_label) and is_instance_valid(second_label), "added rows use RichTextLabel"):
				_expect_equal(first_label.get_parsed_text(), "+ \tprint(\"brand new\")", "added row shows its code instead of an empty green line")
				_expect_equal(second_label.get_parsed_text(), "+ \tvar tags = [a]", "bracketed added code renders literally instead of an empty green line")
			var added_style: StyleBoxFlat = (lines_box.get_child(0) as PanelContainer).get_theme_stylebox("panel") as StyleBoxFlat
			if _expect(is_instance_valid(added_style), "added row keeps its real background stylebox"):
				_expect_equal(added_style.bg_color, GitColors.diff_colors_for("added", true)["line_background"], "added row uses the light green line background")

	var deleted_hunk := {
		"kind": "deleted",
		"old_start": 1,
		"old_count": 1,
		"new_start": 1,
		"new_count": 0,
		"old_lines": PackedStringArray(["\treturn \"gone line\"\n"]),
		"new_lines": PackedStringArray(),
	}
	popup.call("show_hunk", deleted_hunk, false, "Git index", Vector2i(20, 20), Vector2i(1200, 700))
	await _wait_frames(3)
	entries = popup.call("get_line_entries")
	if _expect_equal(entries.size(), 1, "pure deleted hunk renders its removed line"):
		_expect_equal(str(entries[0].get("text", "")), "\treturn \"gone line\"", "deleted row keeps its exact code")
		_expect((entries[0].get("rendered_text", "") as String).begins_with("- "), "deleted row keeps its - prefix")
		var lines_box: VBoxContainer = popup.get("_lines_box") as VBoxContainer
		if _expect(lines_box.get_child_count() == 1, "deleted hunk renders its real row"):
			var removed_label: RichTextLabel = (lines_box.get_child(0) as PanelContainer).get_child(0) as RichTextLabel
			if _expect(is_instance_valid(removed_label), "deleted row uses RichTextLabel"):
				_expect_equal(removed_label.get_parsed_text(), "- \treturn \"gone line\"", "deleted row shows its code instead of an empty red line")

	var blank_hunk := {
		"kind": "added",
		"old_start": 0,
		"old_count": 0,
		"new_start": 1,
		"new_count": 1,
		"old_lines": PackedStringArray(),
		"new_lines": PackedStringArray(["\n"]),
	}
	popup.call("show_hunk", blank_hunk, false, "Git index", Vector2i(20, 20), Vector2i(1200, 700))
	await _wait_frames(3)
	var lines_box: VBoxContainer = popup.get("_lines_box") as VBoxContainer
	if _expect(lines_box.get_child_count() == 1, "blank added line renders one row"):
		var blank_label: RichTextLabel = (lines_box.get_child(0) as PanelContainer).get_child(0) as RichTextLabel
		if _expect(is_instance_valid(blank_label), "blank added row uses RichTextLabel"):
			_expect_equal(blank_label.get_parsed_text(), "+ ", "a blank added line renders as a bare + row")
	popup.hide()
	popup.queue_free()
	await _wait_frames(2)


func _test_multiline_alignment() -> void:
	var popup: PopupPanel = await _new_popup()
	var old_lines := PackedStringArray(["return old_value\n"])
	var new_lines := PackedStringArray(["# inserted comment\n", "return new_value\n"])
	var hunk := {
		"kind": "modified",
		"old_start": 0,
		"old_count": 1,
		"new_start": 0,
		"new_count": 2,
		"old_lines": old_lines,
		"new_lines": new_lines,
	}
	var result: Dictionary = popup.call("_changed_spans_for_hunk", old_lines, new_lines, "modified")
	var removed: Array = result.get("removed", [])
	var added: Array = result.get("added", [])
	if _expect(removed.size() == 1 and added.size() == 2, "unequal hunk returns highlight data for every displayed line"):
		_expect(not (removed[0] as Array).is_empty(), "aligned old line highlights its changed word")
		_expect_equal((added[0] as Array), [{"start": 0, "end": "# inserted comment".length()}], "unpaired inserted line is highlighted as fully added")
		_expect(not (added[1] as Array).is_empty(), "aligned new line highlights only its changed word rather than the inserted comment")
	popup.queue_free()
	await _wait_frames(2)


func _test_large_diff_is_bounded() -> void:
	var popup: PopupPanel = await _new_popup()
	var old_lines := PackedStringArray()
	var new_lines := PackedStringArray()
	for index in range(2000):
		old_lines.append("var old_%d = %d\n" % [index, index])
		new_lines.append("var new_%d = %d\n" % [index, index])
	var hunk := {
		"kind": "modified",
		"old_start": 0,
		"old_count": old_lines.size(),
		"new_start": 0,
		"new_count": new_lines.size(),
		"old_lines": old_lines,
		"new_lines": new_lines,
	}
	popup.call("show_hunk", hunk, false, "Git index", Vector2i.ZERO, Vector2i(900, 500))
	await _wait_frames(3)
	var entries: Array = popup.call("get_line_entries")
	_expect(entries.size() <= ChangePopup.MAX_DIFF_LINES + 1, "very large diff renders at most the bounded lines plus a hidden-line note")
	var removed_count := 0
	var added_count := 0
	for entry in entries:
		if entry.get("kind") == "removed":
			removed_count += 1
		elif entry.get("kind") == "added":
			added_count += 1
	_expect(removed_count >= 40 and added_count >= 40, "large hunk displays both removed and added lines instead of only removals")
	if not entries.is_empty():
		_expect_equal(entries[-1].get("kind"), "note", "large diff reports its omitted lines without unbounded alignment work")
		var lines_box: VBoxContainer = popup.get("_lines_box") as VBoxContainer
		if lines_box.get_child_count() > 0:
			var note_style: StyleBoxFlat = (lines_box.get_child(lines_box.get_child_count() - 1) as PanelContainer).get_theme_stylebox("panel") as StyleBoxFlat
			_expect_equal(note_style.bg_color.a, 0.0, "hidden-line note has a neutral transparent background")
	_expect_equal(popup.call("_display_line_counts", 2000, 2000), Vector2i(40, 40), "large display budget is split between both sides")
	_expect_equal(popup.call("_display_line_counts", 2000, 1), Vector2i(79, 1), "short added side is preserved while the other side uses remaining rows")
	_expect_equal(popup.call("_display_line_counts", 1, 2000), Vector2i(1, 79), "short removed side is preserved while the other side uses remaining rows")
	popup.hide()
	popup.queue_free()
	await _wait_frames(2)


func _new_popup() -> PopupPanel:
	var popup := ChangePopup.new()
	root.add_child(popup)
	popup.call("configure", true, 1.0)
	return popup


func _modified_hunk(original: String, modified: String) -> Dictionary:
	return {
		"kind": "modified",
		"old_start": 0,
		"old_count": 1,
		"new_start": 0,
		"new_count": 1,
		"old_lines": PackedStringArray([original]),
		"new_lines": PackedStringArray([modified]),
	}


func _wait_frames(count: int) -> void:
	for frame in range(count):
		await process_frame
