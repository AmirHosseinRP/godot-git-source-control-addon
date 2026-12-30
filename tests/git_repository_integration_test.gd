extends SceneTree
## Real-Git integration tests for GitRepository and GitRunner.
##
## Run from the add-on project's root:
##   Godot.exe --headless --path . --script res://tests/git_repository_integration_test.gd
## An optional substring filter, e.g. -- --case=runner, runs just matching cases.
##
## Every fixture is isolated under the operating system's temporary directory.
## Git configuration changes are always --local to a fixture repository. All
## repository/runner work is pumped on this SceneTree's main thread, including
## while awaiting discovery, status, and baseline signals.

const GitRepository = preload("res://addons/git_source_control/core/git_repository.gd")
const GitRunner = preload("res://addons/git_source_control/core/git_runner.gd")
const GitStatus = preload("res://addons/git_source_control/core/git_status.gd")

const WAIT_TIMEOUT_MS: int = 10000
const POLL_INTERVAL_SECONDS: float = 0.5

var _assertions: int = 0
var _failures: int = 0
var _passed_cases: int = 0
var _current_case: String = "setup"
var _temp_parent: String = ""
var _temp_name: String = ""
var _temp_root: String = ""
var _empty_hooks_path: String = ""
var _nul: String = ""
var _repositories: Array[RefCounted] = []
var _runners: Array[RefCounted] = []
var _repository_states: Dictionary = {}
var _runner_states: Dictionary = {}


func _initialize() -> void:
	# Avoid Godot 4.8's spurious diagnostic for the parser's one-time String.chr(0).
	var messages_enabled: bool = Engine.print_error_messages
	Engine.print_error_messages = false
	_nul = GitStatus._nul_character()
	Engine.print_error_messages = messages_enabled
	call_deferred("_run")


func _run() -> void:
	if not _create_temp_root():
		_finish()
		return

	var cases: Array[Dictionary] = [
		{"name": "Runner newline/NUL output and queued-work shutdown", "test": Callable(self, "_test_runner_outputs_and_queued_shutdown")},
		{"name": "Clean repository discovery and asynchronous baseline", "test": Callable(self, "_test_clean_repository_and_async_baseline")},
		{"name": "Project without a Git repository", "test": Callable(self, "_test_no_repository")},
		{"name": "Nested project scope and sibling exclusion", "test": Callable(self, "_test_nested_project_scope")},
		{"name": "Nested scoped index fingerprint and sibling staging", "test": Callable(self, "_test_nested_scoped_index_fingerprint")},
		{"name": "Spaces and Unicode in project and file paths", "test": Callable(self, "_test_spaces_and_unicode")},
		{"name": "Untracked file empty baseline and is_new", "test": Callable(self, "_test_untracked_baseline")},
		{"name": "Exact tracked index baselines and LF/CRLF preservation", "test": Callable(self, "_test_tracked_baseline_line_endings")},
		{"name": "Staged index baseline versus HEAD baseline", "test": Callable(self, "_test_staged_index_and_head_baselines")},
		{"name": "Unborn branch without an initial commit", "test": Callable(self, "_test_unborn_branch")},
		{"name": "Ignored files default exclusion and configure", "test": Callable(self, "_test_ignored_files_and_configure")},
		{"name": "Rename origin and deleted source aggregation", "test": Callable(self, "_test_rename_and_source_aggregation")},
		{"name": "Real linked worktree with a .git file", "test": Callable(self, "_test_real_git_worktree")},
		{"name": "Invalid Git executable and repository shutdown", "test": Callable(self, "_test_invalid_executable_and_shutdown")},
		{"name": "Configure baseline, forced refresh, and save-like refresh", "test": Callable(self, "_test_configure_and_refresh")},
	]
	var selected_case: String = ""
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--case="):
			selected_case = argument.trim_prefix("--case=").to_lower()
	var selected_any: bool = selected_case.is_empty()
	for test_case in cases:
		var case_name: String = str(test_case["name"])
		if not selected_case.is_empty() and not case_name.to_lower().contains(selected_case):
			continue
		selected_any = true
		var completed: bool = await _run_case(case_name, test_case["test"])
		if not completed:
			break
	_expect(selected_any, "command-line case filter matches at least one test")
	_finish()


func _run_case(name: String, test: Callable) -> bool:
	_current_case = name
	var failures_before: int = _failures
	print("RUN: " + name)
	var completed_value: Variant = await test.call()
	if not _expect(typeof(completed_value) == TYPE_BOOL, name + ": test returns its result"):
		return false
	var completed: bool = completed_value
	if not completed or _failures != failures_before:
		return false
	_passed_cases += 1
	print("PASS: " + name)
	return true


func _finish() -> void:
	_current_case = "shutdown and cleanup"
	_shutdown_all()
	_cleanup_temp_root()
	var exit_code: int = 0 if _failures == 0 else 1
	print("git_repository_integration_test: %d cases passed, %d failed, %d assertions; temp root: %s" % [
		_passed_cases, _failures, _assertions, _temp_root
	])
	quit(exit_code)


func _expect(condition: bool, label: String) -> bool:
	_assertions += 1
	if condition:
		return true
	_failures += 1
	printerr("FAIL [%s]: %s" % [_current_case, label])
	return false


func _expect_equal(actual: Variant, expected: Variant, label: String) -> bool:
	_assertions += 1
	if actual == expected:
		return true
	_failures += 1
	var expected_text: String = expected.c_escape() if typeof(expected) == TYPE_STRING else str(expected)
	var actual_text: String = actual.c_escape() if typeof(actual) == TYPE_STRING else str(actual)
	printerr("FAIL [%s]: %s\n  expected: %s\n  actual:   %s" % [
		_current_case, label, expected_text, actual_text
	])
	return false


func _expect_contains(actual: String, expected: String, label: String) -> bool:
	return _expect(actual.contains(expected), label + "; expected substring " + expected.c_escape() + " in " + actual.c_escape())


func _expect_sorted_keys(dictionary: Dictionary, expected: PackedStringArray, label: String) -> bool:
	var actual_keys: Array = dictionary.keys()
	actual_keys.sort()
	var expected_keys: Array = []
	for key in expected:
		expected_keys.append(key)
	expected_keys.sort()
	return _expect_equal(actual_keys, expected_keys, label)


func _create_temp_root() -> bool:
	_temp_parent = str(OS.get_temp_dir()).replace("\\", "/").simplify_path().trim_suffix("/")
	if not _expect(not _temp_parent.is_empty() and _temp_parent.is_absolute_path(), "OS temporary directory is absolute"):
		return false
	_temp_name = "git_source_control_integration_%d_%d" % [Time.get_ticks_usec(), OS.get_process_id()]
	_temp_root = _temp_parent.path_join(_temp_name).simplify_path()
	if not _expect(_valid_temp_root(_temp_root), "new temporary root passes cleanup validation"):
		return false
	if not _expect(not DirAccess.dir_exists_absolute(_temp_root) and not FileAccess.file_exists(_temp_root), "temporary fixture root is new"):
		return false
	if not _expect_equal(DirAccess.make_dir_recursive_absolute(_temp_root), OK, "create isolated temporary root"):
		return false
	_empty_hooks_path = _temp_root.path_join("_empty_git_hooks")
	return _ensure_dir(_empty_hooks_path, "fixture hooks directory")


func _valid_temp_root(path: String) -> bool:
	if path.is_empty() or _temp_parent.is_empty() or _temp_name.is_empty():
		return false
	var normalized: String = path.replace("\\", "/").simplify_path().trim_suffix("/")
	if normalized != path or normalized != _temp_parent.path_join(_temp_name):
		return false
	if not normalized.is_absolute_path() or normalized == _temp_parent:
		return false
	if not _temp_name.begins_with("git_source_control_integration_") or _temp_name.contains("/") or _temp_name.contains("\\") or _temp_name.contains(".."):
		return false
	if not normalized.begins_with(_temp_parent + "/") or not normalized.get_file().begins_with("git_source_control_integration_"):
		return false
	var parent: DirAccess = DirAccess.open(_temp_parent)
	if parent == null or parent.is_link(_temp_name):
		return false
	return true


func _cleanup_temp_root() -> void:
	if _temp_root.is_empty():
		return
	if not _expect(_valid_temp_root(_temp_root), "cleanup path still matches the deliberately created temporary root"):
		printerr("Refusing to remove invalid fixture path: " + _temp_root)
		return
	if not DirAccess.dir_exists_absolute(_temp_root):
		return
	var error: Error = _remove_validated_tree(_temp_root)
	_expect_equal(error, OK, "remove only the validated temporary fixture tree")
	_expect(not DirAccess.dir_exists_absolute(_temp_root), "temporary fixture tree no longer exists")


