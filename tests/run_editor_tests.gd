extends SceneTree
## End-to-end test driver for the real Godot editor and Git Source Control add-on.
##
## Run from the source project:
##   Godot.exe --headless --path <source project> --script res://tests/run_editor_tests.gd
##
## The source project is read only. All editor imports, Git configuration,
## script edits, and settings saves happen in a new project under OS.get_temp_dir().
## No shell is involved: Godot and Git are executed with separate argument arrays.
## Captured output includes both stdout and stderr (OS.execute merges them when
## read_stderr=true) and is also saved to import_stdout_stderr.log and
## editor_stdout_stderr.log in the fixture directory.

const ADDON_RELATIVE_PATH: String = "addons/git_source_control"
const ADDON_CONFIG_PATH: String = "addons/git_source_control/plugin.cfg"
const HARNESS_SOURCE_PATH: String = "tests/editor_test_plugin.gd"
const HARNESS_PLUGIN_PATH: String = "addons/editor_test_harness/plugin.gd"
const TEMP_PREFIX: String = "git_source_control_editor_"
# With the fixture's max_fps=60, 1800 editor iterations bound a broken startup
# at about 30 seconds. The harness also has an independent 25-second wall bound.
const EDITOR_QUIT_AFTER_ITERATIONS: int = 1800

const CLEAN_TEXT: String = "extends RefCounted\n# CLEAN\nfunc value() -> String:\n\treturn \"clean\""
const CHANGED_BASELINE: String = "extends RefCounted\n# FIRST\nfunc first() -> String:\n\treturn \"first original\"\n# MIDDLE\nfunc middle() -> String:\n\treturn \"keep middle\"\n# LAST\nfunc last() -> String:\n\treturn \"last original\""
const CHANGED_WORKING: String = "extends RefCounted\n# FIRST\nfunc first() -> String:\n\treturn \"first working\"\n# MIDDLE\nfunc middle() -> String:\n\treturn \"keep middle\"\n# LAST\nfunc last() -> String:\n\treturn \"last working\""
const DELETED_LINES_BASELINE: String = "extends RefCounted\n# BEFORE deletion\nfunc before() -> String:\n\treturn \"before\"\n# REMOVE_THIS_LINE\nfunc after() -> String:\n\treturn \"after\""
const DELETED_LINES_WORKING: String = "extends RefCounted\n# BEFORE deletion\nfunc before() -> String:\n\treturn \"before\"\nfunc after() -> String:\n\treturn \"after\""
const RESTORED_TEXT: String = "extends RefCounted\n# RESTORED\nfunc value() -> String:\n\treturn \"restored\""
const DELETED_TEXT: String = "extends RefCounted\n# DELETED\nfunc value() -> String:\n\treturn \"deleted\""
const UNTRACKED_TEXT: String = "extends RefCounted\n# NEW\nfunc new_value() -> String:\n\treturn \"untracked\""
const SHADER_TEXT: String = "shader_type canvas_item;\n\nvoid fragment() {\n\tCOLOR = vec4(0.2, 0.5, 0.9, 1.0);\n}"

var _source_root: String = ""
var _temp_parent: String = ""
var _temp_name: String = ""
var _temp_root: String = ""
var _project_root: String = ""
var _result_path: String = ""
var _empty_hooks_path: String = ""
var _runner_assertions: int = 0
var _runner_failures: Array[String] = []


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	print("Git Source Control: real Godot editor integration tests")
	if not _prepare_fixture():
		_finish({})
		return

	var import_result: Dictionary = _execute_captured(
		OS.get_executable_path(),
		PackedStringArray(["--headless", "--path", _project_root, "--import"]),
		"import_stdout_stderr.log"
	)
	_record_import_output(import_result)
	if int(import_result.get("exit_code", -1)) == OK:
		# Import-generated metadata is part of the initial fixture. Import first,
		# then commit, so status assertions are not polluted by generated .import
		# files. Generated .uid files and .godot/ are deliberately Git-ignored.
		var committed: bool = _commit_initial_fixture()
		var changes_ready: bool = _create_working_changes() if committed else false
		if not committed or not changes_ready:
			_finish({})
			return
		var editor_result: Dictionary = _execute_captured(
			OS.get_executable_path(),
			PackedStringArray([
				"--headless", "--path", _project_root, "--editor", "--quit-after",
				str(EDITOR_QUIT_AFTER_ITERATIONS), "--", "--run-editor-integration",
			]),
			"editor_stdout_stderr.log"
		)
		var harness_result: Dictionary = _validate_editor_run(editor_result)
		_finish(harness_result)
	else:
		_record(false, "editor asset import exited successfully; exit=%d\n%s" % [
			int(import_result.get("exit_code", -1)), str(import_result.get("output", "")),
		])
		_finish({})


