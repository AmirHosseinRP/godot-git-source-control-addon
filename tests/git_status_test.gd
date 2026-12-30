extends SceneTree

const GitStatus = preload("res://addons/git_source_control/core/git_status.gd")

var _assertions: int = 0
var _failures: int = 0
var _nul: String = ""


func _initialize() -> void:
	# String.chr(0) is valid in Godot Strings, but Godot 4.8 may emit a
	# spurious Unicode diagnostic while constructing it. Suppress that noise
	# only during this one-time initialization of the parser's cached NUL.
	var error_messages_enabled: bool = Engine.print_error_messages
	Engine.print_error_messages = false
	_nul = GitStatus._nul_character()
	Engine.print_error_messages = error_messages_enabled
	call_deferred("_run")


func _run() -> void:
	_test_empty_clean_and_api()
	_test_tracked_states()
	_test_untracked_ignored_and_exclusion()
	_test_all_conflict_codes()
	_test_renames_and_copies()
	_test_worktree_rename_copy_and_conflict_spelling()
	_test_unicode_nul_paths_and_normalization()
	_test_branch_headers()
	_test_malformed_inputs()
	_test_cached_deletion_duplicate()
	_test_aggregate_empty_ignored_and_invalid()
	_test_aggregate_priority_and_ancestors()
	_test_aggregate_rename_and_copy_sources()
	_test_aggregate_normalization_and_partial_values()
	_test_display_names_and_determinism()
	_finish()