func _remove_validated_tree(path: String) -> Error:
	if path != _temp_root and not path.begins_with(_temp_root + "/"):
		return ERR_INVALID_PARAMETER
	var directory: DirAccess = DirAccess.open(path)
	if directory == null:
		var open_error: Error = DirAccess.get_open_error()
		printerr("Cleanup could not open " + path + ": " + error_string(open_error))
		return open_error
	directory.include_hidden = true
	var error: Error = directory.list_dir_begin()
	if error != OK:
		printerr("Cleanup could not list " + path + ": " + error_string(error))
		return error
	var entry: String = directory.get_next()
	while not entry.is_empty():
		if entry != "." and entry != "..":
			var child_path: String = path.path_join(entry).simplify_path()
			if not child_path.begins_with(_temp_root + "/"):
				directory.list_dir_end()
				return ERR_INVALID_PARAMETER
			if directory.is_link(entry):
				error = directory.remove(entry)
			elif DirAccess.dir_exists_absolute(child_path):
				error = _remove_validated_tree(child_path)
			else:
				if FileAccess.get_read_only_attribute(child_path):
					var attribute_error: Error = FileAccess.set_read_only_attribute(child_path, false)
					if attribute_error != OK:
						printerr("Cleanup could not clear read-only attribute on " + child_path + ": " + error_string(attribute_error))
						directory.list_dir_end()
						return attribute_error
				error = directory.remove(entry)
			if error != OK:
				directory.list_dir_end()
				printerr("Cleanup could not remove " + child_path + ": " + error_string(error) + " (" + str(error) + ")")
				return error
		entry = directory.get_next()
	directory.list_dir_end()
	var removal_error: Error = DirAccess.remove_absolute(path)
	if removal_error != OK:
		printerr("Cleanup could not remove directory " + path + ": " + error_string(removal_error) + " (" + str(removal_error) + ")")
	return removal_error


func _ensure_dir(path: String, label: String) -> bool:
	if DirAccess.dir_exists_absolute(path):
		return true
	return _expect_equal(DirAccess.make_dir_recursive_absolute(path), OK, label + ": create directory " + path)


func _write_text(path: String, text: String, label: String) -> bool:
	if not _ensure_dir(path.get_base_dir(), label):
		return false
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if not _expect(file != null, label + ": open file for writing " + path):
		return false
	var bytes: PackedByteArray = text.to_utf8_buffer()
	file.store_buffer(bytes)
	var written: int = file.get_position()
	var error: Error = file.get_error()
	file.close()
	if not _expect_equal(error, OK, label + ": write without a file error"):
		return false
	if not _expect_equal(written, bytes.size(), label + ": write every UTF-8 byte exactly"):
		return false
	return _expect(FileAccess.file_exists(path), label + ": fixture file exists")


func _read_text(path: String, label: String) -> String:
	if not _expect(FileAccess.file_exists(path), label + ": file exists when read"):
		return ""
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if not _expect(file != null, label + ": open fixture file for reading"):
		return ""
	var text: String = file.get_as_text()
	file.close()
	return text


func _git(repository_root: String, arguments: PackedStringArray, label: String = "") -> Dictionary:
	var command: PackedStringArray = PackedStringArray(["--no-optional-locks", "-c", "core.quotepath=false", "-C", repository_root])
	command.append_array(arguments)
	var output: Array = []
	var exit_code: int = OS.execute("git", command, output, true, false)
	var text: String = ""
	for part in output:
		text += str(part)
	var result: Dictionary = {
		"ok": exit_code == 0,
		"exit_code": exit_code,
		"text": text,
		"error": "" if exit_code == 0 else text.strip_edges(),
	}
	if not label.is_empty():
		_expect(exit_code == 0, label + ": git " + " ".join(arguments) + " (exit %d; %s)" % [exit_code, text.strip_edges()])
	return result


func _init_git_repository(path: String, label: String) -> bool:
	if not _ensure_dir(path, label):
		return false
	if not _git(path, PackedStringArray(["init", "-b", "main"]), label + ": init explicit main branch")["ok"]:
		return false
	for setting in PackedStringArray(["user.name", "user.email", "core.autocrlf", "core.safecrlf"]):
		var value: String = "Integration Test"
		match setting:
			"user.email":
				value = "integration@example.invalid"
			"core.autocrlf", "core.safecrlf":
				value = "false"
		if not _git(path, PackedStringArray(["config", "--local", setting, value]), label + ": local " + setting)["ok"]:
			return false
	return true


func _commit_staged(repository_root: String, message: String, label: String) -> bool:
	# Global Git configuration files are never written. These -c values override
	# global hook/signing settings, and identity/EOL settings are local to each repo.
	return bool(_git(repository_root, PackedStringArray([
		"-c", "core.hooksPath=" + _empty_hooks_path,
		"-c", "commit.gpgSign=false",
		"commit", "--quiet", "--no-verify", "--no-gpg-sign", "-m", message,
	]), label)["ok"])


func _add_and_commit(repository_root: String, message: String, label: String) -> bool:
	if not _git(repository_root, PackedStringArray(["add", "--all"]), label + ": stage fixture files")["ok"]:
		return false
	return _commit_staged(repository_root, message, label + ": commit fixture files")


func _repository_settings(project_root: String, baseline_mode: String = "index", ignored: bool = false, binary: String = "git") -> Dictionary:
	return {
		"project_root": project_root,
		"git_binary": binary,
		"baseline": baseline_mode,
		"include_ignored": ignored,
		"show_untracked": true,
		"poll_interval": POLL_INTERVAL_SECONDS,
	}


func _make_repository(project_root: String, baseline_mode: String = "index", ignored: bool = false, binary: String = "git") -> RefCounted:
	var repository: RefCounted = GitRepository.new()
	_repositories.append(repository)
	var instance_id: int = repository.get_instance_id()
	var responses: Dictionary = {}
	var events: Array[Dictionary] = []
	_repository_states[instance_id] = {
		"snapshot": {},
		"refresh_count": 0,
		"baseline_responses": responses,
		"baseline_events": events,
		"next_request_id": 0,
	}
	repository.refreshed.connect(_on_repository_refreshed.bind(instance_id))
	repository.baseline_ready.connect(_on_baseline_ready.bind(instance_id))
	repository.start(_repository_settings(project_root, baseline_mode, ignored, binary))
	return repository


func _repository_state(repository: RefCounted) -> Dictionary:
	var state: Dictionary = _repository_states.get(repository.get_instance_id(), {})
	return state


func _snapshot(repository: RefCounted) -> Dictionary:
	var state: Dictionary = _repository_state(repository)
	var snapshot: Dictionary = state["snapshot"]
	return snapshot


func _refresh_count(repository: RefCounted) -> int:
	return int(_repository_state(repository)["refresh_count"])


func _on_repository_refreshed(snapshot: Dictionary, repository_id: int) -> void:
	var state: Dictionary = _repository_states[repository_id]
	state["snapshot"] = snapshot.duplicate(true)
	state["refresh_count"] = int(state["refresh_count"]) + 1


func _on_baseline_ready(path: String, request_id: int, result: Dictionary, repository_id: int) -> void:
	var state: Dictionary = _repository_states[repository_id]
	var responses: Dictionary = state["baseline_responses"]
	var response: Dictionary = {"path": path, "result": result.duplicate(true)}
	responses[request_id] = response
	var events: Array[Dictionary] = state["baseline_events"]
	events.append(response)


func _baseline_response(repository: RefCounted, request_id: int) -> Dictionary:
	var state: Dictionary = _repository_state(repository)
	var responses: Dictionary = state["baseline_responses"]
	var response: Dictionary = responses.get(request_id, {})
	return response


func _baseline_event_count(repository: RefCounted) -> int:
	var events: Array[Dictionary] = _repository_state(repository)["baseline_events"]
	return events.size()


func _request_baseline_id(repository: RefCounted, path: String) -> int:
	var state: Dictionary = _repository_state(repository)
	var request_id: int = int(state["next_request_id"]) + 1
	state["next_request_id"] = request_id
	repository.request_baseline(path, request_id)
	return request_id


func _pump() -> void:
	# This is the ONLY place GitRepository.poll() and GitRunner.poll() are called.
	# Awaits below yield to the main SceneTree loop, never to a worker thread.
	for repository in _repositories:
		if repository != null:
			repository.poll()
	for runner in _runners:
		if runner != null:
			runner.poll()


func _wait_for_snapshot(repository: RefCounted, predicate: Callable, label: String, after_refresh_count: int = -1) -> Dictionary:
	var deadline: int = Time.get_ticks_msec() + WAIT_TIMEOUT_MS
	while Time.get_ticks_msec() <= deadline:
		_pump()
		var snapshot: Dictionary = _snapshot(repository)
		var fresh: bool = after_refresh_count < 0 or _refresh_count(repository) > after_refresh_count
		if fresh and bool(predicate.call(snapshot)):
			return snapshot
		await process_frame
	_expect(false, label + ": timed out after %d ms; snapshot=%s" % [WAIT_TIMEOUT_MS, str(_snapshot(repository))])
	return {}


func _wait_ready(repository: RefCounted, label: String, after_refresh_count: int = -1) -> Dictionary:
	return await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and str(value.get("state", "")) == "ready" and not str(value.get("branch", "")).is_empty()
	, label, after_refresh_count)


func _wait_for_index_fingerprint(repository: RefCounted, label: String, after_refresh_count: int = -1) -> Dictionary:
	return await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and bool(repository.get("_index_fingerprint_initialized")) and int(repository.get("_index_job")) == -1
	, label, after_refresh_count)