func _prepare_fixture() -> bool:
	# globalize_path("res://") is obtained from the invoking project, not from
	# the shell working directory or the runner's own filename. Normalize its
	# platform-specific trailing slash and verify both required source files.
	var globalized_source_root: String = str(ProjectSettings.globalize_path("res://")).replace("\\", "/").simplify_path()
	_source_root = globalized_source_root.trim_suffix("/")
	# Do not turn POSIX "/" into "" or Windows "C:/" into drive-relative "C:".
	if _source_root.is_empty() and globalized_source_root == "/":
		_source_root = "/"
	elif _source_root.length() == 2 and _source_root.substr(1, 1) == ":":
		_source_root += "/"
	_record(not _source_root.is_empty() and _source_root.is_absolute_path(), "source project root is absolute")
	_record(FileAccess.file_exists(_source_root.path_join(ADDON_CONFIG_PATH)), "source add-on plugin.cfg exists")
	_record(FileAccess.file_exists(_source_root.path_join(HARNESS_SOURCE_PATH)), "source editor harness exists")
	if not _runner_failures.is_empty():
		return false

	_temp_parent = str(OS.get_temp_dir()).replace("\\", "/").simplify_path().trim_suffix("/")
	_record(not _temp_parent.is_empty() and _temp_parent.is_absolute_path(), "OS temporary directory is absolute")
	_temp_name = "%s%d_%d" % [TEMP_PREFIX, Time.get_ticks_usec(), OS.get_process_id()]
	_temp_root = _temp_parent.path_join(_temp_name).simplify_path()
	_record(_valid_temp_root(_temp_root), "new fixture path is an immediate child of the OS temporary directory")
	_record(not DirAccess.dir_exists_absolute(_temp_root) and not FileAccess.file_exists(_temp_root), "fixture path is new and isolated")
	if not _runner_failures.is_empty():
		return false
	if not _ensure_dir(_temp_root, "fixture root"):
		return false
	_project_root = _temp_root.path_join("project").simplify_path()
	_result_path = _temp_root.path_join("editor_result.json").simplify_path()
	_empty_hooks_path = _temp_root.path_join("_empty_git_hooks").simplify_path()
	if not _ensure_dir(_project_root, "isolated Godot project"):
		return false
	if not _ensure_dir(_empty_hooks_path, "empty Git hooks directory"):
		return false
	print("EDITOR TEST FIXTURE: " + _temp_root)

	if not _copy_addon_tree(_source_root.path_join(ADDON_RELATIVE_PATH), _project_root.path_join(ADDON_RELATIVE_PATH)):
		return false
	var harness_text: String = _read_file(_source_root.path_join(HARNESS_SOURCE_PATH))
	if not _runner_failures.is_empty():
		return false
	if not _write_text(_project_root.path_join(HARNESS_PLUGIN_PATH), harness_text, "copied @tool editor harness"):
		return false
	var config_text: String = "[plugin]\n\nname=\"Editor integration harness\"\ndescription=\"Isolated real-editor tests for Git Source Control.\"\nauthor=\"Integration tests\"\nversion=\"1.0\"\nscript=\"plugin.gd\"\n"
	if not _write_text(_project_root.path_join("addons/editor_test_harness/plugin.cfg"), config_text, "generated harness plugin.cfg"):
		return false
	if not _generate_project_file() or not _write_demo_files():
		return false
	return _initialize_git_repository()


