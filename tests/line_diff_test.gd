extends SceneTree

const LineDiff = preload("res://addons/git_source_control/core/line_diff.gd")

var _assertions: int = 0
var _failures: int = 0
var _rng_state: int = 0x13579BDF


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_test_empty_and_equal()
	_test_final_newlines_and_blank_lines()
	_test_insertions_and_deletions_at_boundaries()
	_test_eol_unicode_and_bom()
	_test_hunk_grouping_and_repeated_lines()
	_test_rollback_kinds_and_multiple_hunks()
	_test_unrelated_edits_and_staleness()
	_test_malformed_hunks()
	_test_normalized_rollback()
	_test_boundary_staleness()
	_test_small_sequence_matrix()
	_test_randomized_sequences()
	_test_limits()
	_finish()


func _finish() -> void:
	var exit_code: int = 0 if _failures == 0 else 1
	print("line_diff_test: %d passed, %d failed, %d assertions" % [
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


func _expect_no_diff(result: Dictionary, label: String) -> void:
	var hunks: Array[Dictionary] = result["hunks"]
	_expect(hunks.is_empty(), label + ": no hunks")
	_expect_equal(result["line_markers"], {}, label + ": no line markers")
	_expect_equal(result["deleted_markers"], {}, label + ": no deleted markers")
	_expect_equal(result["truncated"], false, label + ": not truncated")


func _expect_hunk(
	hunk: Dictionary,
	kind: String,
	old_start: int,
	old_lines: PackedStringArray,
	new_start: int,
	new_lines: PackedStringArray,
	label: String
) -> void:
	_expect_equal(hunk.get("kind"), kind, label + ": kind")
	_expect_equal(hunk.get("old_start"), old_start, label + ": old_start")
	_expect_equal(hunk.get("old_count"), old_lines.size(), label + ": old_count")
	_expect_equal(hunk.get("new_start"), new_start, label + ": new_start")
	_expect_equal(hunk.get("new_count"), new_lines.size(), label + ": new_count")
	_expect_equal(hunk.get("old_lines"), old_lines, label + ": old_lines")
	_expect_equal(hunk.get("new_lines"), new_lines, label + ": new_lines")
	_expect_equal(hunk.get("truncated"), false, label + ": hunk not truncated")


func _expect_line_marker(
	result: Dictionary,
	line_index: int,
	kind: String,
	hunk_index: int,
	label: String
) -> void:
	var markers: Dictionary = result["line_markers"]
	if not _expect(markers.has(line_index), label + ": line marker exists"):
		return
	var marker: Dictionary = markers[line_index]
	_expect_equal(marker.get("kind"), kind, label + ": marker kind")
	_expect_equal(marker.get("hunk"), hunk_index, label + ": marker hunk")


func _expect_rollback(
	original: String,
	current: String,
	hunk: Dictionary,
	expected: String,
	label: String
) -> Dictionary:
	var result: Dictionary = LineDiff.rollback(original, current, hunk)
	_expect_equal(result["ok"], true, label + ": rollback succeeds")
	_expect_equal(result["error"], "", label + ": rollback has no error")
	_expect_equal(result["text"], expected, label + ": rollback text")
	return result


func _expect_rejected(original: String, current: String, hunk: Dictionary, label: String) -> void:
	var result: Dictionary = LineDiff.rollback(original, current, hunk)
	_expect_equal(result["ok"], false, label + ": rejected")
	var error: String = result["error"]
	_expect(not error.is_empty(), label + ": error is nonempty")
	_expect_equal(result["text"], current, label + ": current input is preserved exactly")


func _test_empty_and_equal() -> void:
	_expect_no_diff(LineDiff.diff("", ""), "empty to empty")
	_expect_no_diff(LineDiff.diff("a\n\nb\n", "a\n\nb\n"), "identical blank lines")

	var result: Dictionary = LineDiff.diff("", "a\nb")
	var hunks: Array[Dictionary] = result["hunks"]
	_expect_equal(hunks.size(), 1, "empty original: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "added", 0, PackedStringArray(), 0,
			PackedStringArray(["a\n", "b"]), "empty original adds all content"
		)
	_expect_equal(result["line_markers"], {
		0: {"kind": "added", "hunk": 0}, 1: {"kind": "added", "hunk": 0}
	}, "empty original: editor line markers")
	_expect_equal(result["deleted_markers"], {}, "empty original: no deletion boundary")
	_expect_equal(result["truncated"], false, "empty original: not truncated")

	result = LineDiff.diff("", "a\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "empty to one terminated line: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "added", 0, PackedStringArray(), 0,
			PackedStringArray(["a\n"]), "empty to terminated line"
		)
	_expect_equal(result["line_markers"], {
		0: {"kind": "added", "hunk": 0}, 1: {"kind": "added", "hunk": 0}
	}, "added terminal LF includes blank EOF editor line")
	_expect_rollback("", "a\n", hunks[0], "", "rollback entire added file")

	result = LineDiff.diff("", "\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "empty to blank content line: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "added", 0, PackedStringArray(), 0,
			PackedStringArray(["\n"]), "empty to LF"
		)
	_expect_equal(result["line_markers"], {
		0: {"kind": "added", "hunk": 0}, 1: {"kind": "added", "hunk": 0}
	}, "empty to LF: both actual editor lines marked")

	result = LineDiff.diff("a\nb\n", "")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "empty current: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "deleted", 0, PackedStringArray(["a\n", "b\n"]), 0,
			PackedStringArray(), "empty current deletes all content"
		)
	_expect_equal(result["line_markers"], {}, "empty current: no added/modified lines")
	_expect_equal(result["deleted_markers"], {0: 0}, "empty current: deletion at editor line zero")
	_expect_rollback("a\nb\n", "", hunks[0], "a\nb\n", "rollback entire deleted file")

	result = LineDiff.diff("\n", "")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "delete sole blank content line: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "deleted", 0, PackedStringArray(["\n"]), 0,
			PackedStringArray(), "sole LF is one deleted token"
		)
	_expect_equal(result["deleted_markers"], {0: 0}, "sole LF deleted at empty editor line zero")