func _await_baseline_id(repository: RefCounted, request_id: int, path: String, label: String) -> Dictionary:
	var deadline: int = Time.get_ticks_msec() + WAIT_TIMEOUT_MS
	while Time.get_ticks_msec() <= deadline:
		_pump()
		var response: Dictionary = _baseline_response(repository, request_id)
		if not response.is_empty():
			if not _expect_equal(response.get("path"), path, label + ": response resource path"):
				return {}
			var result: Dictionary = response["result"]
			return result
		await process_frame
	_expect(false, label + ": baseline timed out after %d ms" % WAIT_TIMEOUT_MS)
	return {}


func _await_baseline(repository: RefCounted, path: String, label: String) -> Dictionary:
	var request_id: int = _request_baseline_id(repository, path)
	return await _await_baseline_id(repository, request_id, path, label)


func _expect_ready_snapshot(snapshot: Dictionary, project_root: String, prefix: String, label: String) -> bool:
	var failures_before: int = _failures
	_expect_equal(snapshot.get("available"), true, label + ": available")
	_expect_equal(snapshot.get("state"), "ready", label + ": ready state")
	_expect_equal(snapshot.get("error"), "", label + ": no repository error")
	_expect_equal(snapshot.get("repository_root"), project_root.replace("\\", "/").simplify_path().trim_suffix("/"), label + ": repository root")
	_expect_equal(snapshot.get("project_prefix"), prefix, label + ": project prefix")
	_expect_equal(snapshot.get("detached"), false, label + ": attached HEAD")
	_expect_equal(snapshot.get("baseline_generation") is int, true, label + ": integer baseline generation")
	return _failures == failures_before


func _expect_baseline_result(result: Dictionary, expected_text: String, expected_new: bool, expected_mode: String, label: String) -> bool:
	var failures_before: int = _failures
	_expect_equal(result.get("available"), true, label + ": baseline available")
	_expect_equal(result.get("text"), expected_text, label + ": exact baseline text")
	_expect_equal(result.get("is_new"), expected_new, label + ": is_new")
	_expect_equal(result.get("error"), "", label + ": no baseline error")
	_expect_equal(result.get("baseline"), expected_mode, label + ": baseline mode")
	return _failures == failures_before


func _request_and_expect_baseline(repository: RefCounted, path: String, expected_text: String, expected_mode: String, label: String, expected_new: bool = false) -> bool:
	var result: Dictionary = await _await_baseline(repository, path, label)
	return _expect_baseline_result(result, expected_text, expected_new, expected_mode, label)


func _expect_unavailable_baseline(result: Dictionary, label: String) -> bool:
	var failures_before: int = _failures
	_expect_equal(result.get("available"), false, label + ": unavailable")
	_expect_equal(result.get("text"), "", label + ": no exposed text")
	_expect_equal(result.get("is_new"), false, label + ": not a new-file baseline")
	_expect(not str(result.get("error", "")).is_empty(), label + ": explanatory error")
	return _failures == failures_before


func _expect_file_status(snapshot: Dictionary, path: String, index_code: String, worktree_code: String, orig_path: String, label: String) -> bool:
	var files: Dictionary = snapshot.get("files", {})
	if not _expect(files.has(path), label + ": status entry exists for " + path):
		return false
	var entry: Dictionary = files[path]
	var failures_before: int = _failures
	_expect_equal(entry.get("path"), path, label + ": resource path")
	_expect_equal(entry.get("index_code"), index_code, label + ": index code")
	_expect_equal(entry.get("worktree_code"), worktree_code, label + ": worktree code")
	_expect_equal(entry.get("orig_path"), orig_path, label + ": original resource path")
	return _failures == failures_before


func _make_runner(binary: String = "git") -> RefCounted:
	var runner: RefCounted = GitRunner.new()
	_runners.append(runner)
	var instance_id: int = runner.get_instance_id()
	var responses: Dictionary = {}
	var events: Array[Dictionary] = []
	_runner_states[instance_id] = {"responses": responses, "events": events}
	runner.completed.connect(_on_runner_completed.bind(instance_id))
	runner.start(binary)
	_expect_equal(runner.get("_running"), true, "runner started")
	return runner


func _on_runner_completed(job_id: int, result: Dictionary, runner_id: int) -> void:
	var state: Dictionary = _runner_states[runner_id]
	var responses: Dictionary = state["responses"]
	responses[job_id] = result.duplicate(true)
	var events: Array[Dictionary] = state["events"]
	events.append({"job_id": job_id, "result": result.duplicate(true)})


func _runner_response(runner: RefCounted, job_id: int) -> Dictionary:
	var state: Dictionary = _runner_states[runner.get_instance_id()]
	var responses: Dictionary = state["responses"]
	var result: Dictionary = responses.get(job_id, {})
	return result


func _runner_event_count(runner: RefCounted) -> int:
	var state: Dictionary = _runner_states[runner.get_instance_id()]
	var events: Array[Dictionary] = state["events"]
	return events.size()


func _submit_runner(runner: RefCounted, arguments: PackedStringArray, label: String) -> int:
	var job_id: int = runner.submit(arguments)
	_expect(job_id > 0, label + ": accepted by runner")
	return job_id


func _await_runner_job(runner: RefCounted, job_id: int, label: String) -> Dictionary:
	var deadline: int = Time.get_ticks_msec() + WAIT_TIMEOUT_MS
	while Time.get_ticks_msec() <= deadline:
		_pump()
		var result: Dictionary = _runner_response(runner, job_id)
		if not result.is_empty():
			return result
		await process_frame
	_expect(false, label + ": runner result timed out after %d ms" % WAIT_TIMEOUT_MS)
	return {}


func _expect_runner_text(result: Dictionary, expected_text: String, label: String) -> bool:
	var failures_before: int = _failures
	_expect_equal(result.get("ok"), true, label + ": command succeeded")
	_expect_equal(result.get("exit_code"), 0, label + ": exit code")
	_expect_equal(result.get("text"), expected_text, label + ": exact output including trailing characters")
	_expect_equal(result.get("error"), "", label + ": no error")
	return _failures == failures_before


func _shutdown_all() -> void:
	for repository in _repositories:
		if repository != null:
			repository.shutdown()
	for runner in _runners:
		if runner != null:
			runner.shutdown()


func _test_runner_outputs_and_queued_shutdown() -> bool:
	var root: String = _temp_root.path_join("runner output repository")
	if not _init_git_repository(root, "runner output repository"):
		return false
	var tracked_text: String = "first line\nsecond line\n"
	if not _write_text(root.path_join("tracked.txt"), tracked_text, "runner tracked fixture"):
		return false
	if not _add_and_commit(root, "runner baseline", "runner baseline"):
		return false
	var unicode_file: String = "NUL café 子.txt"
	if not _write_text(root.path_join(unicode_file), "untracked\n", "runner Unicode fixture"):
		return false
	if not _write_text(root.path_join("tracked.txt"), "changed line\n", "runner modified fixture"):
		return false

	var runner: RefCounted = _make_runner()
	var blob_job: int = _submit_runner(runner, PackedStringArray(["-C", root, "cat-file", "blob", ":0:tracked.txt"]), "runner exact blob job")
	if not _expect(blob_job > 0, "runner output test has a job id"):
		return false
	# Deliberately await frames WITHOUT polling. A completed OS process must not
	# cause the worker itself to emit completed on the background thread.
	for frame in range(3):
		await process_frame
	if not _expect(_runner_response(runner, blob_job).is_empty(), "runner does not deliver a result before main-thread poll"):
		return false
	var blob_result: Dictionary = await _await_runner_job(runner, blob_job, "runner exact blob")
	if not _expect_runner_text(blob_result, tracked_text, "runner preserves final LF"):
		return false

	var status_arguments: PackedStringArray = PackedStringArray([
		"-C", root, "status", "--porcelain=v1", "-z", "--branch", "--untracked-files=all", "--ignored=matching",
	])
	var status_job: int = _submit_runner(runner, status_arguments, "runner NUL porcelain job")
	var status_result: Dictionary = await _await_runner_job(runner, status_job, "runner actual NUL porcelain")
	if not _expect(bool(status_result.get("ok", false)), "actual porcelain command succeeds"):
		return false
	var raw_status: String = str(status_result.get("text", ""))
	if not _expect(raw_status.ends_with(_nul), "actual Git porcelain retains its trailing NUL; text=" + raw_status.c_escape() + "; length=" + str(raw_status.length()) + "; NUL count=" + str(raw_status.count(_nul))):
		return false
	_expect_contains(raw_status, "## main" + _nul, "actual porcelain includes NUL-terminated branch")
	_expect_contains(raw_status, "?? " + unicode_file + _nul, "actual porcelain preserves Unicode and NUL record boundary")
	var parsed: Dictionary = GitStatus.parse_porcelain(raw_status)
	if not _expect_equal(parsed.get("error"), "", "actual Git NUL output parses without error"):
		return false
	_expect_equal(parsed.get("branch"), "main", "actual Git NUL output branch")
	_expect_equal(parsed.get("changed_count"), 2, "actual Git NUL output changed count")
	var parsed_files: Dictionary = parsed.get("files", {})
	_expect(parsed_files.has(unicode_file) and parsed_files.has("tracked.txt"), "actual Git NUL output retains both files")
	if parsed_files.has(unicode_file):
		var unicode_status: Dictionary = parsed_files[unicode_file]
		_expect_equal(unicode_status.get("untracked"), true, "actual NUL Unicode status is untracked")

	var failed_job: int = _submit_runner(runner, PackedStringArray(["-C", root, "cat-file", "blob", ":0:missing.txt"]), "runner missing object job")
	var failed_result: Dictionary = await _await_runner_job(runner, failed_job, "runner failed command")
	_expect_equal(failed_result.get("ok"), false, "failed Git command returns ok=false")
	_expect(int(failed_result.get("exit_code", 0)) != 0, "failed Git command returns a real nonzero exit code")
	_expect(not str(failed_result.get("error", "")).is_empty(), "failed Git command has an error")

	var queued_runner: RefCounted = _make_runner()
	var events_before: int = _runner_event_count(queued_runner)
	for index in range(12):
		_submit_runner(queued_runner, PackedStringArray(["-C", root, "cat-file", "blob", ":0:tracked.txt"]), "queued runner job %d" % index)
	# The first command may already be executing; later commands remain queued.
	# Shutdown must wait for any in-flight process and discard the queue safely.
	queued_runner.shutdown()
	_expect_equal(queued_runner.get("_running"), false, "queued runner stops")
	_expect_equal(queued_runner.get("_thread"), null, "queued runner Thread was joined and released")
	_expect_equal(_runner_event_count(queued_runner), events_before, "shutdown does not deliver pending runner signals")
	_expect_equal(queued_runner.submit(PackedStringArray(["--version"])), -1, "stopped runner rejects new work")
	await process_frame
	queued_runner.shutdown()
	return _failures == 0