func _generate_project_file() -> bool:
	# JSON strings are also valid escaped Godot ConfigFile string literals.
	var result_literal: String = JSON.stringify(_result_path)
	var project_text: String = """; Generated isolated editor-integration fixture; not the source project.
config_version=5

[application]

config/name="Git Source Control Editor Integration"
config/features=PackedStringArray("4.8", "GL Compatibility")
run/max_fps=60

[editor_plugins]

enabled=PackedStringArray("res://addons/git_source_control/plugin.cfg", "res://addons/editor_test_harness/plugin.cfg")

[git_source_control]

gutter/enabled=true
filesystem/enabled=true
gutter/show_untracked=true
filesystem/show_ignored=false
gutter/baseline="index"
git/executable="git"
git/project_path=""
git/poll_interval_seconds=0.5

[git_source_control_test]

result_path=%s

[rendering]

renderer/rendering_method="gl_compatibility"
renderer/rendering_method.mobile="gl_compatibility"
""" % result_literal
	return _write_text(_project_root.path_join("project.godot"), project_text, "isolated project with both editor plugins and absolute result path")


func _write_demo_files() -> bool:
	var files: Dictionary = {
		".gitignore": ".godot/\n*.uid\nignored.log\n",
		"scripts/clean.gd": CLEAN_TEXT,
		"scripts/changed.gd": CHANGED_BASELINE,
		"scripts/deleted_lines.gd": DELETED_LINES_BASELINE,
		"scripts/restored.gd": RESTORED_TEXT,
		"scripts/to_delete.gd": DELETED_TEXT,
		# new_file.gd is deliberately created only after the initial commit.
		"ignored.log": "This controlled fixture is intentionally Git-ignored.\n",
		"demo.gdshader": SHADER_TEXT,
	}
	for relative_path in files:
		if not _write_text(_project_root.path_join(str(relative_path)), str(files[relative_path]), "controlled demo " + str(relative_path)):
			return false
	return true


func _initialize_git_repository() -> bool:
	# All configuration writes are --local to this new repository. The commit
	# command additionally overrides hooks/signing/EOL options, without writing
	# any global or system Git configuration.
	if not _git(PackedStringArray(["init", "-b", "main"]), "initialize real local Git repository on main"):
		return false
	var local_settings: Dictionary = {
		"user.name": "Editor Integration Test",
		"user.email": "editor-integration@example.invalid",
		"core.autocrlf": "false",
		"core.safecrlf": "false",
	}
	for key in local_settings:
		if not _git(PackedStringArray(["config", "--local", str(key), str(local_settings[key])]), "local Git setting " + str(key)):
			return false
	return true


func _commit_initial_fixture() -> bool:
	if not _git(PackedStringArray(["add", "--all"]), "stage initial add-on, harness, and controlled demo scripts"):
		return false
	return bool(_git(PackedStringArray([
		"-c", "core.hooksPath=" + _empty_hooks_path,
		"-c", "commit.gpgSign=false",
		"-c", "user.name=Editor Integration Test",
		"-c", "user.email=editor-integration@example.invalid",
		"commit", "--quiet", "--no-verify", "--no-gpg-sign", "-m", "Controlled editor integration fixtures",
	]), "commit initial fixture with local test identity").get("ok", false))


func _create_working_changes() -> bool:
	if not _write_text(_project_root.path_join("scripts/changed.gd"), CHANGED_WORKING, "leave tracked modified GDScript"):
		return false
	if not _write_text(_project_root.path_join("scripts/deleted_lines.gd"), DELETED_LINES_WORKING, "leave tracked script with a deleted line"):
		return false
	# A filesystem removal leaves an ordinary worktree D, not a staged deletion.
	if not _record(DirAccess.remove_absolute(_project_root.path_join("scripts/to_delete.gd")) == OK, "leave a tracked deleted GDScript on disk"):
		return false
	if not _write_text(_project_root.path_join("scripts/new_file.gd"), UNTRACKED_TEXT, "leave controlled untracked GDScript"):
		return false
	if not _write_text(_project_root.path_join("ignored.log"), "This controlled fixture is intentionally Git-ignored.\n", "leave controlled ignored file"):
		return false
	return bool(_git(PackedStringArray(["status", "--porcelain=v1", "--untracked-files=all", "--ignored=matching"]), "verify real fixture working tree status").get("ok", false))