func _test_final_newlines_and_blank_lines() -> void:
	var result: Dictionary = LineDiff.diff("a", "a\n")
	var hunks: Array[Dictionary] = result["hunks"]
	_expect_equal(hunks.size(), 1, "add final LF: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "modified", 0, PackedStringArray(["a"]), 0,
			PackedStringArray(["a\n"]), "final LF modifies last content line"
		)
	_expect_equal(result["line_markers"], {
		0: {"kind": "modified", "hunk": 0}, 1: {"kind": "modified", "hunk": 0}
	}, "add final LF marks last line and blank EOF line")
	_expect_equal(result["deleted_markers"], {}, "add final LF is not a deletion")
	_expect_rollback("a", "a\n", hunks[0], "a", "remove added final LF")

	result = LineDiff.diff("a\n", "a")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "remove final LF: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "modified", 0, PackedStringArray(["a\n"]), 0,
			PackedStringArray(["a"]), "removed final LF modifies last line"
		)
	_expect_equal(result["line_markers"], {
		0: {"kind": "modified", "hunk": 0}
	}, "remove final LF has no remaining blank EOF line")
	_expect_equal(result["deleted_markers"], {}, "removed final LF is a modification")
	_expect_rollback("a\n", "a", hunks[0], "a\n", "restore removed final LF")

	result = LineDiff.diff("a\n", "a\n\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "append blank line: one added token")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "added", 1, PackedStringArray(), 1,
			PackedStringArray(["\n"]), "append LF-only content line"
		)
	_expect_equal(result["line_markers"], {
		1: {"kind": "added", "hunk": 0}, 2: {"kind": "added", "hunk": 0}
	}, "appended blank line and its blank EOF line")
	_expect_rollback("a\n", "a\n\n", hunks[0], "a\n", "rollback appended blank line")

	result = LineDiff.diff("a\n\n", "a\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "delete blank line: one deleted token")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "deleted", 1, PackedStringArray(["\n"]), 1,
			PackedStringArray(), "delete LF-only content line"
		)
	_expect_equal(result["deleted_markers"], {1: 0}, "deleted blank line uses insertion boundary")
	_expect_rollback("a\n\n", "a\n", hunks[0], "a\n\n", "rollback deleted blank line")

	result = LineDiff.diff("a\n\nb", "a\nb")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "delete internal blank line: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "deleted", 1, PackedStringArray(["\n"]), 1,
			PackedStringArray(), "internal blank content line deleted"
		)
	_expect_equal(result["deleted_markers"], {1: 0}, "internal blank deletion boundary")

	result = LineDiff.diff("\n", "\n\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "blank file gains a blank line")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "added", 1, PackedStringArray(), 1,
			PackedStringArray(["\n"]), "repeated LF tokens retained"
		)
	_expect_rollback("\n", "\n\n", hunks[0], "\n", "rollback added LF among repeated LF tokens")

	result = LineDiff.diff("\n\n", "\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "blank file loses a blank line")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "deleted", 1, PackedStringArray(["\n"]), 1,
			PackedStringArray(), "one repeated LF deleted"
		)

	result = LineDiff.diff("b", "\nb")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "insert blank line at start")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "added", 0, PackedStringArray(), 0,
			PackedStringArray(["\n"]), "initial LF inserted"
		)
	_expect_equal(result["line_markers"], {
		0: {"kind": "added", "hunk": 0}
	}, "initial blank line does not mark unchanged following line")


func _test_insertions_and_deletions_at_boundaries() -> void:
	var result: Dictionary = LineDiff.diff("b\nc", "a\nb\nc")
	var hunks: Array[Dictionary] = result["hunks"]
	_expect_equal(hunks.size(), 1, "insert at start: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "added", 0, PackedStringArray(), 0,
			PackedStringArray(["a\n"]), "pure insertion at start"
		)
	_expect_equal(result["line_markers"], {0: {"kind": "added", "hunk": 0}}, "start insertion marker")

	result = LineDiff.diff("a\nb", "a\nb\nc")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "append unterminated line: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "added", 2, PackedStringArray(), 2,
			PackedStringArray(["c"]), "pure insertion at end"
		)
	_expect_equal(result["line_markers"], {2: {"kind": "added", "hunk": 0}}, "end insertion marker")
	if hunks.size() == 1:
		_expect_equal(hunks[0]["has_boundary_before"], true, "end insertion records EOL boundary")
		_expect_equal(hunks[0]["old_boundary_line"], "b", "end insertion records old unterminated line")
		_expect_equal(hunks[0]["new_boundary_line"], "b\n", "end insertion records new terminated line")
		_expect_rollback("a\nb", "a\nb\nc", hunks[0], "a\nb", "end insertion restores unterminated original")

	result = LineDiff.diff("a\nb", "a\nb\nc\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "append terminated line: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "added", 2, PackedStringArray(), 2,
			PackedStringArray(["c\n"]), "terminated insertion at end"
		)
	_expect_equal(result["line_markers"], {
		2: {"kind": "added", "hunk": 0}, 3: {"kind": "added", "hunk": 0}
	}, "appended terminated line includes blank EOF marker")

	result = LineDiff.diff("a\nb\nc", "b\nc")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "delete at start: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "deleted", 0, PackedStringArray(["a\n"]), 0,
			PackedStringArray(), "pure deletion at start"
		)
	_expect_equal(result["deleted_markers"], {0: 0}, "start deletion boundary")

	result = LineDiff.diff("a\nb\nc", "a\nb")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "delete unterminated last line: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "deleted", 2, PackedStringArray(["c"]), 2,
			PackedStringArray(), "last content line deleted"
		)
	_expect_equal(result["deleted_markers"], {1: 0}, "past-end deletion clamps to actual last editor line")
	if hunks.size() == 1:
		_expect_equal(hunks[0]["has_boundary_before"], true, "end deletion records EOL boundary")
		_expect_equal(hunks[0]["old_boundary_line"], "b\n", "end deletion records old terminated line")
		_expect_equal(hunks[0]["new_boundary_line"], "b", "end deletion records new unterminated line")
		_expect_rollback("a\nb\nc", "a\nb", hunks[0], "a\nb\nc", "end deletion restores terminated boundary")

	result = LineDiff.diff("a\nb", "a")
	_expect_equal(result["deleted_markers"], {0: 0}, "deletion boundary clamps to line zero")
	hunks = result["hunks"]
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "deleted", 1, PackedStringArray(["b"]), 1,
			PackedStringArray(), "delete last line from unterminated file"
		)
		_expect_rollback("a\nb", "a", hunks[0], "a\nb", "last deletion restores separating LF")
	result = LineDiff.diff("a\nb\n", "a\n")
	_expect_equal(result["deleted_markers"], {1: 0}, "deletion boundary may clamp to blank EOF editor line")

	result = LineDiff.diff("a\nb\nc\n", "a\nc\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "delete middle line: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "deleted", 1, PackedStringArray(["b\n"]), 1,
			PackedStringArray(), "middle deletion has empty new range"
		)
	_expect_equal(result["deleted_markers"], {1: 0}, "middle deletion boundary")
	_expect_equal(result["line_markers"], {}, "deletion has no line markers")

	result = LineDiff.diff("a\nb\n", "a\nb\nc")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "insert after terminated file: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "added", 2, PackedStringArray(), 2,
			PackedStringArray(["c"]), "insert after prior blank EOF is content insertion"
		)
	_expect_equal(result["line_markers"], {2: {"kind": "added", "hunk": 0}}, "new final unterminated line marked")