func _test_clean_repository_and_async_baseline() -> bool:
	var root: String = _temp_root.path_join("clean repository")
	if not _init_git_repository(root, "clean repository"):
		return false
	var text: String = "baseline first line\nbaseline second line\n"
	if not _write_text(root.path_join("tracked.txt"), text, "clean repository tracked file"):
		return false
	if not _add_and_commit(root, "clean baseline", "clean repository baseline"):
		return false
	var repository: RefCounted = _make_repository(root)
	if not _expect(_snapshot(repository).is_empty(), "discovery is queued rather than executed in start"):
		return false
	var snapshot: Dictionary = await _wait_ready(repository, "clean repository discovery and status")
	if not _expect_ready_snapshot(snapshot, root, "", "clean repository"):
		return false
	_expect_equal(snapshot.get("branch"), "main", "clean repository explicit branch")
	_expect_equal(snapshot.get("upstream"), "", "clean repository has no upstream")
	_expect_equal(snapshot.get("ahead"), 0, "clean repository ahead count")
	_expect_equal(snapshot.get("behind"), 0, "clean repository behind count")
	_expect_equal(snapshot.get("unborn"), false, "clean repository has a commit")
	_expect_equal(snapshot.get("changed_count"), 0, "clean repository changed count")
	_expect_equal(snapshot.get("files"), {}, "clean repository has no file statuses")
	_expect_equal(snapshot.get("directories"), {}, "clean repository has no directory statuses")
	_expect_equal(snapshot.get("baseline"), "index", "clean repository default baseline")

	var before_request: int = _baseline_event_count(repository)
	var request_id: int = _request_baseline_id(repository, "res://tracked.txt")
	if not _expect(_baseline_response(repository, request_id).is_empty(), "tracked baseline is asynchronous"):
		return false
	var result: Dictionary = await _await_baseline_id(repository, request_id, "res://tracked.txt", "clean tracked baseline")
	if not _expect_baseline_result(result, text, false, "index", "clean tracked baseline"):
		return false
	_expect_equal(_baseline_event_count(repository), before_request + 1, "tracked baseline emits once")
	var cached_id: int = _request_baseline_id(repository, "res://tracked.txt")
	var cached_response: Dictionary = _baseline_response(repository, cached_id)
	if not _expect(not cached_response.is_empty(), "same-generation tracked baseline is cached"):
		return false
	var cached_result: Dictionary = cached_response["result"]
	_expect_baseline_result(cached_result, text, false, "index", "cached tracked baseline")

	var detached_snapshot: Dictionary = repository.get_snapshot()
	detached_snapshot["files"]["res://fake.txt"] = {"untracked": true}
	_expect_equal(repository.get_snapshot().get("files"), {}, "get_snapshot returns an independent deep copy")
	return _failures == 0


func _test_no_repository() -> bool:
	var root: String = _temp_root.path_join("not a repository")
	if not _ensure_dir(root, "no-repository project"):
		return false
	var discovery: Dictionary = _git(root, PackedStringArray(["rev-parse", "--show-toplevel"]))
	if not _expect(not bool(discovery.get("ok", false)), "fixture is genuinely outside a Git repository"):
		return false
	var repository: RefCounted = _make_repository(root)
	var snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return not value.is_empty() and str(value.get("state", "")) == "no_repository"
	, "no-repository discovery")
	if snapshot.is_empty():
		return false
	if not _expect_equal(snapshot.get("available"), false, "no-repository project unavailable"):
		return false
	_expect_equal(snapshot.get("error"), "This project is not inside a Git repository.", "no-repository error is explicit")
	_expect_equal(snapshot.get("files"), {}, "no-repository file statuses empty")
	_expect_equal(snapshot.get("directories"), {}, "no-repository directory statuses empty")
	var generation: int = int(snapshot.get("baseline_generation", 0))
	for frame in range(3):
		_pump()
		await process_frame
	_expect_equal(int(repository.get_snapshot().get("baseline_generation", 0)), generation, "unavailable project remains stable while polling")
	var baseline: Dictionary = await _await_baseline(repository, "res://anything.txt", "no-repository baseline")
	_expect_unavailable_baseline(baseline, "no-repository baseline")
	var invalid_path: Dictionary = await _await_baseline(repository, root.path_join("outside.txt"), "outside resource path")
	_expect_unavailable_baseline(invalid_path, "absolute path is not a project resource")
	return _failures == 0


func _test_nested_project_scope() -> bool:
	var root: String = _temp_root.path_join("nested repository")
	if not _init_git_repository(root, "nested repository"):
		return false
	var project: String = root.path_join("projects/game client")
	var scene_file: String = project.path_join("assets/scenes/main.txt")
	var scene_text: String = "nested index baseline\n"
	if not _write_text(scene_file, scene_text, "nested scene fixture"):
		return false
	if not _write_text(root.path_join("README.txt"), "repository root\n", "nested root fixture"):
		return false
	if not _write_text(root.path_join("projects/sibling.txt"), "sibling baseline\n", "nested sibling fixture"):
		return false
	if not _add_and_commit(root, "nested baseline", "nested repository commit"):
		return false
	if not _write_text(scene_file, "nested working change\n", "nested modified scene"):
		return false
	if not _write_text(project.path_join("assets/new.txt"), "nested untracked\n", "nested untracked file"):
		return false
	if not _write_text(root.path_join("projects/sibling.txt"), "sibling working change\n", "nested modified sibling"):
		return false
	if not _write_text(root.path_join("outside-new.txt"), "root untracked\n", "nested outside untracked"):
		return false

	var repository: RefCounted = _make_repository(project)
	var snapshot: Dictionary = await _wait_ready(repository, "nested project discovery")
	if not _expect_ready_snapshot(snapshot, root, "projects/game client/", "nested project"):
		return false
	_expect_equal(snapshot.get("branch"), "main", "nested project branch")
	if not _expect_sorted_keys(snapshot.get("files", {}), PackedStringArray([
		"res://assets/scenes/main.txt", "res://assets/new.txt",
	]), "nested project includes only project resources"):
		return false
	if not _expect_sorted_keys(snapshot.get("directories", {}), PackedStringArray([
		"res://", "res://assets", "res://assets/scenes",
	]), "nested project directory resource paths are scoped"):
		return false
	_expect_equal(snapshot.get("changed_count"), 2, "nested changed_count excludes repository siblings and root files")
	if not _expect_file_status(snapshot, "res://assets/scenes/main.txt", " ", "M", "", "nested modified file"):
		return false
	var files: Dictionary = snapshot["files"]
	var scene_status: Dictionary = files["res://assets/scenes/main.txt"]
	_expect_equal(scene_status.get("repo_path"), "projects/game client/assets/scenes/main.txt", "nested file retains correct repository-relative path")
	_expect_file_status(snapshot, "res://assets/new.txt", "?", "?", "", "nested untracked file")
	var directories: Dictionary = snapshot["directories"]
	var project_directory: Dictionary = directories["res://"]
	_expect_equal(project_directory.get("count"), 2, "nested project root directory count")
	_expect(not project_directory["file_statuses"].has("res://../sibling.txt"), "nested root directory excludes sibling tooltip status")
	_expect(not project_directory["file_statuses"].has("res://README.txt"), "nested root directory excludes repository root file")
	_expect_equal(directories["res://assets"].get("count"), 2, "nested assets directory includes descendant untracked file")
	_expect_equal(directories["res://assets/scenes"].get("count"), 1, "nested scenes directory count")

	var baseline: Dictionary = await _await_baseline(repository, "res://assets/scenes/main.txt", "nested index baseline")
	if not _expect_baseline_result(baseline, scene_text, false, "index", "nested index baseline"):
		return false
	var sibling_baseline: Dictionary = await _await_baseline(repository, "res://../sibling.txt", "nested baseline path traversal")
	_expect_unavailable_baseline(sibling_baseline, "nested project cannot read a sibling baseline through a res:// parent path")
	var deeper_sibling_baseline: Dictionary = await _await_baseline(repository, "res://assets/../../sibling.txt", "nested deep baseline path traversal")
	_expect_unavailable_baseline(deeper_sibling_baseline, "nested project cannot escape through internal parent components")

	# An untracked sibling-only refresh must not invalidate project baselines or
	# advance the project's count/signature. This uses real Git status output.
	var generation: int = int(snapshot.get("baseline_generation", 0))
	var refresh_count: int = _refresh_count(repository)
	if not _write_text(root.path_join("projects/sibling-new.txt"), "another sibling\n", "nested sibling-only change"):
		return false
	repository.request_refresh(false)
	var refreshed: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and value.get("files", {}).has("res://assets/scenes/main.txt")
	, "nested sibling-only status refresh", refresh_count)
	if not refreshed.is_empty():
		_expect_equal(refreshed.get("changed_count"), 2, "nested sibling-only change does not increase project count")
		_expect_equal(int(refreshed.get("baseline_generation", 0)), generation, "nested sibling-only change does not invalidate project baselines")
	return _failures == 0