func _copy_addon_tree(source: String, destination: String) -> bool:
	var directory: DirAccess = DirAccess.open(source)
	if not _record(directory != null, "open source add-on directory " + source):
		return false
	directory.include_hidden = true
	directory.include_navigational = false
	var list_error: Error = directory.list_dir_begin()
	if not _record(list_error == OK, "list source add-on directory " + source + ": " + error_string(list_error)):
		return false
	var success: bool = true
	var entry: String = directory.get_next()
	while not entry.is_empty():
		var source_child: String = source.path_join(entry).simplify_path()
		var destination_child: String = destination.path_join(entry).simplify_path()
		if not source_child.begins_with(_source_root.path_join(ADDON_RELATIVE_PATH) + "/") or not destination_child.begins_with(_project_root.path_join(ADDON_RELATIVE_PATH) + "/"):
			_record(false, "refuse add-on copy outside validated source/destination: " + source_child)
			success = false
			break
		if directory.is_link(entry):
			_record(false, "refuse symbolic link in copied add-on: " + source_child)
			success = false
			break
		if directory.current_is_dir():
			if not _ensure_dir(destination_child, "copied add-on directory"):
				success = false
				break
			if not _copy_addon_tree(source_child, destination_child):
				success = false
				break
		else:
			if not _copy_file(source_child, destination_child):
				success = false
				break
		entry = directory.get_next()
	directory.list_dir_end()
	return success


func _copy_file(source: String, destination: String) -> bool:
	var input: FileAccess = FileAccess.open(source, FileAccess.READ)
	if not _record(input != null, "read source file " + source):
		return false
	var length: int = input.get_length()
	var bytes: PackedByteArray = input.get_buffer(length)
	var input_error: Error = input.get_error()
	input.close()
	if not _record(bytes.size() == length and input_error == OK, "read every byte of " + source):
		return false
	if not _ensure_dir(destination.get_base_dir(), "copied file parent"):
		return false
	var output: FileAccess = FileAccess.open(destination, FileAccess.WRITE)
	if not _record(output != null, "create copied file " + destination):
		return false
	output.store_buffer(bytes)
	var written: int = output.get_position()
	var output_error: Error = output.get_error()
	output.close()
	return _record(written == length and output_error == OK, "copy exact bytes to " + destination)


func _write_text(path: String, text: String, label: String) -> bool:
	if not _ensure_dir(path.get_base_dir(), label + " parent"):
		return false
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if not _record(file != null, label + ": open " + path):
		return false
	var bytes: PackedByteArray = text.to_utf8_buffer()
	file.store_buffer(bytes)
	var position: int = file.get_position()
	var error: Error = file.get_error()
	file.close()
	return _record(position == bytes.size() and error == OK, label + ": write complete UTF-8 file " + path)


func _read_file(path: String) -> String:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if not _record(file != null, "read " + path):
		return ""
	var text: String = file.get_as_text()
	var error: Error = file.get_error()
	file.close()
	_record(error == OK, "read complete " + path)
	return text


func _ensure_dir(path: String, label: String) -> bool:
	if DirAccess.dir_exists_absolute(path):
		return _record(not FileAccess.file_exists(path), label + ": directory path is not a file " + path)
	return _record(DirAccess.make_dir_recursive_absolute(path) == OK, label + ": create " + path)


func _git(arguments: PackedStringArray, label: String) -> Dictionary:
	var command: PackedStringArray = PackedStringArray([
		"--no-optional-locks", "-c", "core.quotepath=false",
		"-c", "core.autocrlf=false", "-c", "core.safecrlf=false",
		"-C", _project_root,
	])
	command.append_array(arguments)
	var result: Dictionary = _execute_captured("git", command, "")
	var success: bool = _record(int(result.get("exit_code", -1)) == OK, label)
	result["ok"] = int(result.get("exit_code", -1)) == OK
	if not success:
		printerr("Git fixture command failed: " + str(result.get("output", "")))
	return result


func _execute_captured(executable: String, arguments: PackedStringArray, log_name: String) -> Dictionary:
	var output: Array = []
	# true captures stderr together with stdout without invoking a shell.
	var exit_code: int = OS.execute(executable, arguments, output, true, false)
	var captured: String = ""
	for part in output:
		captured += str(part)
	if not log_name.is_empty():
		_write_text(_temp_root.path_join(log_name), captured, "captured stdout/stderr " + log_name)
	return {"exit_code": exit_code, "output": captured}


func _record_import_output(result: Dictionary) -> void:
	_record(int(result.get("exit_code", -1)) == OK, "headless editor import exits successfully")
	_record_no_engine_errors(str(result.get("output", "")), "import")
	if int(result.get("exit_code", -1)) != OK:
		printerr("Editor import output:\n" + str(result.get("output", "")))