func _test_eol_unicode_and_bom() -> void:
	_expect_no_diff(
		LineDiff.diff("\ufeffa\r\n\r\n😀\rβ\rc", "\ufeffa\n\n😀\nβ\nc"),
		"CRLF and lone CR normalize exactly, including blank and Unicode lines"
	)
	_expect_no_diff(LineDiff.diff("a\rb\rc", "a\nb\nc"), "lone CR-only file")
	_expect_no_diff(LineDiff.diff("a\r", "a\n"), "lone terminal CR is a terminal LF")

	var result: Dictionary = LineDiff.diff("\ufeffa\nb\n", "\ufeffa\nB\n")
	var hunks: Array[Dictionary] = result["hunks"]
	_expect_equal(hunks.size(), 1, "BOM before unchanged prefix: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "modified", 1, PackedStringArray(["b\n"]), 1,
			PackedStringArray(["B\n"]), "BOM is not stripped or counted as an extra line"
		)
	_expect_rollback("\ufeffa\nb\n", "\ufeffa\nB\n", hunks[0], "\ufeffa\nb\n", "rollback retains original BOM")

	result = LineDiff.diff("\ufeffa\n", "a\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "remove BOM: one modified first line")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "modified", 0, PackedStringArray(["\ufeffa\n"]), 0,
			PackedStringArray(["a\n"]), "BOM is ordinary first-line content"
		)
	_expect_rollback("\ufeffa\n", "a\n", hunks[0], "\ufeffa\n", "rollback restores BOM")

	result = LineDiff.diff("e\u0301\n", "\u00e9\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "combining sequence is not normalized to precomposed character")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "modified", 0, PackedStringArray(["e\u0301\n"]), 0,
			PackedStringArray(["\u00e9\n"]), "Unicode scalar sequences remain exact"
		)
	_expect_rollback("e\u0301\n", "\u00e9\n", hunks[0], "e\u0301\n", "rollback exact combining Unicode text")

	result = LineDiff.diff("😀\n", "😺\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "emoji replacement: one hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "modified", 0, PackedStringArray(["😀\n"]), 0,
			PackedStringArray(["😺\n"]), "emoji content token is exact"
		)
	_expect_rollback("😀\n", "😺\n", hunks[0], "😀\n", "rollback emoji line")

	result = LineDiff.diff(" a \n\tb\n", "a\n\tb\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "spaces are not stripped")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "modified", 0, PackedStringArray([" a \n"]), 0,
			PackedStringArray(["a\n"]), "leading spaces remain significant"
		)

	result = LineDiff.diff("\ufeff", "")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "BOM-only file deletion")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "deleted", 0, PackedStringArray(["\ufeff"]), 0,
			PackedStringArray(), "BOM-only content token is not empty"
		)
	_expect_rollback("\ufeff", "", hunks[0], "\ufeff", "rollback BOM-only deleted file")