func _test_nested_scoped_index_fingerprint() -> bool:
	var root: String = _temp_root.path_join("nested index fingerprint repository")
	if not _init_git_repository(root, "nested index fingerprint repository"):
		return false
	var project: String = root.path_join("projects/client")
	var index_file: String = project.path_join("index.txt")
	var sibling_file: String = root.path_join("projects/sibling.txt")
	var head_text: String = "head zero\n"
	var first_index_text: String = "index one\n"
	var second_index_text: String = "index two\n"
	var working_text: String = "working one\n"
	if not _write_text(index_file, head_text, "nested index HEAD fixture"):
		return false
	if not _write_text(sibling_file, "sibling zero\n", "nested index sibling fixture"):
		return false
	if not _add_and_commit(root, "nested scoped index baseline", "nested scoped index initial commit"):
		return false
	if not _write_text(index_file, first_index_text, "nested first index content"):
		return false
	if not _git(root, PackedStringArray(["add", "projects/client/index.txt"]), "nested index fingerprint: stage first project content")["ok"]:
		return false
	if not _write_text(index_file, working_text, "nested working content"):
		return false
	if not _write_text(sibling_file, "sibling working\n", "nested sibling working content"):
		return false

	var repository: RefCounted = _make_repository(project, "index")
	var snapshot: Dictionary = await _wait_for_index_fingerprint(repository, "nested scoped index fingerprint initialization")
	if snapshot.is_empty() or not _expect_file_status(snapshot, "res://index.txt", "M", "M", "", "nested index fingerprint starts with MM"):
		return false
	_expect_equal(snapshot.get("project_prefix"), "projects/client/", "nested index fingerprint project prefix")
	_expect_equal(snapshot.get("changed_count"), 1, "nested index fingerprint excludes sibling status")
	if not await _request_and_expect_baseline(repository, "res://index.txt", first_index_text, "index", "nested first exact index baseline"):
		return false

	var generation: int = int(repository.get_snapshot().get("baseline_generation", 0))
	var refresh_count: int = _refresh_count(repository)
	if not _write_text(sibling_file, "sibling replacement\n", "nested sibling staged replacement"):
		return false
	if not _git(root, PackedStringArray(["add", "projects/sibling.txt"]), "nested index fingerprint: stage only sibling")["ok"]:
		return false
	repository.request_refresh(false)
	var sibling_refreshed: Dictionary = await _wait_for_index_fingerprint(repository, "nested sibling staging fingerprint", refresh_count)
	if sibling_refreshed.is_empty():
		return false
	_expect_equal(int(sibling_refreshed.get("baseline_generation", 0)), generation, "staging a sibling does not invalidate nested project baselines")
	_expect_equal(sibling_refreshed.get("changed_count"), 1, "staging a sibling does not change nested project count")

	refresh_count = _refresh_count(repository)
	if not _write_text(index_file, second_index_text, "nested second same-size index content"):
		return false
	if not _git(root, PackedStringArray(["add", "projects/client/index.txt"]), "nested index fingerprint: stage same-size project replacement")["ok"]:
		return false
	if not _write_text(index_file, working_text, "restore nested working content"):
		return false
	repository.request_refresh(false)
	var project_refreshed: Dictionary = await _wait_for_index_fingerprint(repository, "nested project same-size index fingerprint", refresh_count)
	if project_refreshed.is_empty():
		return false
	_expect_file_status(project_refreshed, "res://index.txt", "M", "M", "", "nested same-size index replacement retains MM")
	_expect_equal(int(project_refreshed.get("baseline_generation", 0)), generation + 1, "nested same-size project index change invalidates exactly once")
	_expect_equal(project_refreshed.get("changed_count"), 1, "nested same-size index replacement project count")
	return await _request_and_expect_baseline(repository, "res://index.txt", second_index_text, "index", "nested scoped fingerprint returns second exact index blob")


func _test_spaces_and_unicode() -> bool:
	var root: String = _temp_root.path_join("spaces and café 子")
	if not _init_git_repository(root, "spaces and Unicode repository"):
		return false
	var relative: String = "folder with spaces/café 子 😀.txt"
	var file_path: String = root.path_join(relative)
	var baseline_text: String = "hello café\n子\n"
	if not _write_text(file_path, baseline_text, "spaces Unicode tracked fixture"):
		return false
	if not _add_and_commit(root, "Unicode path baseline", "spaces Unicode commit"):
		return false
	var working_text: String = "updated café\n子"
	var untracked_relative: String = "new 😀 file.txt"
	if not _write_text(file_path, working_text, "spaces Unicode modified fixture"):
		return false
	if not _write_text(root.path_join(untracked_relative), "new Unicode file\n", "spaces Unicode untracked fixture"):
		return false

	var repository: RefCounted = _make_repository(root)
	var snapshot: Dictionary = await _wait_ready(repository, "spaces Unicode discovery")
	if not _expect_ready_snapshot(snapshot, root, "", "spaces Unicode repository"):
		return false
	_expect_equal(snapshot.get("branch"), "main", "spaces Unicode repository branch")
	if not _expect_sorted_keys(snapshot.get("files", {}), PackedStringArray([
		"res://" + relative, "res://" + untracked_relative,
	]), "spaces Unicode file resource keys remain exact"):
		return false
	if not _expect_sorted_keys(snapshot.get("directories", {}), PackedStringArray([
		"res://", "res://folder with spaces",
	]), "spaces Unicode directory keys remain exact"):
		return false
	_expect_file_status(snapshot, "res://" + relative, " ", "M", "", "spaces Unicode modified file")
	var exact_baseline: Dictionary = await _await_baseline(repository, "res://" + relative, "spaces Unicode baseline")
	if not _expect_baseline_result(exact_baseline, baseline_text, false, "index", "spaces Unicode exact baseline"):
		return false
	_expect_equal(_read_text(file_path, "spaces Unicode working file"), working_text, "Unicode working file retains no final newline")
	return _failures == 0


func _test_untracked_baseline() -> bool:
	var root: String = _temp_root.path_join("untracked baseline repository")
	if not _init_git_repository(root, "untracked baseline repository"):
		return false
	if not _write_text(root.path_join("seed.txt"), "seed\n", "untracked baseline seed"):
		return false
	if not _add_and_commit(root, "seed", "untracked baseline seed commit"):
		return false
	var new_path: String = "res://new file.txt"
	if not _write_text(root.path_join("new file.txt"), "not in index\n", "untracked new file"):
		return false
	var repository: RefCounted = _make_repository(root)
	var snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and value.get("files", {}).has("res://new file.txt")
	, "untracked file status")
	if snapshot.is_empty() or not _expect_file_status(snapshot, new_path, "?", "?", "", "untracked new file"):
		return false
	var result: Dictionary = await _await_baseline(repository, new_path, "untracked empty index baseline")
	if not _expect_baseline_result(result, "", true, "index", "untracked empty index baseline"):
		return false
	var refresh_count: int = _refresh_count(repository)
	repository.configure(_repository_settings(root, "head"))
	var refreshed: Dictionary = await _wait_ready(repository, "untracked HEAD configuration", refresh_count)
	if refreshed.is_empty():
		return false
	_expect_equal(refreshed.get("baseline"), "head", "untracked configure selects HEAD")
	return await _request_and_expect_baseline(repository, new_path, "", "head", "untracked empty HEAD baseline", true)