func _validate_editor_run(process_result: Dictionary) -> Dictionary:
	var output: String = str(process_result.get("output", ""))
	var exit_code: int = int(process_result.get("exit_code", -1))
	var result: Dictionary = {}
	_record(FileAccess.file_exists(_result_path), "editor harness writes its configured absolute JSON result path")
	if FileAccess.file_exists(_result_path):
		var parser := JSON.new()
		var error: Error = parser.parse(_read_file(_result_path))
		if _record(error == OK, "editor result is valid JSON: " + parser.get_error_message()):
			var value: Variant = parser.data
			if _record(typeof(value) == TYPE_DICTIONARY, "editor JSON root is a Dictionary"):
				result = value
	_record_no_engine_errors(output, "editor")
	var leaked := RegEx.new()
	leaked.compile("(?im)^\\s*WARNING:.*(?:ObjectDB instances leaked|Orphan StringName|orphaned|leaked at exit)")
	_record(leaked.search(output) == null, "editor output reports no object leaks at exit")
	_record(exit_code == OK, "editor process exits successfully; exit=%d" % exit_code)
	_validate_result_schema(result)
	if exit_code != OK or result.is_empty() or int(result.get("failed", 0)) != 0:
		printerr("Editor stdout/stderr:\n" + output)
	return result


func _validate_result_schema(result: Dictionary) -> void:
	if not _record(not result.is_empty(), "nonempty editor result is available for validation"):
		return
	var required: PackedStringArray = PackedStringArray(["passed", "failed", "assertions", "failures"])
	_record(result.size() == required.size(), "editor result has exactly the four documented fields")
	for key in required:
		_record(result.has(key), "editor result has " + key)
	for key in PackedStringArray(["passed", "failed", "assertions"]):
		var value: Variant = result.get(key)
		var integer_json_number: bool = typeof(value) == TYPE_INT or (typeof(value) == TYPE_FLOAT and is_finite(float(value)) and float(value) == floor(float(value)))
		_record(integer_json_number, "editor result " + key + " is an integer-valued JSON number")
		if integer_json_number:
			# Godot's JSON parser represents every JSON number as a float, even
			# when the harness serialized an int. Preserve strict integrality
			# while normalizing the validated numbers back to the API's int type.
			result[key] = int(value)
	_record(typeof(result.get("failures")) == TYPE_ARRAY, "editor result failures is an Array")
	if typeof(result.get("failures")) != TYPE_ARRAY:
		return
	var failures: Array = result["failures"]
	var all_strings: bool = true
	for failure in failures:
		if typeof(failure) != TYPE_STRING:
			all_strings = false
	_record(all_strings, "every editor failure description is a String")
	var passed: int = int(result.get("passed", -1))
	var failed: int = int(result.get("failed", -1))
	var assertions: int = int(result.get("assertions", -1))
	_record(assertions > 0 and passed >= 0 and failed >= 0, "editor assertion counts are valid and nonempty")
	_record(passed + failed == assertions, "passed + failed equals assertion count")
	_record(failures.size() == failed, "failure description count matches failed assertions")
	_record((failed == 0) == (passed == assertions), "success flag is consistent with assertion counts")


func _record_no_engine_errors(output: String, phase: String) -> void:
	var error_pattern := RegEx.new()
	error_pattern.compile("(?im)^\\s*(?:SCRIPT\\s+)?ERROR\\s*:")
	var matches: Array[String] = []
	var start: int = 0
	while start < output.length():
		var match_result: RegExMatch = error_pattern.search(output, start)
		if match_result == null:
			break
		var line_start: int = match_result.get_start()
		var line_end: int = output.find("\n", line_start)
		if line_end < 0:
			line_end = output.length()
		var line: String = output.substr(line_start, line_end - line_start).strip_edges()
		# Deliberately no error allowlist: even an unexpected headless-editor
		# diagnostic is a test failure, not silently accepted engine noise.
		if not _known_benign_engine_error(line):
			matches.append(line)
		start = line_end + 1
	if output.contains("Unicode parsing error"):
		matches.append("Unicode parsing error (unexpected NUL diagnostic)")
	_record(matches.is_empty(), phase + " stdout/stderr contains no SCRIPT ERROR, ERROR, or Unicode diagnostics" + ("\n" + "\n".join(matches) if not matches.is_empty() else ""))


func _known_benign_engine_error(_line: String) -> bool:
	return false