func _test_hunk_grouping_and_repeated_lines() -> void:
	var result: Dictionary = LineDiff.diff("a\nb\nc\nd\ne\n", "a\nB\nX\nY\nd\nE\n")
	var hunks: Array[Dictionary] = result["hunks"]
	_expect_equal(hunks.size(), 2, "two separated change regions produce two hunks")
	if hunks.size() == 2:
		_expect_hunk(
			hunks[0], "modified", 1, PackedStringArray(["b\n", "c\n"]), 1,
			PackedStringArray(["B\n", "X\n", "Y\n"]), "adjacent deletion and insertion form one modified hunk"
		)
		_expect_hunk(
			hunks[1], "modified", 4, PackedStringArray(["e\n"]), 5,
			PackedStringArray(["E\n"]), "second hunk accounts for inserted-line offset"
		)
	_expect_equal(result["line_markers"], {
		1: {"kind": "modified", "hunk": 0},
		2: {"kind": "modified", "hunk": 0},
		3: {"kind": "modified", "hunk": 0},
		5: {"kind": "modified", "hunk": 1},
		6: {"kind": "modified", "hunk": 1},
	}, "grouped hunk markers use actual shifted editor lines")

	result = LineDiff.diff("x\nx\nx\n", "x\ny\nx\n")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "repeated lines do not produce phantom hunks")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "modified", 1, PackedStringArray(["x\n"]), 1,
			PackedStringArray(["y\n"]), "middle repeated line changed"
		)
	_expect_equal(result["line_markers"], {1: {"kind": "modified", "hunk": 0}}, "repeated-line marker")

	result = LineDiff.diff("a\nb", "c\nd")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "whole-file replacement is one modified hunk")
	if hunks.size() == 1:
		_expect_hunk(
			hunks[0], "modified", 0, PackedStringArray(["a\n", "b"]), 0,
			PackedStringArray(["c\n", "d"]), "adjacent replacements merge"
		)

	result = LineDiff.diff("a\nkeep\nb\nz", "x\nkeep\nz")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 2, "modified and deleted hunks separated by unchanged line")
	if hunks.size() == 2:
		_expect_hunk(
			hunks[0], "modified", 0, PackedStringArray(["a\n"]), 0,
			PackedStringArray(["x\n"]), "first separated change"
		)
		_expect_hunk(
			hunks[1], "deleted", 2, PackedStringArray(["b\n"]), 2,
			PackedStringArray(), "second separated change"
		)
	_expect_equal(result["deleted_markers"], {2: 1}, "deleted hunk points to correct second hunk")
	_expect_line_marker(result, 0, "modified", 0, "first separated marker")


func _test_rollback_kinds_and_multiple_hunks() -> void:
	var originals: PackedStringArray = PackedStringArray(["a\nb", "a\nb\nc\n", "a\nb\nc", "", "a\n", "a"])
	var currents: PackedStringArray = PackedStringArray(["a\nX\nb", "a\nB\nc\n", "a\nc", "a\n", "", "a\n"])
	var kinds: PackedStringArray = PackedStringArray(["added", "modified", "deleted", "added", "deleted", "modified"])
	for i in range(originals.size()):
		var result: Dictionary = LineDiff.diff(originals[i], currents[i])
		var hunks: Array[Dictionary] = result["hunks"]
		_expect_equal(hunks.size(), 1, "rollback kind case %d: one hunk" % i)
		if hunks.size() != 1:
			continue
		_expect_equal(hunks[0]["kind"], kinds[i], "rollback kind case %d: kind" % i)
		_expect_rollback(originals[i], currents[i], hunks[0], originals[i], "rollback kind case %d" % i)

	var original: String = "a\nkeep-1\nb\nkeep-2\nc\nkeep-3\nd\n"
	var current: String = "A\nkeep-1\ninserted\nb\nkeep-2\nkeep-3\nD\n"
	var result: Dictionary = LineDiff.diff(original, current)
	var hunks: Array[Dictionary] = result["hunks"]
	_expect_equal(hunks.size(), 4, "four independently rollbackable hunks")
	var expected_kinds: PackedStringArray = PackedStringArray(["modified", "added", "deleted", "modified"])
	var expected_results: PackedStringArray = PackedStringArray([
		"a\nkeep-1\ninserted\nb\nkeep-2\nkeep-3\nD\n",
		"A\nkeep-1\nb\nkeep-2\nkeep-3\nD\n",
		"A\nkeep-1\ninserted\nb\nkeep-2\nc\nkeep-3\nD\n",
		"A\nkeep-1\ninserted\nb\nkeep-2\nkeep-3\nd\n",
	])
	if hunks.size() == 4:
		for i in range(hunks.size()):
			_expect_equal(hunks[i]["kind"], expected_kinds[i], "multiple hunks: kind %d" % i)
			_expect_rollback(original, current, hunks[i], expected_results[i], "restore only hunk %d" % i)

	# Recomputing after each operation is required when earlier rollbacks shift
	# later new_start positions. Both directions must eventually recover original.
	var working: String = current
	for step in range(4):
		var fresh: Dictionary = LineDiff.diff(original, working)
		var fresh_hunks: Array[Dictionary] = fresh["hunks"]
		if not _expect(not fresh_hunks.is_empty(), "forward recompute step %d has a hunk" % step):
			break
		var restored: Dictionary = LineDiff.rollback(original, working, fresh_hunks[0])
		if not _expect(restored["ok"], "forward recompute step %d succeeds" % step):
			break
		working = restored["text"]
	_expect_equal(working, original, "recomputed forward rollbacks recover original")

	working = current
	for step in range(4):
		var fresh: Dictionary = LineDiff.diff(original, working)
		var fresh_hunks: Array[Dictionary] = fresh["hunks"]
		if not _expect(not fresh_hunks.is_empty(), "reverse recompute step %d has a hunk" % step):
			break
		var restored: Dictionary = LineDiff.rollback(original, working, fresh_hunks[fresh_hunks.size() - 1])
		if not _expect(restored["ok"], "reverse recompute step %d succeeds" % step):
			break
		working = restored["text"]
	_expect_equal(working, original, "recomputed reverse rollbacks recover original")