func _test_tracked_baseline_line_endings() -> bool:
	var root: String = _temp_root.path_join("tracked line endings repository")
	if not _init_git_repository(root, "tracked line endings repository"):
		return false
	var lf_text: String = "alpha\nbeta\n"
	var crlf_text: String = "first\r\nsecond\r\n"
	var no_final_text: String = "last line"
	if not _write_text(root.path_join("lf.txt"), lf_text, "LF baseline fixture"):
		return false
	if not _write_text(root.path_join("crlf.txt"), crlf_text, "CRLF baseline fixture"):
		return false
	if not _write_text(root.path_join("no-final.txt"), no_final_text, "no-final-LF baseline fixture"):
		return false
	if not _add_and_commit(root, "exact line endings", "line endings commit"):
		return false
	var changed_lf: String = "alpha\nBETA"
	var changed_crlf: String = "first\r\nSECOND"
	var changed_no_final: String = "LAST LINE\n"
	if not _write_text(root.path_join("lf.txt"), changed_lf, "LF working change"):
		return false
	if not _write_text(root.path_join("crlf.txt"), changed_crlf, "CRLF working change"):
		return false
	if not _write_text(root.path_join("no-final.txt"), changed_no_final, "no-final-LF working change"):
		return false
	var repository: RefCounted = _make_repository(root)
	var snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and value.get("files", {}).size() == 3
	, "three modified tracked files")
	if snapshot.is_empty():
		return false
	for path in PackedStringArray(["res://lf.txt", "res://crlf.txt", "res://no-final.txt"]):
		_expect_file_status(snapshot, path, " ", "M", "", "modified tracked " + path)
	if not await _request_and_expect_baseline(repository, "res://lf.txt", lf_text, "index", "exact LF index baseline"):
		return false
	if not await _request_and_expect_baseline(repository, "res://crlf.txt", crlf_text, "index", "exact CRLF index baseline"):
		return false
	if not await _request_and_expect_baseline(repository, "res://no-final.txt", no_final_text, "index", "exact no-final-LF index baseline"):
		return false
	_expect_equal(_read_text(root.path_join("lf.txt"), "LF disk text"), changed_lf, "LF working change has no final LF")
	_expect_equal(_read_text(root.path_join("crlf.txt"), "CRLF disk text"), changed_crlf, "CRLF working change has exact line endings")
	_expect_equal(_read_text(root.path_join("no-final.txt"), "no-final disk text"), changed_no_final, "previously unterminated working file gained final LF")

	var generation: int = int(repository.get_snapshot().get("baseline_generation", 0))
	var refresh_count: int = _refresh_count(repository)
	repository.request_refresh(true)
	var refreshed: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and int(value.get("baseline_generation", 0)) > generation
	, "forced refresh invalidates tracked baseline cache", refresh_count)
	if refreshed.is_empty():
		return false
	return await _request_and_expect_baseline(repository, "res://crlf.txt", crlf_text, "index", "forced refresh rereads exact CRLF index baseline")


func _test_staged_index_and_head_baselines() -> bool:
	var root: String = _temp_root.path_join("index and HEAD repository")
	if not _init_git_repository(root, "index and HEAD repository"):
		return false
	var head_text: String = "HEAD baseline\n"
	var index_text: String = "index baseline\n"
	var working_text: String = "working content\n"
	var added_text: String = "added in index\n"
	if not _write_text(root.path_join("modes.txt"), head_text, "modes HEAD fixture"):
		return false
	if not _write_text(root.path_join("added staged.txt"), "not committed yet\n", "initial untracked addition fixture"):
		return false
	if not _git(root, PackedStringArray(["add", "modes.txt"]), "index HEAD test: stage tracked file")["ok"]:
		return false
	if not _commit_staged(root, "HEAD baseline", "index HEAD test initial commit"):
		return false
	if not _write_text(root.path_join("modes.txt"), index_text, "modes index fixture"):
		return false
	if not _git(root, PackedStringArray(["add", "modes.txt"]), "index HEAD test: stage modified modes file")["ok"]:
		return false
	if not _write_text(root.path_join("modes.txt"), working_text, "modes working fixture"):
		return false
	if not _write_text(root.path_join("added staged.txt"), added_text, "staged addition content"):
		return false
	if not _git(root, PackedStringArray(["add", "added staged.txt"]), "index HEAD test: stage new file")["ok"]:
		return false

	var repository: RefCounted = _make_repository(root, "index")
	var snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and value.get("files", {}).size() == 2
	, "index/HEAD status")
	if snapshot.is_empty():
		return false
	_expect_file_status(snapshot, "res://modes.txt", "M", "M", "", "staged and unstaged tracked modification")
	_expect_file_status(snapshot, "res://added staged.txt", "A", " ", "", "new staged file")
	if not await _request_and_expect_baseline(repository, "res://modes.txt", index_text, "index", "modified file uses exact index blob"):
		return false
	if not await _request_and_expect_baseline(repository, "res://added staged.txt", added_text, "index", "new staged file has index content"):
		return false

	var generation: int = int(snapshot.get("baseline_generation", 0))
	var refresh_count: int = _refresh_count(repository)
	repository.configure(_repository_settings(root, "head"))
	var head_snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and str(value.get("baseline", "")) == "head"
	, "HEAD baseline configure refresh", refresh_count)
	if head_snapshot.is_empty():
		return false
	_expect(int(head_snapshot.get("baseline_generation", 0)) > generation, "configure baseline change increments generation")
	if not await _request_and_expect_baseline(repository, "res://modes.txt", head_text, "head", "modified file uses exact HEAD blob instead of index"):
		return false
	if not await _request_and_expect_baseline(repository, "res://added staged.txt", "", "head", "staged addition has empty HEAD baseline", true):
		return false
	_expect_equal(_read_text(root.path_join("modes.txt"), "mixed working file"), working_text, "working content differs from both Git baselines")
	return _failures == 0


func _test_unborn_branch() -> bool:
	var root: String = _temp_root.path_join("unborn repository")
	if not _init_git_repository(root, "unborn repository"):
		return false
	var staged_text: String = "first staged content\n"
	if not _write_text(root.path_join("first staged.txt"), staged_text, "unborn staged fixture"):
		return false
	if not _write_text(root.path_join("first untracked.txt"), "first untracked\n", "unborn untracked fixture"):
		return false
	if not _git(root, PackedStringArray(["add", "first staged.txt"]), "unborn test: stage first file")["ok"]:
		return false
	var repository: RefCounted = _make_repository(root)
	var snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and bool(value.get("unborn", false)) and value.get("files", {}).size() == 2
	, "unborn branch status")
	if snapshot.is_empty():
		return false
	if not _expect_ready_snapshot(snapshot, root, "", "unborn repository"):
		return false
	_expect_equal(snapshot.get("branch"), "main", "unborn explicit branch name")
	_expect_equal(snapshot.get("unborn"), true, "no initial commit sets unborn=true")
	_expect_equal(snapshot.get("changed_count"), 2, "unborn repository counts staged and untracked files")
	_expect_file_status(snapshot, "res://first staged.txt", "A", " ", "", "unborn staged file")
	_expect_file_status(snapshot, "res://first untracked.txt", "?", "?", "", "unborn untracked file")
	if not await _request_and_expect_baseline(repository, "res://first staged.txt", staged_text, "index", "unborn index baseline"):
		return false
	if not await _request_and_expect_baseline(repository, "res://first untracked.txt", "", "index", "unborn untracked index baseline", true):
		return false
	var refresh_count: int = _refresh_count(repository)
	repository.configure(_repository_settings(root, "head"))
	var refreshed: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and str(value.get("baseline", "")) == "head" and bool(value.get("unborn", false))
	, "unborn HEAD configure", refresh_count)
	if refreshed.is_empty():
		return false
	if not await _request_and_expect_baseline(repository, "res://first staged.txt", "", "head", "unborn staged file has empty HEAD baseline", true):
		return false
	return await _request_and_expect_baseline(repository, "res://first untracked.txt", "", "head", "unborn untracked file has empty HEAD baseline", true)