func _finish() -> void:
	var exit_code: int = 0 if _failures == 0 else 1
	print("git_status_test: %d passed, %d failed, %d assertions" % [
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


func _expect_contains(actual: String, expected: String, label: String) -> bool:
	return _expect(actual.contains(expected), label + " (expected substring '%s' in '%s')" % [
		expected, actual
	])


func _expect_valid_result_api(result: Dictionary, label: String) -> void:
	var required: PackedStringArray = PackedStringArray([
		"files", "branch", "upstream", "ahead", "behind", "detached", "unborn", "error", "changed_count"
	])
	_expect_equal(result.size(), required.size(), label + ": exact result API keys")
	for key in required:
		_expect(result.has(key), label + ": result has " + key)
	_expect(typeof(result.get("files")) == TYPE_DICTIONARY, label + ": files is a Dictionary")
	_expect(typeof(result.get("branch")) == TYPE_STRING, label + ": branch is a String")
	_expect(typeof(result.get("upstream")) == TYPE_STRING, label + ": upstream is a String")
	_expect(typeof(result.get("ahead")) == TYPE_INT, label + ": ahead is an int")
	_expect(typeof(result.get("behind")) == TYPE_INT, label + ": behind is an int")
	_expect(typeof(result.get("detached")) == TYPE_BOOL, label + ": detached is a bool")
	_expect(typeof(result.get("unborn")) == TYPE_BOOL, label + ": unborn is a bool")
	_expect(typeof(result.get("error")) == TYPE_STRING, label + ": error is a String")
	_expect(typeof(result.get("changed_count")) == TYPE_INT, label + ": changed_count is an int")


func _expect_file_api(entry: Dictionary, label: String) -> void:
	var required: PackedStringArray = PackedStringArray([
		"path", "index_code", "worktree_code", "display_code", "description", "color_key",
		"untracked", "ignored", "conflict", "staged", "unstaged", "staged_only",
		"staged_and_modified", "orig_path"
	])
	_expect_equal(entry.size(), required.size(), label + ": exact file API keys")
	for key in required:
		_expect(entry.has(key), label + ": file has " + key)
	_expect(typeof(entry.get("path")) == TYPE_STRING, label + ": path is a String")
	_expect(typeof(entry.get("index_code")) == TYPE_STRING, label + ": index_code is a String")
	_expect(typeof(entry.get("worktree_code")) == TYPE_STRING, label + ": worktree_code is a String")
	_expect(typeof(entry.get("display_code")) == TYPE_STRING, label + ": display_code is a String")
	_expect(typeof(entry.get("description")) == TYPE_STRING, label + ": description is a String")
	_expect(typeof(entry.get("color_key")) == TYPE_STRING, label + ": color_key is a String")
	for key in PackedStringArray(["untracked", "ignored", "conflict", "staged", "unstaged", "staged_only", "staged_and_modified"]):
		_expect(typeof(entry.get(key)) == TYPE_BOOL, label + ": " + key + " is a bool")
	_expect(typeof(entry.get("orig_path")) == TYPE_STRING, label + ": orig_path is a String")


func _expect_flags(
	entry: Dictionary,
	staged: bool,
	unstaged: bool,
	staged_only: bool,
	staged_and_modified: bool,
	label: String
) -> void:
	_expect_equal(entry.get("staged"), staged, label + ": staged")
	_expect_equal(entry.get("unstaged"), unstaged, label + ": unstaged")
	_expect_equal(entry.get("staged_only"), staged_only, label + ": staged_only")
	_expect_equal(entry.get("staged_and_modified"), staged_and_modified, label + ": staged_and_modified")


func _expect_dir_api(entry: Dictionary, label: String) -> void:
	for key in PackedStringArray(["count", "kind", "code", "color_key", "description", "statuses", "has_conflicts"]):
		_expect(entry.has(key), label + ": directory has " + key)
	_expect(typeof(entry.get("count")) == TYPE_INT, label + ": count is an int")
	_expect(typeof(entry.get("kind")) == TYPE_STRING, label + ": kind is a String")
	_expect(typeof(entry.get("code")) == TYPE_STRING, label + ": code is a String")
	_expect(typeof(entry.get("color_key")) == TYPE_STRING, label + ": color_key is a String")
	_expect(typeof(entry.get("description")) == TYPE_STRING, label + ": description is a String")
	_expect(typeof(entry.get("statuses")) == TYPE_PACKED_STRING_ARRAY, label + ": statuses is a PackedStringArray")
	_expect(typeof(entry.get("has_conflicts")) == TYPE_BOOL, label + ": has_conflicts is a bool")
	_expect(typeof(entry.get("file_statuses")) == TYPE_DICTIONARY, label + ": per-file tooltip statuses exist")


func _entry(record: String) -> Dictionary:
	var result: Dictionary = GitStatus.parse_porcelain(record + _nul)
	_expect_equal(result.get("error"), "", "test entry parses: " + record)
	var files: Dictionary = result.get("files", {})
	if not _expect_equal(files.size(), 1, "test entry creates one file: " + record):
		return {}
	return files.values()[0]


func _test_empty_clean_and_api() -> void:
	var empty_inputs: PackedStringArray = PackedStringArray(["", _nul, _nul + _nul])
	for input in empty_inputs:
		var result: Dictionary = GitStatus.parse_porcelain(input)
		_expect_valid_result_api(result, "empty input " + input.c_escape())
		_expect_equal(result.get("files"), {}, "empty input has no files")
		_expect_equal(result.get("branch"), "", "empty input has no branch")
		_expect_equal(result.get("upstream"), "", "empty input has no upstream")
		_expect_equal(result.get("ahead"), 0, "empty input ahead zero")
		_expect_equal(result.get("behind"), 0, "empty input behind zero")
		_expect_equal(result.get("detached"), false, "empty input not detached")
		_expect_equal(result.get("unborn"), false, "empty input not unborn")
		_expect_equal(result.get("error"), "", "empty input is clean")
		_expect_equal(result.get("changed_count"), 0, "empty input changed count zero")

	for input in PackedStringArray(["## main", "## main" + _nul, "## main" + _nul + _nul]):
		var result: Dictionary = GitStatus.parse_porcelain(input)
		_expect_equal(result.get("branch"), "main", "clean branch header " + input.c_escape())
		_expect_equal(result.get("files"), {}, "clean branch has no files")
		_expect_equal(result.get("error"), "", "clean branch has no error")
		_expect_equal(result.get("changed_count"), 0, "clean branch changed count zero")

	var result: Dictionary = GitStatus.parse_porcelain(" M file.txt" + _nul)
	_expect_equal(result.get("branch"), "", "branch header may be absent with statuses")
	_expect_equal(result.get("error"), "", "status without branch header is valid")
	_expect_equal(result.get("changed_count"), 1, "status without branch header counts change")
	var files: Dictionary = result["files"]
	if files.has("file.txt"):
		_expect_file_api(files["file.txt"], "ordinary file")

	result = GitStatus.parse_porcelain("## main" + _nul + "!! cache/" + _nul)
	_expect_equal(result.get("files").size(), 1, "ignored-only status retains ignored file")
	_expect_equal(result.get("changed_count"), 0, "ignored-only status has zero changed files")


func _test_tracked_states() -> void:
	var result: Dictionary = GitStatus.parse_porcelain(
		"## main" + _nul + "M  staged.txt" + _nul + " M unstaged.txt" + _nul + "MM mixed.txt" + _nul + "A  added.txt" + _nul
		+ "AM added_modified.txt" + _nul + "MD modified_deleted.txt" + _nul + " D worktree_deleted.txt" + _nul
		+ "T  type_staged.txt" + _nul + " T type_unstaged.txt" + _nul
	)
	_expect_valid_result_api(result, "tracked states")
	_expect_equal(result.get("error"), "", "tracked states parse")
	_expect_equal(result.get("changed_count"), 9, "all tracked states count")
	var files: Dictionary = result["files"]
	_expect_equal(files.size(), 9, "all tracked paths retained")

	var staged: Dictionary = files["staged.txt"]
	_expect_equal(staged.get("index_code"), "M", "staged M preserves X")
	_expect_equal(staged.get("worktree_code"), " ", "staged M preserves Y space")
	_expect_equal(staged.get("display_code"), "M", "staged M display")
	_expect_equal(staged.get("color_key"), "staged", "staged M color")
	_expect_equal(staged.get("description"), "Modified (staged)", "staged M description")
	_expect_flags(staged, true, false, true, false, "staged M")

	var unstaged: Dictionary = files["unstaged.txt"]
	_expect_equal(unstaged.get("index_code"), " ", "unstaged M preserves X space")
	_expect_equal(unstaged.get("worktree_code"), "M", "unstaged M preserves Y")
	_expect_equal(unstaged.get("display_code"), "M", "unstaged M display")
	_expect_equal(unstaged.get("color_key"), "modified", "unstaged M color")
	_expect_equal(unstaged.get("description"), "Modified (unstaged)", "unstaged M description")
	_expect_flags(unstaged, false, true, false, false, "unstaged M")

	var mixed: Dictionary = files["mixed.txt"]
	_expect_equal(mixed.get("index_code"), "M", "mixed M preserves X")
	_expect_equal(mixed.get("worktree_code"), "M", "mixed M preserves Y")
	_expect_equal(mixed.get("display_code"), "M", "mixed M display")
	_expect_equal(mixed.get("color_key"), "modified", "mixed M working color")
	_expect_equal(mixed.get("description"), "Modified (staged); modified (unstaged)", "mixed M description")
	_expect_flags(mixed, true, true, false, true, "mixed M")

	var added: Dictionary = files["added.txt"]
	_expect_equal(added.get("display_code"), "A", "added display")
	_expect_equal(added.get("color_key"), "added", "added color")
	_expect_equal(added.get("description"), "Added (staged)", "added description")
	_expect_flags(added, true, false, true, false, "added")

	var added_modified: Dictionary = files["added_modified.txt"]
	_expect_equal(added_modified.get("display_code"), "M", "working change has display precedence")
	_expect_equal(added_modified.get("color_key"), "modified", "working modification has color precedence")
	_expect_equal(added_modified.get("description"), "Added (staged); modified (unstaged)", "added and modified description")
	_expect_flags(added_modified, true, true, false, true, "added and modified")

	var modified_deleted: Dictionary = files["modified_deleted.txt"]
	_expect_equal(modified_deleted.get("display_code"), "D", "working deletion display precedence")
	_expect_equal(modified_deleted.get("color_key"), "deleted", "working deletion color precedence")
	_expect_equal(modified_deleted.get("description"), "Modified (staged); deleted (unstaged)", "modified and deleted description")
	_expect_flags(modified_deleted, true, true, false, true, "modified and deleted")

	var deleted: Dictionary = files["worktree_deleted.txt"]
	_expect_equal(deleted.get("display_code"), "D", "worktree deletion display")
	_expect_equal(deleted.get("color_key"), "deleted", "worktree deletion color")
	_expect_equal(deleted.get("description"), "Deleted (unstaged)", "worktree deletion description")
	_expect_flags(deleted, false, true, false, false, "worktree deletion")

	var type_staged: Dictionary = files["type_staged.txt"]
	_expect_equal(type_staged.get("display_code"), "T", "staged type display")
	_expect_equal(type_staged.get("color_key"), "staged", "staged type color")
	_expect_equal(type_staged.get("description"), "Type changed (staged)", "staged type description")
	_expect_flags(type_staged, true, false, true, false, "staged type")

	var type_unstaged: Dictionary = files["type_unstaged.txt"]
	_expect_equal(type_unstaged.get("display_code"), "T", "unstaged type display")
	_expect_equal(type_unstaged.get("color_key"), "modified", "unstaged type color")
	_expect_equal(type_unstaged.get("description"), "Type changed (unstaged)", "unstaged type description")
	_expect_flags(type_unstaged, false, true, false, false, "unstaged type")


func _test_untracked_ignored_and_exclusion() -> void:
	var result: Dictionary = GitStatus.parse_porcelain(
		"## main" + _nul + "?? new file.txt" + _nul + "!! ./build//" + _nul + "!! ignored file.log" + _nul + " M modified.txt" + _nul
	)
	_expect_equal(result.get("error"), "", "untracked and ignored parse")
	_expect_equal(result.get("changed_count"), 2, "ignored entries excluded from changed_count")
	var files: Dictionary = result["files"]
	_expect_equal(files.size(), 4, "ignored entries retained in files")
	_expect(files.has("new file.txt"), "untracked spaces preserved")
	_expect(files.has("build/"), "ignored directory slash retained after normalization")
	_expect(files.has("ignored file.log"), "ignored file spaces preserved")
	_expect(files.has("modified.txt"), "modified file retained")

	var untracked: Dictionary = files["new file.txt"]
	_expect_equal(untracked.get("display_code"), "U", "untracked display code")
	_expect_equal(untracked.get("color_key"), "untracked", "untracked color")
	_expect_equal(untracked.get("description"), "Untracked (unstaged)", "untracked description")
	_expect_equal(untracked.get("untracked"), true, "untracked flag")
	_expect_equal(untracked.get("ignored"), false, "untracked not ignored")
	_expect_flags(untracked, false, true, false, false, "untracked")

	for path in PackedStringArray(["build/", "ignored file.log"]):
		var ignored: Dictionary = files[path]
		_expect_equal(ignored.get("display_code"), "I", path + ": ignored display")
		_expect_equal(ignored.get("color_key"), "ignored", path + ": ignored color")
		_expect_equal(ignored.get("description"), "Ignored", path + ": ignored description")
		_expect_equal(ignored.get("ignored"), true, path + ": ignored flag")
		_expect_equal(ignored.get("untracked"), false, path + ": ignored not untracked")
		_expect_flags(ignored, false, false, false, false, path)

	var directories: Dictionary = GitStatus.aggregate_directories(files, true)
	_expect_equal(directories[""].get("count"), 4, "default aggregation counts ignored files")
	_expect_equal(directories["build"].get("statuses"), PackedStringArray(["ignored"]), "ignored directory itself aggregated")
	_expect(not directories.has("build/"), "ignored directory key has no trailing slash")
	directories = GitStatus.aggregate_directories(files, false)
	_expect_equal(directories[""].get("count"), 2, "exclude ignored removes two ignored statuses")
	_expect_equal(directories[""].get("statuses"), PackedStringArray(["modified", "untracked"]), "exclude ignored removes ignored kind")
	_expect_equal(directories[""].get("description"), "2 changed files: modified, untracked", "excluded ignored description")
	_expect(not directories.has("build"), "excluded ignored directory is absent")


func _test_all_conflict_codes() -> void:
	var codes: PackedStringArray = PackedStringArray(["DD", "AU", "UD", "UA", "DU", "AA", "UU", "MU", "UM", "U ", " U"])
	var data: String = "## main" + _nul
	for i in range(codes.size()):
		data += codes[i] + (" conflict_%d.txt" % i) + _nul
	var result: Dictionary = GitStatus.parse_porcelain(data)
	_expect_equal(result.get("error"), "", "all conflict codes parse")
	_expect_equal(result.get("changed_count"), codes.size(), "all conflicts count as changed")
	var files: Dictionary = result["files"]
	_expect_equal(files.size(), codes.size(), "all conflict paths retained")
	var descriptions: Dictionary = {
		"DD": "Conflict: both deleted",
		"AU": "Conflict: added by us",
		"UD": "Conflict: deleted by them",
		"UA": "Conflict: added by them",
		"DU": "Conflict: deleted by us",
		"AA": "Conflict: both added",
		"UU": "Conflict: both modified",
		"MU": "Conflict (MU)",
		"UM": "Conflict (UM)",
		"U ": "Conflict (U )",
		" U": "Conflict ( U)",
	}
	for i in range(codes.size()):
		var code: String = codes[i]
		var entry: Dictionary = files["conflict_%d.txt" % i]
		var label: String = "conflict " + code.c_escape()
		_expect_file_api(entry, label)
		_expect_equal(entry.get("index_code"), code.substr(0, 1), label + ": X preserved")
		_expect_equal(entry.get("worktree_code"), code.substr(1, 1), label + ": Y preserved")
		_expect_equal(entry.get("display_code"), "C", label + ": display C")
		_expect_equal(entry.get("color_key"), "conflict", label + ": conflict color")
		_expect_equal(entry.get("conflict"), true, label + ": conflict flag")
		_expect_equal(entry.get("untracked"), false, label + ": not untracked")
		_expect_equal(entry.get("ignored"), false, label + ": not ignored")
		_expect_equal(entry.get("description"), descriptions[code], label + ": readable description")
		_expect_flags(entry, false, true, false, false, label)


func _test_renames_and_copies() -> void:
	var result: Dictionary = GitStatus.parse_porcelain(
		"## main" + _nul + "R  new/renamed.txt" + _nul + "old/source.txt" + _nul
		+ "RM new/renamed_modified.txt" + _nul + "old/modified_source.txt" + _nul
		+ "C  new/copied.txt" + _nul + "unchanged/source.txt" + _nul
		+ " C new/copied_unstaged.txt" + _nul + "unchanged/other.txt" + _nul
	)
	_expect_equal(result.get("error"), "", "renames and copies parse")
	_expect_equal(result.get("changed_count"), 4, "renames and copies count")
	var files: Dictionary = result["files"]
	_expect_equal(files.size(), 4, "NUL original paths are consumed, not file records")

	var renamed: Dictionary = files["new/renamed.txt"]
	_expect_equal(renamed.get("orig_path"), "old/source.txt", "rename origin preserved")
	_expect_equal(renamed.get("display_code"), "R", "rename display code")
	_expect_equal(renamed.get("color_key"), "added", "rename color")
	_expect_equal(renamed.get("description"), "Renamed (staged) from old/source.txt", "rename description and origin")
	_expect_flags(renamed, true, false, true, false, "staged rename")

	var renamed_modified: Dictionary = files["new/renamed_modified.txt"]
	_expect_equal(renamed_modified.get("orig_path"), "old/modified_source.txt", "mixed rename origin")
	_expect_equal(renamed_modified.get("display_code"), "M", "mixed rename working display")
	_expect_equal(renamed_modified.get("color_key"), "modified", "mixed rename working color")
	_expect_equal(
		renamed_modified.get("description"),
		"Renamed (staged) from old/modified_source.txt; modified (unstaged)",
		"mixed rename description and origin"
	)
	_expect_flags(renamed_modified, true, true, false, true, "rename plus modification")

	var copied: Dictionary = files["new/copied.txt"]
	_expect_equal(copied.get("orig_path"), "unchanged/source.txt", "copy origin preserved")
	_expect_equal(copied.get("index_code"), "C", "copy preserves C index code")
	_expect_equal(copied.get("worktree_code"), " ", "copy preserves blank Y")
	_expect_equal(copied.get("display_code"), "C", "copy display C as specified")
	_expect_equal(copied.get("conflict"), false, "copy C is not a conflict")
	_expect_equal(copied.get("color_key"), "added", "copy C uses added color")
	_expect_equal(copied.get("description"), "Copied (staged) from unchanged/source.txt", "copy description and origin")
	_expect_flags(copied, true, false, true, false, "staged copy")

	var copied_unstaged: Dictionary = files["new/copied_unstaged.txt"]
	_expect_equal(copied_unstaged.get("index_code"), " ", "unstaged copy preserves X space")
	_expect_equal(copied_unstaged.get("worktree_code"), "C", "unstaged copy preserves C Y")
	_expect_equal(copied_unstaged.get("conflict"), false, "unstaged copy C is not conflict")
	_expect_equal(copied_unstaged.get("color_key"), "added", "unstaged copy added color")
	_expect_equal(copied_unstaged.get("description"), "Copied (unstaged) from unchanged/other.txt", "unstaged copy description")
	_expect_flags(copied_unstaged, false, true, false, false, "unstaged copy")


func _test_worktree_rename_copy_and_conflict_spelling() -> void:
	var result: Dictionary = GitStatus.parse_porcelain(
		"## main" + _nul + " R worktree_renamed.txt" + _nul + "old_renamed.txt" + _nul
		+ " C worktree_copied.txt" + _nul + "old_copied.txt" + _nul
	)
	_expect_equal(result.get("error"), "", "worktree rename and copy codes parse")
	_expect_equal(result.get("changed_count"), 2, "worktree rename and copy count")
	var files: Dictionary = result["files"]
	var renamed: Dictionary = files["worktree_renamed.txt"]
	_expect_equal(renamed.get("orig_path"), "old_renamed.txt", "worktree rename origin preserved")
	_expect_equal(renamed.get("display_code"), "R", "worktree rename display")
	_expect_equal(renamed.get("color_key"), "added", "worktree rename added color")
	_expect_flags(renamed, false, true, false, false, "worktree rename")
	var copied: Dictionary = files["worktree_copied.txt"]
	_expect_equal(copied.get("orig_path"), "old_copied.txt", "worktree copy origin preserved")
	_expect_equal(copied.get("display_code"), "C", "worktree copy display")
	_expect_equal(copied.get("conflict"), false, "worktree copy C is not conflict")
	_expect_flags(copied, false, true, false, false, "worktree copy")

	var manual_files: Dictionary = {
		"bare conflict.txt": {"display_code": "C", "index_code": " ", "worktree_code": " "},
		"copy.txt": {"display_code": "C", "index_code": "C", "worktree_code": " ", "conflict": false},
	}
	var directories: Dictionary = GitStatus.aggregate_directories(manual_files)
	_expect_equal(directories[""]["file_statuses"]["bare conflict.txt"].get("kind"), "conflict", "C with blank XY retains conflict meaning")
	_expect_equal(directories[""]["file_statuses"]["copy.txt"].get("kind"), "added", "C with concrete blank Y code remains copy")


func _test_unicode_nul_paths_and_normalization() -> void:
	var data: String = "## feature/café" + _nul \
			+ "??  name with spaces  " + _nul \
			+ "?? \"literal quotes\"" + _nul \
			+ "!! ignored/café 😀.log" + _nul \
			+ "?? e\u0301.txt" + _nul \
			+ "?? \u00e9.txt" + _nul \
			+ "?? ./folder\\child.txt" + _nul \
			+ "R  ./new folder\\renamed file.txt" + _nul + "old folder\\source file.txt" + _nul \
			+ " M newline\nname.txt" + _nul \
			+ "?? res://virtual\\file.txt" + _nul
	var result: Dictionary = GitStatus.parse_porcelain(data)
	_expect_equal(result.get("error"), "", "Unicode and NUL special paths parse")
	_expect_equal(result.get("branch"), "feature/café", "Unicode branch preserved")
	_expect_equal(result.get("changed_count"), 8, "Unicode paths changed count excludes ignored")
	var files: Dictionary = result["files"]
	_expect_equal(files.size(), 9, "all special paths retained")
	_expect(files.has(" name with spaces  "), "leading and trailing path spaces preserved")
	_expect(files.has("\"literal quotes\""), "quotes are literal in NUL format")
	_expect(files.has("ignored/café 😀.log"), "Unicode ignored path preserved")
	_expect(files.has("e\u0301.txt"), "combining Unicode preserved")
	_expect(files.has("\u00e9.txt"), "precomposed Unicode preserved independently")
	_expect(files.has("folder/child.txt"), "dot prefix and backslash normalized")
	_expect(files.has("new folder/renamed file.txt"), "rename destination normalized")
	_expect(files.has("newline\nname.txt"), "newline is legal inside a NUL-format filename")
	_expect(files.has("virtual/file.txt"), "res:// prefix removed from repository-relative path")
	_expect(not files.has("res://virtual\\file.txt"), "res:// is never a files key")
	_expect_equal(
		files["new folder/renamed file.txt"].get("orig_path"),
		"old folder/source file.txt",
		"rename origin with spaces preserved"
	)


func _expect_branch(
	data: String,
	branch: String,
	upstream: String,
	ahead: int,
	behind: int,
	detached: bool,
	unborn: bool,
	label: String
) -> void:
	var result: Dictionary = GitStatus.parse_porcelain(data)
	_expect_equal(result.get("error"), "", label + ": no error")
	_expect_equal(result.get("branch"), branch, label + ": branch")
	_expect_equal(result.get("upstream"), upstream, label + ": upstream")
	_expect_equal(result.get("ahead"), ahead, label + ": ahead")
	_expect_equal(result.get("behind"), behind, label + ": behind")
	_expect_equal(result.get("detached"), detached, label + ": detached")
	_expect_equal(result.get("unborn"), unborn, label + ": unborn")


func _test_branch_headers() -> void:
	_expect_branch("## main" + _nul, "main", "", 0, 0, false, false, "plain main")
	_expect_branch("## feature/with spaces" + _nul, "feature/with spaces", "", 0, 0, false, false, "branch with spaces")
	_expect_branch(
		"## main...origin/main [ahead 2, behind 3]" + _nul,
		"main", "origin/main", 2, 3, false, false, "ahead and behind"
	)
	_expect_branch(
		"## main...origin/main [ahead 0, behind 4]" + _nul,
		"main", "origin/main", 0, 4, false, false, "explicit zero ahead"
	)
	_expect_branch("## main...origin/main [behind 1]" + _nul, "main", "origin/main", 0, 1, false, false, "behind only")
	_expect_branch("## main...origin/main [ahead 5]" + _nul, "main", "origin/main", 5, 0, false, false, "ahead only")
	_expect_branch("## main...origin/main [gone]" + _nul, "main", "origin/main", 0, 0, false, false, "gone upstream")
	_expect_branch("## main [gone]" + _nul, "main", "", 0, 0, false, false, "gone tracking without explicit upstream")
	_expect_branch("## HEAD (no branch)" + _nul, "HEAD", "", 0, 0, true, false, "detached HEAD")
	_expect_branch("## HEAD (detached)" + _nul, "HEAD", "", 0, 0, true, false, "detached alias")
	_expect_branch("## No commits yet on main" + _nul, "main", "", 0, 0, false, true, "unborn No commits yet")
	_expect_branch("## Initial commit on main" + _nul, "main", "", 0, 0, false, true, "unborn Initial commit")
	_expect_branch(
		"## No commits yet on café branch...origin/café branch [gone]" + _nul,
		"café branch", "origin/café branch", 0, 0, false, true, "Unicode unborn branch and upstream"
	)
	_expect_branch(
		"## Initial commit on main...origin/main [ahead 1]" + _nul,
		"main", "origin/main", 1, 0, false, true, "unborn with tracking information"
	)
	_expect_branch("## main\n", "main", "", 0, 0, false, false, "optional LF after direct header")
	_expect_branch("## main\r\n", "main", "", 0, 0, false, false, "optional CRLF after direct header")
	_expect_branch("## main...origin/main [ahead 001, behind 000]" + _nul, "main", "origin/main", 1, 0, false, false, "decimal tracking counts")


func _test_malformed_inputs() -> void:
	var bad_inputs: PackedStringArray = PackedStringArray([
		"garbage" + _nul,
		"??missing-space.txt" + _nul,
		"ZZ unknown.txt" + _nul,
		"  unchanged.txt" + _nul,
		"?? " + _nul,
		_nul + "?? file.txt" + _nul,
		"?? one.txt" + _nul + _nul + "?? two.txt" + _nul,
		"## main" + _nul + "?? /absolute.txt" + _nul,
		"## main" + _nul + "?? ../outside.txt" + _nul,
		"## main" + _nul + "?? safe/../../outside.txt" + _nul,
		"## main" + _nul + "R  new.txt" + _nul,
		"## main" + _nul + "R  new.txt" + _nul + "../outside.txt" + _nul,
		"## main" + _nul + " M file.txt" + _nul + "orphan.txt" + _nul,
		"?? ## later.txt" + _nul + "## main" + _nul,
		"##main" + _nul,
		"## " + _nul,
		"## main..." + _nul,
		"## ...origin/main" + _nul,
		"## main...origin/main [ahead -1]" + _nul,
		"## main...origin/main [behind x]" + _nul,
		"## main...origin/main [sideways 1]" + _nul,
		"## main...origin/main [ahead 1, ahead 2]" + _nul,
		"## main...origin/main [ahead 1, gone]" + _nul,
		"## main...origin/main []" + _nul,
		"## main...origin/main [" + _nul,
		"## main\nother" + _nul,
		"## HEAD (no branch)...origin/main" + _nul,
		"## No commits yet on HEAD (no branch)" + _nul,
		"## main...origin/main [ahead 99999999999999999999]" + _nul,
		"## main" + _nul + " A invalid-worktree-add.txt" + _nul,
		"ZU invalid.txt" + _nul,
		"U? invalid.txt" + _nul,
	])
	for i in range(bad_inputs.size()):
		var result: Dictionary = GitStatus.parse_porcelain(bad_inputs[i])
		var label: String = "malformed case %d %s" % [i, bad_inputs[i].c_escape()]
		_expect_valid_result_api(result, label)
		_expect(not String(result.get("error", "")).is_empty(), label + ": explicit error")
		_expect_equal(result.get("files"), {}, label + ": no partial trusted files")
		_expect_equal(result.get("changed_count"), 0, label + ": no partial changed count")

	var result: Dictionary = GitStatus.parse_porcelain("## main" + _nul + " M good.txt" + _nul + "ZZ bad.txt" + _nul + " M later.txt" + _nul)
	_expect(not String(result.get("error", "")).is_empty(), "bad middle record reports error")
	_expect_equal(result.get("branch"), "main", "valid branch information retained on status error")
	_expect_equal(result.get("files"), {}, "earlier good status not returned after malformed record")
	_expect_equal(result.get("changed_count"), 0, "malformed middle record clears count")


func _test_cached_deletion_duplicate() -> void:
	# This is genuine Git output after git rm --cached on a file left on disk.
	var result: Dictionary = GitStatus.parse_porcelain("## main" + _nul + "D  base.txt" + _nul + "?? base.txt" + _nul)
	_expect_equal(result.get("error"), "", "Git cached-deletion duplicate is valid")
	_expect_equal(result.get("files").size(), 1, "duplicate Git records share normalized path")
	_expect_equal(result.get("changed_count"), 1, "duplicate real path counted once")
	var entry: Dictionary = result["files"]["base.txt"]
	_expect_file_api(entry, "cached deletion plus untracked file")
	_expect_equal(entry.get("index_code"), "D", "merged cached deletion keeps staged D")
	_expect_equal(entry.get("worktree_code"), "?", "merged untracked working file has question Y")
	_expect_equal(entry.get("display_code"), "U", "merged untracked display precedence")
	_expect_equal(entry.get("color_key"), "untracked", "merged untracked color precedence")
	_expect_equal(entry.get("untracked"), true, "merged untracked flag")
	_expect_equal(entry.get("conflict"), false, "D? is not falsely a conflict")
	_expect_flags(entry, true, true, false, true, "cached deletion plus untracked working file")
	_expect_equal(entry.get("description"), "Deleted (staged); untracked (unstaged)", "both real duplicate states described")

	var directories: Dictionary = GitStatus.aggregate_directories(result["files"])
	_expect_equal(directories[""].get("kind"), "deleted", "deleted kind outranks untracked for merged record")
	_expect_equal(directories[""].get("code"), "D", "merged directory deletion code")
	_expect_equal(directories[""].get("statuses"), PackedStringArray(["deleted", "untracked"]), "both merged kinds listed")
	_expect_equal(directories[""].get("count"), 1, "merged directory path counted once")


func _test_aggregate_empty_ignored_and_invalid() -> void:
	_expect_equal(GitStatus.aggregate_directories({}), {}, "empty files has no root dot")
	_expect_equal(GitStatus.aggregate_directories({}, false), {}, "empty files excluding ignored has no root dot")
	var result: Dictionary = GitStatus.parse_porcelain("## main" + _nul + "!! ./build/cache/" + _nul)
	var directories: Dictionary = GitStatus.aggregate_directories(result["files"])
	_expect_equal(directories.keys(), ["", "build", "build/cache"], "ignored directory aggregates itself and ancestors")
	for key in directories.keys():
		_expect(not String(key).ends_with("/"), "directory key has no trailing slash: " + String(key))
		_expect(not String(key).begins_with("res://"), "directory key has no res://: " + String(key))
		_expect(not String(key).contains("\\"), "directory key is POSIX: " + String(key))
		_expect_dir_api(directories[key], "ignored directory " + String(key))
	_expect_equal(directories[""].get("description"), "1 ignored file", "single ignored directory description")
	_expect_equal(GitStatus.aggregate_directories(result["files"], false), {}, "only ignored excluded means no directories")

	result = GitStatus.parse_porcelain("!! ignored.log" + _nul)
	directories = GitStatus.aggregate_directories(result["files"])
	_expect_equal(directories.keys(), [""], "ordinary ignored file only creates root ancestor")
	_expect_equal(directories[""].get("kind"), "ignored", "ignored-only primary kind")
	_expect_equal(directories[""].get("code"), "I", "ignored-only primary code")
	_expect_equal(directories[""].get("has_conflicts"), false, "ignored-only has no conflict")
	_expect(not directories.has("ignored.log"), "ordinary file path is not a directory")

	var valid: Dictionary = _entry(" M placeholder")
	var invalid_files: Dictionary = {
		"../outside.txt": valid,
		"/absolute.txt": valid,
		"C:\\absolute.txt": valid,
		"file:///absolute.txt": valid,
		"user://outside.txt": valid,
		"res://": valid,
	}
	_expect_equal(GitStatus.aggregate_directories(invalid_files), {}, "absolute and escaping paths safely skipped")
	invalid_files = {
		1: valid,
		"bad": "not a dictionary",
		"empty": {},
		"./": valid,
	}
	_expect_equal(GitStatus.aggregate_directories(invalid_files), {}, "malformed file values and paths safely skipped")


func _test_aggregate_priority_and_ancestors() -> void:
	var result: Dictionary = GitStatus.parse_porcelain(
		"## main" + _nul
		+ "M  top/staged.txt" + _nul
		+ " M top/sub/modified.txt" + _nul
		+ "?? top/new.txt" + _nul
		+ "A  other/added.txt" + _nul
		+ "!! top/ignored.log" + _nul
		+ "UU conflict/conflict.txt" + _nul
		+ "D  deleted/deleted.txt" + _nul
		+ "A  staged/added.txt" + _nul
		+ "M  staged/staged.txt" + _nul
		+ " M priority/modified.txt" + _nul
		+ "A  priority/added.txt" + _nul
		+ "?? priority/untracked.txt" + _nul
		+ "D  priority/deleted.txt" + _nul
	)
	_expect_equal(result.get("error"), "", "priority fixture parses")
	var files: Dictionary = result["files"]
	var snapshot: Dictionary = files.duplicate(true)
	var directories: Dictionary = GitStatus.aggregate_directories(files)
	_expect_equal(files, snapshot, "aggregation does not mutate parsed files")
	for key in directories.keys():
		_expect_dir_api(directories[key], "aggregate " + String(key))

	var root: Dictionary = directories[""]
	_expect_equal(root.get("count"), 13, "root counts every eligible file")
	_expect_equal(root.get("kind"), "conflict", "root conflict has highest priority")
	_expect_equal(root.get("code"), "C", "root conflict code")
	_expect_equal(root.get("color_key"), "conflict", "root conflict color")
	_expect_equal(root.get("has_conflicts"), true, "root detects conflicts")
	_expect_equal(
		root.get("statuses"),
		PackedStringArray(["added", "conflict", "deleted", "ignored", "modified", "staged", "untracked"]),
		"root statuses are unique and alphabetically sorted"
	)
	_expect_equal(
		root.get("description"),
		"13 files: added, conflict, deleted, ignored, modified, staged, untracked",
		"root mixed ignored description"
	)

	var top: Dictionary = directories["top"]
	_expect_equal(top.get("count"), 4, "top includes descendant modified and ignored file")
	_expect_equal(top.get("kind"), "modified", "modified outranks staged and untracked")
	_expect_equal(top.get("code"), "M", "top modified code")
	_expect_equal(top.get("description"), "4 files: ignored, modified, staged, untracked", "top description")
	_expect_equal(directories["top/sub"].get("count"), 1, "nested ancestor directory included")
	_expect_equal(directories["top/sub"].get("description"), "1 changed file: modified", "singular changed description")
	_expect_equal(directories["other"].get("kind"), "added", "only addition has added kind")
	_expect_equal(directories["other"].get("code"), "A", "added directory code")
	_expect_equal(directories["conflict"].get("kind"), "conflict", "only conflict has conflict kind")
	_expect_equal(directories["conflict"].get("has_conflicts"), true, "nested directory detects conflict")
	_expect_equal(directories["deleted"].get("kind"), "deleted", "only deletion has deleted kind")
	_expect_equal(directories["deleted"].get("code"), "D", "deleted directory code")
	_expect_equal(directories["staged"].get("kind"), "added", "added and staged share priority, added deterministically wins")
	_expect_equal(directories["staged"].get("statuses"), PackedStringArray(["added", "staged"]), "staged kind retained in status list")
	_expect_equal(directories["staged"].get("color_key"), "added", "added/staged primary color")
	_expect_equal(directories["priority"].get("kind"), "deleted", "deleted outranks modified, added, and untracked")
	_expect_equal(directories["priority"].get("description"), "4 changed files: added, deleted, modified, untracked", "priority directory description")

	var tooltip_files: Dictionary = root["file_statuses"]
	_expect_equal(tooltip_files["top/new.txt"].get("kind"), "untracked", "root tooltip includes individual kind")
	_expect_equal(tooltip_files["top/new.txt"].get("description"), "Untracked (unstaged)", "root tooltip includes individual description")
	_expect_equal(directories["top"]["file_statuses"]["top/sub/modified.txt"].get("worktree_code"), "M", "ancestor tooltip includes descendant XY")
	_expect_equal(tooltip_files["top/ignored.log"].get("ignored"), true, "default tooltip includes ignored file")
	_expect(not directories.has("top/staged.txt"), "real file path is not itself added as a directory")
	_expect(not directories.has("top/sub/modified.txt"), "nested real file path is not a directory")

	directories = GitStatus.aggregate_directories(files, false)
	_expect_equal(directories[""].get("count"), 12, "ignored excluded from root count")
	_expect_equal(
		directories[""].get("description"),
		"12 changed files: added, conflict, deleted, modified, staged, untracked",
		"ignored excluded from root description"
	)
	_expect_equal(directories["top"].get("count"), 3, "ignored excluded from nested ancestor count")
	_expect_equal(directories["top"].get("description"), "3 changed files: modified, staged, untracked", "nested ignored exclusion description")
	_expect(not directories[""]["file_statuses"].has("top/ignored.log"), "ignored excluded from individual tooltip data")


func _test_aggregate_rename_and_copy_sources() -> void:
	var result: Dictionary = GitStatus.parse_porcelain(
		"## main" + _nul + "R  new/renamed.txt" + _nul + "old/source.txt" + _nul
		+ "C  copied/file.txt" + _nul + "unchanged/source.txt" + _nul
		+ " M old/modified.txt" + _nul
	)
	_expect_equal(result.get("error"), "", "rename aggregation fixture parses")
	var directories: Dictionary = GitStatus.aggregate_directories(result["files"])
	var root: Dictionary = directories[""]
	_expect_equal(root.get("count"), 4, "root counts three real files plus one rename source")
	_expect_equal(root.get("statuses"), PackedStringArray(["added", "deleted", "modified"]), "root includes rename source deletion")
	_expect_equal(root.get("kind"), "deleted", "rename source deletion sets root priority")
	_expect_equal(root.get("description"), "4 changed files: added, deleted, modified", "rename source root description")
	_expect_equal(directories["new"].get("kind"), "added", "rename target is added")
	_expect_equal(directories["copied"].get("kind"), "added", "copy target is added")
	_expect(not directories.has("unchanged"), "copy origin is not incorrectly aggregated as deleted")
	_expect_equal(directories["old"].get("count"), 2, "old directory contains real modified file and deletion source")
	_expect_equal(directories["old"].get("kind"), "deleted", "old directory deletion source priority")
	_expect_equal(directories["old"].get("statuses"), PackedStringArray(["deleted", "modified"]), "old directory real and source statuses")

	var old_files: Dictionary = directories["old"]["file_statuses"]
	var source: Dictionary = old_files["old/source.txt"]
	_expect_equal(source.get("kind"), "deleted", "synthetic source kind is deleted")
	_expect_equal(source.get("is_rename_source"), true, "synthetic source marked for UI")
	_expect_equal(source.get("rename_target"), "new/renamed.txt", "synthetic source records target")
	_expect_equal(source.get("description"), "Deleted (staged rename source)", "synthetic source description")
	_expect_equal(source.get("index_code"), "D", "staged rename source deletion in index")
	_expect_equal(source.get("staged"), true, "staged rename source staged flag")
	_expect_equal(source.get("unstaged"), false, "staged rename source not unstaged")
	_expect_equal(directories["new"]["file_statuses"]["new/renamed.txt"].get("orig_path"), "old/source.txt", "target retains rename origin")
	_expect_equal(directories["copied"]["file_statuses"]["copied/file.txt"].get("orig_path"), "unchanged/source.txt", "copy retains origin without deletion marker")

	result = GitStatus.parse_porcelain("## main" + _nul + "R  new/renamed.txt" + _nul + "old/source.txt" + _nul + "?? old/source.txt" + _nul)
	directories = GitStatus.aggregate_directories(result["files"])
	_expect_equal(directories[""].get("statuses"), PackedStringArray(["added", "untracked"]), "real old status suppresses synthetic deletion")
	_expect_equal(directories["old"].get("kind"), "untracked", "real old status is not overwritten")
	_expect_equal(directories["old"]["file_statuses"]["old/source.txt"].get("untracked"), true, "real old untracked status retained")
	_expect_equal(directories["old"]["file_statuses"]["old/source.txt"].get("is_rename_source", false), false, "real status not marked synthetic")

	result = GitStatus.parse_porcelain("## main" + _nul + "R  new/renamed.txt" + _nul + "old/source.txt" + _nul + "!! old/source.txt" + _nul)
	directories = GitStatus.aggregate_directories(result["files"], false)
	_expect_equal(directories.keys(), ["", "new"], "represented ignored old path prevents source deletion when ignored excluded")
	_expect_equal(directories[""].get("count"), 1, "excluded ignored source does not become deleted source")
	_expect(not directories.has("old"), "excluded real ignored source leaves no old directory")
	directories = GitStatus.aggregate_directories(result["files"], true)
	_expect_equal(directories["old"].get("kind"), "ignored", "included real ignored old path wins over source marker")
	_expect_equal(directories[""].get("statuses"), PackedStringArray(["added", "ignored"]), "ignored old source is represented, not deleted")


func _test_aggregate_normalization_and_partial_values() -> void:
	var modified: Dictionary = _entry(" M placeholder")
	var added: Dictionary = _entry("A  placeholder")
	var conflict: Dictionary = _entry("UU placeholder")
	var untracked: Dictionary = _entry("?? placeholder")
	var ignored: Dictionary = _entry("!! placeholder")
	var files: Dictionary = {
		"./café\\子\\😀 file.txt": modified.duplicate(true),
		"./src\\café\\..\\child\\file.txt": modified.duplicate(true),
		"res://src\\root.txt": added.duplicate(true),
		"./root conflict.txt": conflict.duplicate(true),
		"../outside.txt": untracked.duplicate(true),
		"C:\\absolute.txt": ignored.duplicate(true),
		"\\leading.txt": untracked.duplicate(true),
	}
	var snapshot: Dictionary = files.duplicate(true)
	var directories: Dictionary = GitStatus.aggregate_directories(files)
	_expect_equal(files, snapshot, "normalization does not mutate input dictionaries")
	_expect_equal(directories.keys(), ["", "café", "café/子", "src", "src/child"], "Unicode, dot, backslash, and parent paths normalized")
	_expect_equal(directories[""].get("count"), 4, "invalid normalization inputs skipped")
	_expect_equal(directories[""].get("description"), "4 changed files: added, conflict, modified", "normalization root description")
	_expect(directories[""]["file_statuses"].has("café/子/😀 file.txt"), "Unicode file tooltip path preserved exactly")
	_expect(directories[""]["file_statuses"].has("src/child/file.txt"), "internal Unicode parent path resolved")
	_expect(directories[""]["file_statuses"].has("src/root.txt"), "res:// input becomes repository-relative tooltip path")
	_expect(directories[""]["file_statuses"].has("root conflict.txt"), "root-level file has root ancestor only")
	for key in directories.keys():
		_expect(not String(key).ends_with("/"), "normalized directory has no trailing slash")
		_expect(not String(key).contains("\\"), "normalized directory uses POSIX separators")
		_expect(not String(key).begins_with("res://"), "normalized directory has no res:// prefix")
	_expect(not directories.has("café/子/😀 file.txt"), "Unicode file is not added as a directory")

	files = {
		"partial/staged.txt": {"display_code": "M", "staged": true, "unstaged": false},
		"partial/untracked.txt": {"untracked": true},
		"partial/conflict.txt": {"display_code": "C"},
		"partial/copy.txt": {"display_code": "C", "color_key": "added"},
		"partial/invalid.txt": {"index_code": "Z", "worktree_code": "Z"},
		"not-dictionary": "bad",
		"empty": {},
		"": {"path": "fallback/file.txt", "ignored": true},
		"../bad": {"path": "valid.txt", "untracked": true},
	}
	directories = GitStatus.aggregate_directories(files)
	_expect_equal(directories.keys(), ["", "fallback", "partial"], "partial dictionaries safely produce only valid directories")
	_expect_equal(directories[""].get("count"), 5, "partial statuses counted, malformed values skipped")
	_expect_equal(directories[""].get("description"), "5 files: added, conflict, ignored, staged, untracked", "partial root description")
	_expect_equal(directories["partial"].get("kind"), "conflict", "partial conflict primary kind")
	_expect_equal(directories["partial"].get("statuses"), PackedStringArray(["added", "conflict", "staged", "untracked"]), "partial statuses sorted")
	_expect_equal(directories["partial"]["file_statuses"]["partial/staged.txt"].get("kind"), "staged", "partial staged M inferred")
	_expect_equal(directories["partial"]["file_statuses"]["partial/staged.txt"].get("color_key"), "staged", "partial staged color")
	_expect_equal(directories["partial"]["file_statuses"]["partial/untracked.txt"].get("description"), "Untracked (unstaged)", "partial untracked description generated")
	_expect_equal(directories["partial"]["file_statuses"]["partial/conflict.txt"].get("kind"), "conflict", "bare C display has documented conflict meaning")
	_expect_equal(directories["partial"]["file_statuses"]["partial/copy.txt"].get("kind"), "added", "copy C with added color is not conflict")
	_expect_equal(directories["partial"]["file_statuses"]["partial/copy.txt"].get("conflict"), false, "partial copy not conflict")
	_expect_equal(directories["fallback"].get("description"), "1 ignored file", "empty dictionary key can use value path")
	_expect(not directories.has("valid"), "invalid supplied key cannot be replaced by valid value path")


func _test_display_names_and_determinism() -> void:
	_expect_equal(GitStatus.display_name("A"), "Added", "display name A")
	_expect_equal(GitStatus.display_name("M"), "Modified", "display name M")
	_expect_equal(GitStatus.display_name("D"), "Deleted", "display name D")
	_expect_equal(GitStatus.display_name("R"), "Renamed", "display name R")
	_expect_equal(GitStatus.display_name("T"), "Type changed", "display name T")
	_expect_equal(GitStatus.display_name("U"), "Untracked", "display name U")
	_expect_equal(GitStatus.display_name("I"), "Ignored", "display name I")
	_expect_equal(GitStatus.display_name("C"), "Conflict", "display name C")
	_expect_equal(GitStatus.display_name("m"), "Modified", "display name accepts lowercase")
	_expect_equal(GitStatus.display_name(""), "Unknown", "empty display name is Unknown")
	_expect_equal(GitStatus.display_name("Z"), "Unknown", "unknown display name is Unknown")

	var data: String = "## main...origin/main [ahead 1]" + _nul + "M  a.txt" + _nul + "?? b.txt" + _nul
	var first: Dictionary = GitStatus.parse_porcelain(data)
	var second: Dictionary = GitStatus.parse_porcelain(data)
	_expect_equal(first, second, "same input deterministically parses to same result")
	var first_aggregate: Dictionary = GitStatus.aggregate_directories(first["files"])
	var second_aggregate: Dictionary = GitStatus.aggregate_directories(second["files"])
	_expect_equal(first_aggregate, second_aggregate, "same files deterministically aggregate to same result")