func _test_unrelated_edits_and_staleness() -> void:
	var original: String = "start\nold\nmiddle\nend\n"
	var current: String = "start\nnew\nmiddle\nuser-added\nend\n"
	var result: Dictionary = LineDiff.diff(original, current)
	var hunks: Array[Dictionary] = result["hunks"]
	_expect_equal(hunks.size(), 2, "unrelated edit has its own added hunk")
	if hunks.size() == 2:
		_expect_rollback(
			original, current, hunks[0], "start\nold\nmiddle\nuser-added\nend\n",
			"rollback preserves unrelated added hunk"
		)
		_expect_rollback(
			original, current, hunks[1], "start\nnew\nmiddle\nend\n",
			"rollback added hunk preserves unrelated modification"
		)

	original = "a\nkeep\nb\nc\n"
	current = "a\nkeep\nB\nC\n"
	result = LineDiff.diff(original, current)
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "base modified hunk for later unrelated edit")
	if hunks.size() == 1:
		var later_current: String = current + "user\ntail\n"
		_expect_rollback(
			original, later_current, hunks[0], "a\nkeep\nb\nc\nuser\ntail\n",
			"matching changed range rolls back while later user lines are untouched"
		)

	original = "a\nb\nc\n"
	current = "a\nB\nc\n"
	result = LineDiff.diff(original, current)
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "base hunk for stale checks")
	if hunks.size() != 1:
		return
	var hunk: Dictionary = hunks[0]
	var snapshot: Dictionary = hunk.duplicate(true)
	_expect_rollback(original, current, hunk, original, "base rollback and input normalization")
	_expect_equal(hunk, snapshot, "rollback does not mutate supplied hunk")

	_expect_rejected(original, "a\nCHANGED\nc\n", hunk, "changed new_lines is stale")
	_expect_rejected(original, "prefix\n" + current, hunk, "shifted new_start is stale")
	_expect_rejected(original, original, hunk, "already-restored target is stale")
	_expect_rejected("a\nX\nc\n", current, hunk, "changed original old_lines is stale")

	var stale_eol_result: Dictionary = LineDiff.diff("a\nb", "a\nB")
	var stale_eol_hunks: Array[Dictionary] = stale_eol_result["hunks"]
	_expect_rejected("a\nb", "a\nB\n", stale_eol_hunks[0], "terminal LF change makes target stale")

	# A change outside the checked token range is not stale, and must survive.
	_expect_rollback(original, "a\nB\nc", hunk, "a\nb\nc", "unrelated final LF removal preserved")

	var minimal_hunk: Dictionary = hunk.duplicate(true)
	minimal_hunk.erase("truncated")
	minimal_hunk.erase("old_lines_end_with_newline")
	minimal_hunk.erase("new_lines_end_with_newline")
	minimal_hunk.erase("has_boundary_before")
	minimal_hunk.erase("old_boundary_line")
	minimal_hunk.erase("new_boundary_line")
	_expect_rollback(original, current, minimal_hunk, original, "optional metadata is not required")

	# On rejection, even BOM and mixed EOL in current must remain byte-for-byte
	# represented by the same Godot String, rather than being normalized on error.
	var raw_current: String = "\ufeffprefix\r\na\r\nB\r\nc\r\n"
	_expect_rejected(original, raw_current, hunk, "stale rejection preserves raw BOM and EOL input")


func _test_malformed_hunks() -> void:
	var original: String = "a\nb\nc\n"
	var current: String = "a\nB\nc\n"
	var result: Dictionary = LineDiff.diff(original, current)
	var hunks: Array[Dictionary] = result["hunks"]
	if not _expect(hunks.size() == 1, "malformed checks need one base hunk"):
		return
	var base: Dictionary = hunks[0]
	var bad_hunks: Array[Dictionary] = []

	var bad: Dictionary = base.duplicate(true)
	bad["kind"] = "unknown"
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["kind"] = "added"
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["kind"] = "deleted"
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["new_start"] = -1
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["old_start"] = -1
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["new_count"] = -1
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["new_start"] = 2147483647
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["old_start"] = 2147483647
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["new_start"] = 1.0
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["old_count"] = "one"
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["old_lines"] = ["b\n"]
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["new_lines"] = PackedStringArray([""])
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["new_lines"] = PackedStringArray(["B\nextra\n"])
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["old_lines"] = PackedStringArray(["b\r\n"])
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["old_lines"] = PackedStringArray(["other\n"])
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad.erase("new_lines")
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["truncated"] = "yes"
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["old_count"] = 2
	bad_hunks.append(bad)
	bad = base.duplicate(true)
	bad["new_count"] = 2147483647
	bad_hunks.append(bad)

	for i in range(bad_hunks.size()):
		_expect_rejected(original, current, bad_hunks[i], "malformed hunk case %d" % i)


func _test_normalized_rollback() -> void:
	var original: String = "a\r\nb\rc\r"
	var current: String = "a\nB\nc\r\n"
	var result: Dictionary = LineDiff.diff(original, current)
	var hunks: Array[Dictionary] = result["hunks"]
	_expect_equal(hunks.size(), 1, "mixed EOL rollback base")
	if hunks.size() == 1:
		_expect_rollback(original, current, hunks[0], "a\nb\nc\n", "success normalizes original and current EOL")

	original = "a\r\nb"
	current = "a\r\nb\r\n"
	result = LineDiff.diff(original, current)
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "mixed EOL final newline rollback base")
	if hunks.size() == 1:
		_expect_rollback(original, current, hunks[0], "a\nb", "rollback preserves no final LF without adding one")

	_expect_no_diff(LineDiff.diff("a\r\nb\rc\r", "a\nb\nc\n"), "normalized files can have no hunks")


func _test_boundary_staleness() -> void:
	var original: String = "a\nb"
	var current: String = "a\nb\nc"
	var result: Dictionary = LineDiff.diff(original, current)
	var hunks: Array[Dictionary] = result["hunks"]
	if not _expect(hunks.size() == 1, "boundary stale checks need one added hunk"):
		return
	var hunk: Dictionary = hunks[0]
	_expect_rejected(original, "a\nB\nc", hunk, "changed current boundary content is stale")
	_expect_rejected("a\nB", current, hunk, "changed original boundary content is stale")

	var malformed: Dictionary = hunk.duplicate(true)
	malformed["old_boundary_line"] = "different"
	_expect_rejected(original, current, malformed, "malformed boundary contents rejected")
	malformed = hunk.duplicate(true)
	malformed["has_boundary_before"] = false
	_expect_rejected(original, current, malformed, "boundary metadata contradiction rejected")
	malformed = hunk.duplicate(true)
	malformed["new_lines_end_with_newline"] = true
	_expect_rejected(original, current, malformed, "inconsistent newline metadata rejected")

	original = "a\r\nb"
	current = "a\nb\nc"
	result = LineDiff.diff(original, current)
	hunks = result["hunks"]
	if hunks.size() == 1:
		_expect_rollback(original, current, hunks[0], "a\nb", "boundary rollback normalizes CRLF input")