func _test_ignored_files_and_configure() -> bool:
	var root: String = _temp_root.path_join("ignored repository")
	if not _init_git_repository(root, "ignored repository"):
		return false
	if not _write_text(root.path_join(".gitignore"), "*.log\nignored-dir/\n", "ignore patterns"):
		return false
	if not _write_text(root.path_join("tracked.txt"), "tracked\n", "ignored test tracked fixture"):
		return false
	if not _add_and_commit(root, "ignore patterns", "ignored test initial commit"):
		return false
	if not _write_text(root.path_join("hidden.log"), "secret ignored content\n", "ignored file fixture"):
		return false
	if not _write_text(root.path_join("ignored-dir/cache.txt"), "secret directory content\n", "ignored directory fixture"):
		return false
	if not _write_text(root.path_join("visible.txt"), "visible new\n", "ignored test visible fixture"):
		return false
	var repository: RefCounted = _make_repository(root)
	var snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and value.get("files", {}).has("res://visible.txt")
	, "ignored default status")
	if snapshot.is_empty():
		return false
	if not _expect_sorted_keys(snapshot.get("files", {}), PackedStringArray(["res://visible.txt"]), "ignored files are hidden by default"):
		return false
	if not _expect_sorted_keys(snapshot.get("directories", {}), PackedStringArray(["res://"]), "ignored directories are hidden by default"):
		return false
	_expect_equal(snapshot.get("changed_count"), 1, "ignored default changed count")
	var generation: int = int(snapshot.get("baseline_generation", 0))
	var refresh_count: int = _refresh_count(repository)
	repository.configure(_repository_settings(root, "index", true))
	var included: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		var files: Dictionary = value.get("files", {})
		return bool(value.get("available", false)) and files.has("res://hidden.log") and files.has("res://ignored-dir/")
	, "ignored files included after configure", refresh_count)
	if included.is_empty():
		return false
	_expect_equal(included.get("baseline"), "index", "ignored configure retains selected baseline")
	_expect(int(included.get("baseline_generation", 0)) > generation, "ignored configure invalidates baseline generation")
	_expect_equal(included.get("changed_count"), 1, "included ignored statuses still do not count as changes")
	if not _expect_sorted_keys(included.get("files", {}), PackedStringArray([
		"res://visible.txt", "res://hidden.log", "res://ignored-dir/",
	]), "ignored file and directory resource paths are included"):
		return false
	_expect_file_status(included, "res://hidden.log", "!", "!", "", "ignored file status")
	_expect_file_status(included, "res://ignored-dir/", "!", "!", "", "ignored directory-match status")
	if not _expect_sorted_keys(included.get("directories", {}), PackedStringArray([
		"res://", "res://ignored-dir",
	]), "included ignored directory is aggregated without losing its match slash in the file key"):
		return false
	var included_files: Dictionary = included["files"]
	var ignored_status: Dictionary = included_files["res://hidden.log"]
	_expect_equal(ignored_status.get("ignored"), true, "ignored file flag")
	_expect_equal(ignored_status.get("staged"), false, "ignored file is not staged")
	_expect_equal(ignored_status.get("unstaged"), false, "ignored file is not unstaged")
	var ignored_directory: Dictionary = included["directories"]["res://ignored-dir"]
	_expect_equal(ignored_directory.get("kind"), "ignored", "ignored directory aggregate kind")
	_expect_equal(ignored_directory.get("count"), 1, "ignored directory aggregate count")
	var ignored_baseline: Dictionary = await _await_baseline(repository, "res://hidden.log", "ignored file baseline")
	if not _expect_unavailable_baseline(ignored_baseline, "ignored file has no usable baseline"):
		return false
	_expect_equal(ignored_baseline.get("error"), "This file is ignored by Git.", "ignored baseline reports ignore reason")

	refresh_count = _refresh_count(repository)
	repository.configure(_repository_settings(root, "index", false))
	var hidden_again: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		var files: Dictionary = value.get("files", {})
		return bool(value.get("available", false)) and files.has("res://visible.txt") and not files.has("res://hidden.log") and not files.has("res://ignored-dir/")
	, "ignored files hidden again after configure", refresh_count)
	if hidden_again.is_empty():
		return false
	return _expect_sorted_keys(hidden_again.get("directories", {}), PackedStringArray(["res://"]), "reconfiguring ignored=false removes ignored directory aggregation")


func _test_rename_and_source_aggregation() -> bool:
	var root: String = _temp_root.path_join("rename repository")
	if not _init_git_repository(root, "rename repository"):
		return false
	var original_text: String = "A distinctive source blob for detecting an actual Git rename.\nSecond stable line.\n"
	if not _write_text(root.path_join("old/source.txt"), original_text, "rename source fixture"):
		return false
	if not _write_text(root.path_join("untouched.txt"), "untouched\n", "rename untouched fixture"):
		return false
	if not _add_and_commit(root, "rename baseline", "rename initial commit"):
		return false
	if not _ensure_dir(root.path_join("new"), "rename target parent"):
		return false
	if not _git(root, PackedStringArray(["mv", "old/source.txt", "new/renamed file.txt"]), "actual Git rename")["ok"]:
		return false
	var repository: RefCounted = _make_repository(root)
	var snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and value.get("files", {}).has("res://new/renamed file.txt")
	, "actual rename status")
	if snapshot.is_empty():
		return false
	if not _expect_sorted_keys(snapshot.get("files", {}), PackedStringArray(["res://new/renamed file.txt"]), "rename source is not a second real file"):
		return false
	_expect_file_status(snapshot, "res://new/renamed file.txt", "R", " ", "res://old/source.txt", "real rename status and orig_path")
	_expect_equal(snapshot.get("changed_count"), 1, "actual rename counts as one real file")
	var files: Dictionary = snapshot["files"]
	var renamed: Dictionary = files["res://new/renamed file.txt"]
	_expect_equal(renamed.get("repo_path"), "new/renamed file.txt", "rename target repository path")
	_expect_equal(renamed.get("staged"), true, "rename target staged")
	_expect_equal(renamed.get("unstaged"), false, "rename target has no working modification")
	var directories: Dictionary = snapshot["directories"]
	if not _expect(directories.has("res://") and directories.has("res://old") and directories.has("res://new"), "rename target and synthetic source directories exist"):
		return false
	var root_statuses: Dictionary = directories["res://"]
	_expect_equal(root_statuses.get("count"), 2, "root aggregation includes real rename and deleted source")
	_expect_equal(root_statuses.get("kind"), "deleted", "synthetic source D determines root aggregate")
	var root_file_statuses: Dictionary = root_statuses["file_statuses"]
	if not _expect(root_file_statuses.has("res://old/source.txt"), "root tooltip includes deleted rename source"):
		return false
	var source: Dictionary = root_file_statuses["res://old/source.txt"]
	_expect_equal(source.get("path"), "res://old/source.txt", "synthetic source resource path")
	_expect_equal(source.get("index_code"), "D", "synthetic source index code D")
	_expect_equal(source.get("worktree_code"), " ", "staged rename source has blank worktree code")
	_expect_equal(source.get("kind"), "deleted", "synthetic source kind is deleted")
	_expect_equal(source.get("is_rename_source"), true, "synthetic source is marked for UI")
	_expect_equal(source.get("rename_target"), "res://new/renamed file.txt", "synthetic source points to rename target")
	_expect_equal(source.get("staged"), true, "synthetic source is staged")
	_expect_equal(source.get("unstaged"), false, "synthetic source is not unstaged")
	var old_directory: Dictionary = directories["res://old"]
	_expect_equal(old_directory.get("count"), 1, "old source directory count")
	_expect_equal(old_directory.get("kind"), "deleted", "old source directory D aggregation")
	_expect_equal(old_directory.get("code"), "D", "old source directory display code")
	_expect_equal(old_directory.get("description"), "1 changed file: deleted", "old source directory description")
	_expect(not files.has("res://old/source.txt"), "synthetic source is only in directory aggregation, not real files")
	return await _request_and_expect_baseline(repository, "res://new/renamed file.txt", original_text, "index", "renamed target index baseline retains original blob")


func _test_real_git_worktree() -> bool:
	var main_root: String = _temp_root.path_join("main worktree repository")
	if not _init_git_repository(main_root, "main worktree repository"):
		return false
	var main_text: String = "main branch content\n"
	if not _write_text(main_root.path_join("shared.txt"), main_text, "main worktree shared fixture"):
		return false
	if not _add_and_commit(main_root, "main worktree baseline", "main worktree commit"):
		return false
	var linked_root: String = _temp_root.path_join("linked worktree café")
	if not _git(main_root, PackedStringArray(["worktree", "add", "-b", "worktree-feature", linked_root, "main"]), "create real linked worktree")["ok"]:
		return false
	var dot_git: String = linked_root.path_join(".git")
	if not _expect(FileAccess.file_exists(dot_git) and not DirAccess.dir_exists_absolute(dot_git), "linked worktree has a .git FILE, not a directory"):
		return false
	var pointer_text: String = _read_text(dot_git, "worktree .git pointer")
	if not _expect_contains(pointer_text, "gitdir:", "worktree .git file contains a Git directory pointer"):
		return false
	var worktree_head_text: String = "worktree branch committed content\n"
	var worktree_working_text: String = "worktree branch changed content\n"
	if not _write_text(linked_root.path_join("shared.txt"), worktree_head_text, "linked worktree committed fixture"):
		return false
	if not _git(linked_root, PackedStringArray(["add", "shared.txt"]), "linked worktree stage commit")["ok"]:
		return false
	if not _commit_staged(linked_root, "worktree HEAD", "linked worktree commit"):
		return false
	if not _write_text(linked_root.path_join("shared.txt"), worktree_working_text, "linked worktree working fixture"):
		return false
	if not _write_text(linked_root.path_join("new worktree.txt"), "new in worktree\n", "linked worktree untracked fixture"):
		return false

	var repository: RefCounted = _make_repository(linked_root)
	var snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		var files: Dictionary = value.get("files", {})
		return bool(value.get("available", false)) and str(value.get("branch", "")) == "worktree-feature" and files.has("res://new worktree.txt")
	, "real worktree discovery and branch status")
	if snapshot.is_empty():
		return false
	if not _expect_ready_snapshot(snapshot, linked_root, "", "real linked worktree"):
		return false
	_expect_equal(snapshot.get("branch"), "worktree-feature", "linked worktree uses its own branch")
	_expect_equal(snapshot.get("unborn"), false, "linked worktree has a commit")
	_expect_equal(snapshot.get("changed_count"), 2, "linked worktree changed count")
	_expect_file_status(snapshot, "res://shared.txt", " ", "M", "", "linked worktree modified file")
	_expect_file_status(snapshot, "res://new worktree.txt", "?", "?", "", "linked worktree untracked file")
	if not await _request_and_expect_baseline(repository, "res://shared.txt", worktree_head_text, "index", "linked worktree index baseline reads its own .git file index"):
		return false
	var refresh_count: int = _refresh_count(repository)
	repository.configure(_repository_settings(linked_root, "head"))
	var head_snapshot: Dictionary = await _wait_ready(repository, "linked worktree HEAD configuration", refresh_count)
	if head_snapshot.is_empty():
		return false
	_expect_equal(head_snapshot.get("branch"), "worktree-feature", "worktree branch survives configure")
	if not await _request_and_expect_baseline(repository, "res://shared.txt", worktree_head_text, "head", "linked worktree HEAD baseline reads its own HEAD"):
		return false

	var main_repository: RefCounted = _make_repository(main_root, "head")
	var main_snapshot: Dictionary = await _wait_ready(main_repository, "main worktree remains clean")
	if not _expect_ready_snapshot(main_snapshot, main_root, "", "main worktree after linked worktree commit"):
		return false
	_expect_equal(main_snapshot.get("branch"), "main", "main worktree branch remains main")
	_expect_equal(main_snapshot.get("files"), {}, "linked worktree changes do not appear in main worktree")
	return await _request_and_expect_baseline(main_repository, "res://shared.txt", main_text, "head", "main worktree HEAD remains independent of linked worktree")


