extends SceneTree
## Runs every deterministic suite in a separate Godot 4.8 process.

const SUITES := [
	"res://tests/line_diff_test.gd",
	"res://tests/inline_diff_test.gd",
	"res://tests/change_popup_test.gd",
	"res://tests/git_status_test.gd",
	"res://tests/git_blame_test.gd",
	"res://tests/git_repository_integration_test.gd",
	"res://tests/run_editor_tests.gd",
]


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var project_root := str(ProjectSettings.globalize_path("res://")).replace("\\", "/").simplify_path().trim_suffix("/")
	var failures := 0
	for suite in SUITES:
		print("\n=== " + str(suite) + " ===")
		var arguments := PackedStringArray(["--headless", "--path", project_root, "--script", str(suite)])
		var output: Array = []
		var exit_code := OS.execute(OS.get_executable_path(), arguments, output, true, false)
		for part in output:
			print(str(part))
		if exit_code != 0:
			failures += 1
			printerr("FAILED: " + str(suite) + " (exit " + str(exit_code) + ")")
	quit(1 if failures > 0 else 0)
