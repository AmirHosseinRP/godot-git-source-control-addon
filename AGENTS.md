# AGENTS.md

## What this repo is

A pure-GDScript editor add-on for **Godot 4.8** that adds VS Code-style Git indicators: gutter stripes with per-change rollback, FileSystem status badges, a Git Changes tab, and inline blame. No GDExtension; Git must be on `PATH`. The repo root is itself a working Godot demo project with the add-on enabled; `addons/git_source_control/` is the distributable add-on.

## Layout

- `addons/git_source_control/` — the add-on. It is self-contained (own `LICENSE` and `README.md`) and must not reference `demo/` or `tests/`.
  - `core/` — pure logic and Git wrappers: `line_diff`, `inline_diff`, `git_status`, `git_blame`, `git_repository`, `git_runner`, `plugin_settings`.
  - `ui/` — editor UI: `gutter_manager` (creates one `gutter_session` per open `CodeEdit`), `filesystem_badges`, `changes_panel`, `source_control_panel` (bottom panel), `change_popup`, `settings_dialog`, `git_colors`.
  - `plugin.gd` — `EditorPlugin` entrypoint; wires everything together and owns dock/tool-menu/bottom-panel lifecycle.
- `demo/` — scripts to exercise features manually; not add-on dependencies.
- `tests/` — GDScript test suites.

## Tests

Run with a Godot 4.8 binary (README examples use `.\Godot.exe`; use your local binary — the repo convention is a binary dropped at the repo root, kept local via `/Godot.exe` in `.gitignore`):

```
<godot> --headless --path . --script res://tests/run_all_tests.gd      # full suite
<godot> --headless --path . --script res://tests/line_diff_test.gd     # one suite
<godot> --headless --path . --script res://tests/git_repository_integration_test.gd -- --case=runner
```

- No GUT/gdUnit. Suites are custom `extends SceneTree` scripts using `_expect()`/`_expect_equal()`, printing `N passed, N failed, N assertions`, exiting nonzero on failure.
- `run_all_tests.gd` re-executes each suite in its own Godot process via `OS.get_executable_path()`; a new suite must be added to its `SUITES` list or it never runs.
- `git_repository_integration_test.gd` accepts `-- --case=<substring>` to run matching cases only.
- `run_editor_tests.gd` builds an isolated fixture project plus a real Git repository under the OS temp dir. The source project is read-only; all Git configuration is `--local` plus per-command `-c` overrides, never global. It runs the real editor headless with `tests/editor_test_plugin.gd` as a harness plugin and validates a JSON result file.
  - It also fails on **any** `SCRIPT ERROR`, `ERROR:`, or `Unicode parsing` line, or leaked-instance warning in editor output — there is deliberately no allowlist. A stray `push_error` or leaked node in add-on code fails this suite.
  - The temp fixture is deleted only when everything passes; on failure it is kept and its path is printed for reproduction.

## Architecture invariants

- **No Git command ever runs on the editor main thread.** `core/git_runner.gd` is a single background worker; results are delivered only when `poll()` is called from the main thread.
- Rollback edits only the live `CodeEdit` buffer via its native Undo/Redo stack. It never writes to disk, stages files, or runs `git reset`/`git checkout`.
- Success actions never show toast notifications; errors surface in the Git bottom panel's status area. Tests assert this.
- `plugin.gd` must fully restore native UI in `_exit_tree()`: every tool-menu item, dock control, bottom panel, and signal connection added in `_enter_tree()` is removed/disconnected there.
- User settings persist in `project.godot` under `[git_source_control]`. When adding a setting, update both `DEFAULTS` and `PROJECT_KEYS` in `core/plugin_settings.gd` — the latter maps internal names to the persisted `gutter/…`, `filesystem/…`, `changes/…`, `git/…` keys.

## Conventions

- GDScript: tabs for indentation, `const X = preload("res://…")` for module dependencies, `##` doc comments above functions, `@tool` on editor-facing scripts.
- `.uid` files are tracked in Git in this repo — commit the generated `<file>.gd.uid` alongside every new `.gd` file. `.godot/` is ignored.
- The demo working tree is intentionally committed clean; indicators only appear after you edit demo files. Don't "fix" a clean `git status`.
- Godot 4.8 is pinned deliberately (dock-slot container names, `CodeEdit` APIs). Don't trade 4.8 compatibility for newer-engine conveniences.