func _next_random() -> int:
	# A local deterministic generator avoids global RNG state and seed-order effects.
	_rng_state = (_rng_state * 1664525 + 1013904223) & 0x7fffffff
	return _rng_state


func _random_text(line_count: int) -> String:
	var pool: PackedStringArray = PackedStringArray(["alpha", "beta", "", "x", "x", "é", "😀", "\ufeffbom"])
	var parts: PackedStringArray = PackedStringArray()
	for i in range(line_count):
		var text: String = pool[_next_random() % pool.size()]
		if i < line_count - 1 or text.is_empty() or _next_random() % 2 == 0:
			match _next_random() % 3:
				0:
					parts.append(text + "\n")
				1:
					parts.append(text + "\r\n")
				2:
					parts.append(text + "\r")
		else:
			parts.append(text)
	return "".join(parts)


func _small_sequence_texts() -> PackedStringArray:
	var texts: PackedStringArray = PackedStringArray([""])
	var bases: PackedStringArray = PackedStringArray(["", "a", "b"])
	for line_count in range(1, 3):
		var combination_count: int = 1
		for i in range(line_count):
			combination_count *= 3
		for code in range(combination_count):
			var chosen: PackedStringArray = PackedStringArray()
			var value: int = code
			for i in range(line_count):
				chosen.append(bases[value % 3])
				value = int(value / 3)
			for terminal_lf in range(2):
				var parts: PackedStringArray = PackedStringArray()
				for i in range(line_count):
					if i < line_count - 1 or terminal_lf == 1:
						parts.append(chosen[i] + "\n")
					else:
						parts.append(chosen[i])
				texts.append("".join(parts))
	return texts


func _test_small_sequence_matrix() -> void:
	# Every pair of up-to-two-line strings over blank/a/b, with both possible
	# final-LF states. This exhaustively stresses repeated and empty lines too.
	var texts: PackedStringArray = _small_sequence_texts()
	for old_index in range(texts.size()):
		for new_index in range(texts.size()):
			_verify_diff(texts[old_index], texts[new_index], "matrix %d -> %d" % [old_index, new_index])


func _test_randomized_sequences() -> void:
	for case_index in range(180):
		# The first 120 cases stay tiny; the remaining cases exercise longer
		# snakes and traces while keeping the independent LCS oracle inexpensive.
		var line_limit: int = 9 if case_index < 120 else 25
		var old_count: int = _next_random() % line_limit
		var new_count: int = _next_random() % line_limit
		var original: String = _random_text(old_count)
		var modified: String = _random_text(new_count)
		_verify_diff(original, modified, "random sequence %d" % case_index)


func _normalize_for_test(text: String) -> String:
	return text.replace("\r\n", "\n").replace("\r", "\n")


func _tokens_for_test(text: String) -> PackedStringArray:
	var normalized: String = _normalize_for_test(text)
	var tokens: PackedStringArray = PackedStringArray()
	if normalized.is_empty():
		return tokens
	var parts: PackedStringArray = normalized.split("\n", true)
	var terminated: bool = normalized.ends_with("\n")
	var count: int = parts.size() - (1 if terminated else 0)
	for i in range(count):
		tokens.append(parts[i] + ("\n" if i < count - 1 or terminated else ""))
	return tokens


func _join_for_test(tokens: PackedStringArray) -> String:
	if tokens.is_empty():
		return ""
	var joined_tokens: PackedStringArray = tokens.duplicate()
	for i in range(joined_tokens.size() - 1):
		if not joined_tokens[i].ends_with("\n"):
			joined_tokens[i] += "\n"
	return "".join(joined_tokens)


func _keys_for_test(tokens: PackedStringArray) -> PackedStringArray:
	var keys: PackedStringArray = PackedStringArray()
	keys.resize(tokens.size())
	for i in range(tokens.size()):
		var token: String = tokens[i]
		keys[i] = token.substr(0, token.length() - 1) if token.ends_with("\n") else token
	return keys


func _content_edit_distance(old_tokens: PackedStringArray, new_tokens: PackedStringArray) -> int:
	var old_keys: PackedStringArray = _keys_for_test(old_tokens)
	var new_keys: PackedStringArray = _keys_for_test(new_tokens)
	return old_tokens.size() + new_tokens.size() - 2 * _lcs_length(old_keys, new_keys)


func _same_for_test(left: PackedStringArray, right: PackedStringArray) -> bool:
	if left.size() != right.size():
		return false
	for i in range(left.size()):
		if left[i] != right[i]:
			return false
	return true


func _lcs_length(left: PackedStringArray, right: PackedStringArray) -> int:
	var stride: int = right.size() + 1
	var table: PackedInt32Array = PackedInt32Array()
	table.resize((left.size() + 1) * stride)
	for i in range(left.size() - 1, -1, -1):
		for j in range(right.size() - 1, -1, -1):
			var index: int = i * stride + j
			if left[i] == right[j]:
				table[index] = table[(i + 1) * stride + j + 1] + 1
			else:
				table[index] = maxi(table[(i + 1) * stride + j], table[i * stride + j + 1])
	return table[0]


func _editor_count_for_test(tokens: PackedStringArray) -> int:
	if tokens.is_empty():
		return 1
	if tokens[tokens.size() - 1].ends_with("\n"):
		return tokens.size() + 1
	return tokens.size()