func _record(condition: bool, label: String) -> bool:
	_runner_assertions += 1
	if condition:
		return true
	_runner_failures.append(label)
	printerr("RUNNER FAIL: " + label)
	return false


func _finish(harness_result: Dictionary) -> void:
	var harness_assertions: int = int(harness_result.get("assertions", 0)) if not harness_result.is_empty() else 0
	var harness_failed: int = int(harness_result.get("failed", 0)) if not harness_result.is_empty() else 0
	var all_passed: bool = _runner_failures.is_empty() and not harness_result.is_empty() and harness_failed == 0
	var cleaned: bool = false
	if all_passed:
		# Cleanup is attempted only after the editor process has exited and every
		# assertion/output/schema check has passed. Validate the exact new root
		# again before recursively removing anything, and never follow links.
		if _record(_valid_temp_root(_temp_root), "cleanup root still matches this invocation's isolated fixture"):
			var cleanup_error: Error = _remove_validated_tree(_temp_root)
			cleaned = _record(cleanup_error == OK, "success cleanup removes only the isolated fixture: " + error_string(cleanup_error))
			if cleaned:
				cleaned = _record(not DirAccess.dir_exists_absolute(_temp_root), "successful fixture cleanup leaves no temporary directory")
		all_passed = _runner_failures.is_empty() and cleaned
	print("Git Source Control editor integration: %s; %d harness passed, %d harness failed, %d harness assertions, %d runner assertions, %d runner failures" % [
		"PASS" if all_passed else "FAIL",
		int(harness_result.get("passed", 0)), harness_failed, harness_assertions,
		_runner_assertions, _runner_failures.size(),
	])
	if all_passed:
		print("All editor assertions passed; isolated temporary fixture cleaned: " + _temp_root)
	else:
		var failures: Variant = harness_result.get("failures", [])
		if typeof(failures) == TYPE_ARRAY:
			for failure in failures:
				printerr("EDITOR FAIL: " + str(failure))
		for failure in _runner_failures:
			printerr("RUNNER FAILURE: " + failure)
		printerr("Temporary fixture kept for reproduction: " + _temp_root)
		if not _result_path.is_empty():
			printerr("JSON result: " + _result_path)
	quit(0 if all_passed else 1)


func _valid_temp_root(path: String) -> bool:
	if path.is_empty() or _temp_parent.is_empty() or _temp_name.is_empty():
		return false
	var normalized: String = path.replace("\\", "/").simplify_path().trim_suffix("/")
	if normalized != path or normalized != _temp_parent.path_join(_temp_name):
		return false
	if not normalized.is_absolute_path() or normalized == _temp_parent:
		return false
	if not _temp_name.begins_with(TEMP_PREFIX) or _temp_name.contains("/") or _temp_name.contains("\\") or _temp_name.contains(".."):
		return false
	if not normalized.begins_with(_temp_parent + "/") or not normalized.get_file().begins_with(TEMP_PREFIX):
		return false
	var parent: DirAccess = DirAccess.open(_temp_parent)
	return parent != null and not parent.is_link(_temp_name)


func _remove_validated_tree(path: String) -> Error:
	if not _valid_temp_root(_temp_root):
		return ERR_INVALID_PARAMETER
	if path != _temp_root and not path.begins_with(_temp_root + "/"):
		return ERR_INVALID_PARAMETER
	var directory: DirAccess = DirAccess.open(path)
	if directory == null:
		return DirAccess.get_open_error()
	directory.include_hidden = true
	directory.include_navigational = false
	var list_error: Error = directory.list_dir_begin()
	if list_error != OK:
		return list_error
	var entry: String = directory.get_next()
	while not entry.is_empty():
		var child: String = path.path_join(entry).simplify_path()
		if not child.begins_with(_temp_root + "/"):
			directory.list_dir_end()
			return ERR_INVALID_PARAMETER
		var error: Error = OK
		if directory.is_link(entry):
			error = directory.remove(entry)
		elif directory.current_is_dir():
			error = _remove_validated_tree(child)
		else:
			if FileAccess.get_read_only_attribute(child):
				error = FileAccess.set_read_only_attribute(child, false)
			if error == OK:
				error = directory.remove(entry)
		if error != OK:
			directory.list_dir_end()
			return error
		entry = directory.get_next()
	directory.list_dir_end()
	return DirAccess.remove_absolute(path)