func _test_invalid_executable_and_shutdown() -> bool:
	var root: String = _temp_root.path_join("invalid executable repository")
	if not _init_git_repository(root, "invalid executable repository"):
		return false
	if not _write_text(root.path_join("tracked.txt"), "baseline\n", "invalid executable tracked fixture"):
		return false
	if not _add_and_commit(root, "invalid executable baseline", "invalid executable initial commit"):
		return false
	var missing_binary: String = _temp_root.path_join("no_such_git_executable_%d.exe" % Time.get_ticks_usec())
	var repository: RefCounted = _make_repository(root, "index", false, missing_binary)
	var snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return not value.is_empty() and str(value.get("state", "")) == "unavailable"
	, "invalid Git executable discovery")
	if snapshot.is_empty():
		return false
	if not _expect_equal(snapshot.get("available"), false, "invalid Git executable is unavailable"):
		return false
	_expect_contains(str(snapshot.get("error", "")), "Git could not be started", "invalid Git executable gives actionable error")
	_expect_equal(snapshot.get("files"), {}, "invalid Git executable has no file statuses")
	_expect_equal(snapshot.get("directories"), {}, "invalid Git executable has no directory statuses")
	var unavailable_baseline: Dictionary = await _await_baseline(repository, "res://tracked.txt", "invalid executable baseline")
	if not _expect_unavailable_baseline(unavailable_baseline, "invalid executable baseline"):
		return false
	_expect_contains(str(unavailable_baseline.get("error", "")), "Git could not be started", "invalid executable baseline explains failure")

	var refresh_count: int = _refresh_count(repository)
	repository.configure(_repository_settings(root, "index", false, "git"))
	var recovered: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and str(value.get("state", "")) == "ready"
	, "valid Git executable recovers after configure", refresh_count)
	if recovered.is_empty():
		return false
	if not _expect_ready_snapshot(recovered, root, "", "repository recovered from invalid executable"):
		return false
	if not await _request_and_expect_baseline(repository, "res://tracked.txt", "baseline\n", "index", "recovered valid Git baseline"):
		return false

	# Queue real status/baseline work, poll once so jobs are submitted, then shut
	# down immediately. No baseline signal is awaited after shutdown begins.
	# Switching modes invalidates the just-tested index cache, so this baseline is
	# genuinely queued rather than emitted immediately from the previous request.
	repository.configure(_repository_settings(root, "head"))
	var events_before: int = _baseline_event_count(repository)
	_request_baseline_id(repository, "res://tracked.txt")
	repository.request_refresh(true)
	_pump()
	repository.shutdown()
	_expect_equal(repository.get("_started"), false, "repository stopped")
	_expect_equal(repository.get("_runner"), null, "repository releases its runner after joining worker")
	_expect_equal(_baseline_event_count(repository), events_before, "repository shutdown suppresses queued baseline delivery")
	repository.poll()
	repository.shutdown()
	await process_frame
	return _failures == 0


func _test_configure_and_refresh() -> bool:
	var root: String = _temp_root.path_join("configure refresh repository")
	if not _init_git_repository(root, "configure refresh repository"):
		return false
	var head_text: String = "head zero\n"
	var first_index_text: String = "index one\n"
	var second_index_text: String = "index two\n"
	var working_text: String = "working one\n"
	if not _write_text(root.path_join("tracked.txt"), head_text, "configure HEAD fixture"):
		return false
	if not _write_text(root.path_join(".gitignore"), "*.log\n", "configure ignore fixture"):
		return false
	if not _add_and_commit(root, "configure baseline", "configure initial commit"):
		return false
	# Both index texts have exactly the same length and leave the same MM status.
	# request_refresh(true), not a sleep or an mtime guess, must invalidate cache.
	if not _write_text(root.path_join("tracked.txt"), first_index_text, "first same-size index content"):
		return false
	if not _git(root, PackedStringArray(["add", "tracked.txt"]), "configure: stage first index content")["ok"]:
		return false
	if not _write_text(root.path_join("tracked.txt"), working_text, "configure working content"):
		return false
	if not _write_text(root.path_join("ignored cache.log"), "ignored cache\n", "configure ignored cache fixture"):
		return false
	var repository: RefCounted = _make_repository(root, "index", false)
	var snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and value.get("files", {}).has("res://tracked.txt")
	, "configure initial status")
	if snapshot.is_empty() or not _expect_file_status(snapshot, "res://tracked.txt", "M", "M", "", "configure initial mixed status"):
		return false
	if not await _request_and_expect_baseline(repository, "res://tracked.txt", first_index_text, "index", "initial same-size index baseline"):
		return false
	var generation: int = int(snapshot.get("baseline_generation", 0))
	var refresh_count: int = _refresh_count(repository)
	if not _write_text(root.path_join("tracked.txt"), second_index_text, "second same-size index content"):
		return false
	if not _git(root, PackedStringArray(["add", "tracked.txt"]), "configure: stage second same-size index content")["ok"]:
		return false
	if not _write_text(root.path_join("tracked.txt"), working_text, "restore configure working content"):
		return false
	repository.request_refresh(true)
	var forced: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and int(value.get("baseline_generation", 0)) > generation
	, "forced refresh after same-size index replacement", refresh_count)
	if forced.is_empty():
		return false
	_expect_file_status(forced, "res://tracked.txt", "M", "M", "", "same-size index replacement retains identical MM status")
	if not await _request_and_expect_baseline(repository, "res://tracked.txt", second_index_text, "index", "forced refresh replaces cached same-size index baseline"):
		return false

	generation = int(forced.get("baseline_generation", 0))
	refresh_count = _refresh_count(repository)
	repository.configure(_repository_settings(root, "head", true))
	var configured: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		var files: Dictionary = value.get("files", {})
		return bool(value.get("available", false)) and str(value.get("baseline", "")) == "head" and files.has("res://ignored cache.log")
	, "configure changes baseline and includes ignored files together", refresh_count)
	if configured.is_empty():
		return false
	_expect_equal(configured.get("baseline"), "head", "configure updates snapshot baseline mode")
	_expect(int(configured.get("baseline_generation", 0)) > generation, "configure baseline and ignore changes invalidate generation")
	if not _expect_file_status(configured, "res://ignored cache.log", "!", "!", "", "configure includes ignored file"):
		return false
	if not await _request_and_expect_baseline(repository, "res://tracked.txt", head_text, "head", "configure switches exact index baseline to exact HEAD baseline"):
		return false

	# Mimic a resource_saved callback: mutate disk and immediately force-refresh.
	# The index baseline remains exact, the working status is current, and the
	# force flag invalidates cached baseline state even though XY was already MM.
	generation = int(configured.get("baseline_generation", 0))
	refresh_count = _refresh_count(repository)
	var saved_text: String = "save-like working content\n"
	if not _write_text(root.path_join("tracked.txt"), saved_text, "save-like working file mutation"):
		return false
	repository.request_refresh(true)
	var saved_snapshot: Dictionary = await _wait_for_snapshot(repository, func(value: Dictionary) -> bool:
		return bool(value.get("available", false)) and int(value.get("baseline_generation", 0)) > generation
	, "save-like request_refresh(true)", refresh_count)
	if saved_snapshot.is_empty():
		return false
	_expect_file_status(saved_snapshot, "res://tracked.txt", "M", "M", "", "save-like refresh keeps tracked MM status")
	_expect_equal(_read_text(root.path_join("tracked.txt"), "save-like disk content"), saved_text, "save-like refresh reads current working content")
	if not await _request_and_expect_baseline(repository, "res://tracked.txt", head_text, "head", "save-like force refresh rereads exact HEAD baseline"):
		return false
	var ignored_baseline: Dictionary = await _await_baseline(repository, "res://ignored cache.log", "configure included ignored baseline")
	return _expect_unavailable_baseline(ignored_baseline, "included ignored file remains unavailable as a baseline")