func _verify_diff(original: String, modified: String, label: String) -> void:
	var old_tokens: PackedStringArray = _tokens_for_test(original)
	var new_tokens: PackedStringArray = _tokens_for_test(modified)
	var result: Dictionary = LineDiff.diff(original, modified)
	if not _expect_equal(result.get("truncated"), false, label + ": small diff is not truncated"):
		return
	var hunk_value: Variant = result.get("hunks")
	if not _expect(typeof(hunk_value) == TYPE_ARRAY, label + ": hunks is an array"):
		return
	var hunks: Array[Dictionary] = result["hunks"]
	if _same_for_test(old_tokens, new_tokens):
		_expect_no_diff(result, label)
		return
	if not _expect(not hunks.is_empty(), label + ": unequal text has hunks"):
		return

	# Reconstructing current from original with the returned ranges proves that
	# every token is accounted for, in order, exactly once.
	var rebuilt: PackedStringArray = PackedStringArray()
	var old_cursor: int = 0
	var content_edits: int = 0
	var previous_old_end: int = -1
	var previous_new_end: int = -1
	var expected_line_markers: Dictionary = {}
	var expected_deleted_markers: Dictionary = {}

	for hunk_index in range(hunks.size()):
		var hunk: Dictionary = hunks[hunk_index]
		var kind_value: Variant = hunk.get("kind")
		var old_start_value: Variant = hunk.get("old_start")
		var old_count_value: Variant = hunk.get("old_count")
		var new_start_value: Variant = hunk.get("new_start")
		var new_count_value: Variant = hunk.get("new_count")
		var old_lines_value: Variant = hunk.get("old_lines")
		var new_lines_value: Variant = hunk.get("new_lines")
		if not _expect(typeof(kind_value) == TYPE_STRING \
				and typeof(old_start_value) == TYPE_INT \
				and typeof(old_count_value) == TYPE_INT \
				and typeof(new_start_value) == TYPE_INT \
				and typeof(new_count_value) == TYPE_INT \
				and typeof(old_lines_value) == TYPE_PACKED_STRING_ARRAY \
				and typeof(new_lines_value) == TYPE_PACKED_STRING_ARRAY,
				label + " hunk %d: field types" % hunk_index):
			return
		var kind: String = kind_value
		var old_start: int = old_start_value
		var old_count: int = old_count_value
		var new_start: int = new_start_value
		var new_count: int = new_count_value
		var old_lines: PackedStringArray = old_lines_value
		var new_lines: PackedStringArray = new_lines_value
		if not _expect(old_start >= 0 and new_start >= 0 \
				and old_count >= 0 and new_count >= 0 \
				and old_count == old_lines.size() and new_count == new_lines.size() \
				and old_count <= old_tokens.size() and old_start <= old_tokens.size() - old_count \
				and new_count <= new_tokens.size() and new_start <= new_tokens.size() - new_count,
				label + " hunk %d: ranges and counts" % hunk_index):
			return
		if not _expect(old_start >= old_cursor, label + " hunk %d: ordered old ranges" % hunk_index):
			return
		rebuilt.append_array(old_tokens.slice(old_cursor, old_start))
		if not _expect(new_start == rebuilt.size(), label + " hunk %d: ordered new ranges" % hunk_index):
			return
		if hunk_index > 0:
			if not _expect(old_start > previous_old_end and new_start > previous_new_end,
					label + " hunk %d: separate by an unchanged line" % hunk_index):
				return

		var has_boundary: bool = hunk.get("has_boundary_before", false)
		var old_boundary_line: String = hunk.get("old_boundary_line", "")
		var new_boundary_line: String = hunk.get("new_boundary_line", "")
		if has_boundary:
			if not _expect(old_start > 0 and new_start > 0 \
					and not old_boundary_line.is_empty() and not new_boundary_line.is_empty(),
					label + " hunk %d: valid boundary metadata" % hunk_index):
				return
			_expect_equal(old_tokens[old_start - 1], old_boundary_line, label + " hunk %d: original boundary token" % hunk_index)
			rebuilt[new_start - 1] = new_boundary_line
		var old_range: PackedStringArray = old_tokens.slice(old_start, old_start + old_count)
		var new_range: PackedStringArray = new_tokens.slice(new_start, new_start + new_count)
		_expect_equal(old_lines, old_range, label + " hunk %d: old range content" % hunk_index)
		_expect_equal(new_lines, new_range, label + " hunk %d: new range content" % hunk_index)
		var expected_kind: String = "modified"
		if old_count == 0:
			expected_kind = "added"
		elif new_count == 0:
			expected_kind = "deleted"
		_expect_equal(kind, expected_kind, label + " hunk %d: kind matches pure or mixed edit" % hunk_index)
		_expect_equal(hunk.get("truncated"), false, label + " hunk %d: not truncated" % hunk_index)

		if old_count == 0:
			_expect(new_count > 0, label + " hunk %d: added hunk is nonempty" % hunk_index)
		elif new_count == 0:
			_expect(old_count > 0, label + " hunk %d: deleted hunk is nonempty" % hunk_index)

		rebuilt.append_array(new_lines)
		old_cursor = old_start + old_count
		previous_old_end = old_cursor
		previous_new_end = new_start + new_count
		content_edits += _content_edit_distance(old_lines, new_lines)

		for offset in range(new_count):
			expected_line_markers[new_start + offset] = {"kind": kind, "hunk": hunk_index}
		if new_count > 0:
			var last_token_index: int = new_start + new_count - 1
			if last_token_index == new_tokens.size() - 1 and new_tokens[last_token_index].ends_with("\n"):
				expected_line_markers[last_token_index + 1] = {"kind": kind, "hunk": hunk_index}
		if kind == "deleted":
			var boundary: int = mini(maxi(new_start, 0), _editor_count_for_test(new_tokens) - 1)
			expected_deleted_markers[boundary] = hunk_index

		# Independently expected current text is obtained by replacing just this
		# new range in the supplied current, preserving all other user lines.
		var expected_rollback_tokens: PackedStringArray = PackedStringArray()
		expected_rollback_tokens.append_array(new_tokens.slice(0, new_start))
		expected_rollback_tokens.append_array(old_lines)
		expected_rollback_tokens.append_array(new_tokens.slice(new_start + new_count, new_tokens.size()))
		if has_boundary:
			_expect_equal(new_tokens[new_start - 1], new_boundary_line, label + " hunk %d: current boundary token" % hunk_index)
			expected_rollback_tokens[new_start - 1] = old_boundary_line
		_expect_rollback(
			original, modified, hunk, _join_for_test(expected_rollback_tokens),
			label + " hunk %d: rollback round-trip" % hunk_index
		)

	rebuilt.append_array(old_tokens.slice(old_cursor, old_tokens.size()))
	_expect_equal(_join_for_test(rebuilt), _normalize_for_test(modified), label + ": reconstruction")
	_expect_equal(result["line_markers"], expected_line_markers, label + ": exact line marker mapping")
	_expect_equal(result["deleted_markers"], expected_deleted_markers, label + ": exact deletion boundaries")

	# An independent, small dynamic-programming LCS supplies a minimal line-
	# content edit-distance oracle. Terminal-LF-only changes are not content edits.
	var minimum_content_distance: int = _content_edit_distance(old_tokens, new_tokens)
	_expect_equal(content_edits, minimum_content_distance, label + ": minimal content edit distance")


func _numbered_lines(count: int, prefix: String) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for i in range(count):
		parts.append(prefix + str(i) + "\n")
	return "".join(parts)


func _test_limits() -> void:
	var changed_count: int = int(LineDiff.MAX_EDIT_DISTANCE / 2)
	var original: String = _numbered_lines(changed_count, "old-")
	var modified: String = _numbered_lines(changed_count, "new-")
	var result: Dictionary = LineDiff.diff(original, modified)
	_expect_equal(result["truncated"], false, "exactly maximum edit distance is accepted")
	var hunks: Array[Dictionary] = result["hunks"]
	_expect_equal(hunks.size(), 1, "maximum-distance replacement is one hunk")
	if hunks.size() == 1:
		_expect_equal(hunks[0]["kind"], "modified", "maximum-distance replacement kind")
		_expect_equal(hunks[0]["old_count"], changed_count, "maximum-distance old count")
		_expect_equal(hunks[0]["new_count"], changed_count, "maximum-distance new count")
		_expect_rollback(original, modified, hunks[0], original, "maximum-distance rollback")

	modified = _numbered_lines(changed_count + 1, "new-")
	result = LineDiff.diff(original, modified)
	_expect_equal(result["truncated"], true, "one over maximum edit distance is truncated")

	changed_count = int(LineDiff.MAX_EDIT_DISTANCE / 2) + 2
	original = _numbered_lines(changed_count, "old-")
	modified = _numbered_lines(changed_count, "new-")
	result = LineDiff.diff(original, modified)
	_expect_equal(result["truncated"], true, "edit-distance bound sets truncated")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "edit-distance bound has one safe hunk")
	if hunks.size() == 1:
		_expect_equal(hunks[0]["kind"], "modified", "bounded nonempty diff uses modified full-file hunk")
		_expect_equal(hunks[0]["truncated"], true, "bounded hunk is marked truncated")
		_expect_equal(hunks[0]["old_start"], 0, "bounded hunk starts at old line zero")
		_expect_equal(hunks[0]["new_start"], 0, "bounded hunk starts at new line zero")
		_expect_equal(hunks[0]["old_count"], changed_count, "bounded hunk contains every old line")
		_expect_equal(hunks[0]["new_count"], changed_count, "bounded hunk contains every new line")
		_expect_rollback(original, modified, hunks[0], original, "bounded full-file rollback is safe")
	var markers: Dictionary = result["line_markers"]
	_expect_equal(markers.size(), changed_count + 1, "bounded markers include content and blank EOF lines")

	changed_count = int(LineDiff.MAX_TOTAL_LINES / 2) + 1
	original = _numbered_lines(changed_count, "line-")
	var tokens: PackedStringArray = _tokens_for_test(original)
	tokens[0] = "changed-first-line\n"
	modified = _join_for_test(tokens)
	result = LineDiff.diff(original, modified)
	_expect_equal(result["truncated"], true, "combined total-line bound sets truncated")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "total-line bound has one safe hunk")
	if hunks.size() == 1:
		_expect_equal(hunks[0]["kind"], "modified", "total-line bound uses full-file modification")
		_expect_equal(hunks[0]["old_count"], changed_count, "total bound retains full old file")
		_expect_equal(hunks[0]["new_count"], changed_count, "total bound retains full new file")
		_expect_rollback(original, modified, hunks[0], original, "total-line bounded rollback is safe")
	_expect_line_marker(result, changed_count, "modified", 0, "bounded blank EOF marker at actual last editor line")
	_expect_no_diff(LineDiff.diff(original, original), "equal inputs accepted even beyond total-line limit")

	changed_count = int(LineDiff.MAX_TOTAL_LINES / 2)
	original = _numbered_lines(changed_count, "exact-")
	modified = original.substr(0, original.length() - 1)
	result = LineDiff.diff(original, modified)
	_expect_equal(result["truncated"], false, "exactly maximum total lines is accepted")
	hunks = result["hunks"]
	_expect_equal(hunks.size(), 1, "maximum total lines final-LF change is one hunk")
	if hunks.size() == 1:
		_expect_equal(hunks[0]["kind"], "modified", "maximum total lines preserves EOL modification kind")
		_expect_equal(hunks[0]["old_start"], changed_count - 1, "maximum total lines hunk starts at last line")
		_expect_rollback(original, modified, hunks[0], original, "maximum total lines rollback")
