# Git Source Control for Godot 4.8

A pure-GDScript editor add-on that brings VS Code-style Git change indicators to Godot 4.8. It currently implements exactly two features:

1. **Script-editor gutter indicators and per-change rollback** (GDScript and native Shader Editor)
2. **FileSystem file-status letters and inherited folder dots**

No native DLL/GDExtension is needed. Git must be installed and available on `PATH`.

## Try this project

This folder is a ready-to-open Godot 4.8 demo repository. The add-on is already enabled.

1. Open `project.godot` with Godot 4.8, or run `Godot.exe` from this folder.
2. In the **Script** workspace, open `demo/changed_example.gd`.
3. Look in the gutter beside the line numbers:
   - **Green:** added lines
   - **Blue:** modified lines
   - **Red triangle:** deleted lines
4. Hover over a change marker to reveal the rollback arrow. Click it and choose **Rollback this change**. Use **Ctrl+Z** to undo the rollback.
5. In **FileSystem**, expand `demo/` to see file-status letters and colored dots on folders containing changes.
6. Open the **Git** bottom panel for the branch, changed-file count, status legend, refresh button, and settings.

The demo intentionally contains modified, untracked, staged, renamed, and deleted sample files so you can see several statuses immediately. For a clean project, copy the add-on into your own project instead of using this demo's Git history.

## Install in another Godot project

1. Copy `addons/git_source_control/` into your project's `addons/` directory.
2. Open **Project → Project Settings → Plugins** and enable **Git Source Control**.
3. Make sure your project is inside a Git working tree. If necessary, run `git init` in the project folder.
4. Open a saved script. The **Git** bottom panel reports repository/Git errors instead of blocking the editor.

Use **Git → Settings** in the bottom panel to configure:

- Gutter and FileSystem indicators
- Comparison against the **Git index** (default) or **HEAD**
- Untracked-file added-line indicators
- Ignored-file `I` badges
- Git executable, project path, and refresh interval

The project path can be inside a nested Git repository. Normal repositories, worktrees (`.git` files), spaces, and Unicode paths are supported.

## Rollback behavior

- Diffs update from the **live editor buffer**, including unsaved edits.
- By default, changes are compared with the **Git index**. This keeps unstaged edits separate from staged changes. Choose **HEAD** when you want both staged and unstaged changes in the gutter.
- Rollback restores only the selected change, including deleted lines. Other edits are preserved.
- Rollback uses Godot's native **CodeEdit Undo/Redo** stack. It does not write to disk, stage files, run `git reset`, or run `git checkout`.
- Untracked files have an empty Git baseline. Removing their added lines requires confirmation and clears the editor buffer only; the file is **not** deleted on disk.
- Merge-conflicted files do not receive misleading line markers until the conflict is resolved.
- Very large diffs use a bounded, whole-file modified marker rather than freezing the editor.

## FileSystem badges

| Code | Status |
| --- | --- |
| `M` | Modified (staged-only modifications use the added/staged color) |
| `U` | Untracked |
| `A` | Added |
| `R` | Renamed |
| `D` | Deleted |
| `C` | Conflict |
| `T` | Type changed |
| `I` | Ignored (optional) |

Folders show a small status dot when any descendant has a change. The highest-priority status determines its color: conflict → deleted → modified → added/staged → untracked → ignored.

The add-on decorates Godot's native **tree, split/list, and thumbnail views**. It does not alter actual filenames, sort order, or search names. Disabling the add-on restores the native tree and gutters.

## Settings

Settings are stored in `project.godot` under `git_source_control/`:

| Setting | Default |
| --- | --- |
| `gutter/enabled` | `true` |
| `filesystem/enabled` | `true` |
| `gutter/baseline` | `"index"` (`"head"` is also supported) |
| `gutter/show_untracked` | `true` |
| `filesystem/show_ignored` | `false` |
| `git/executable` | `"git"` |
| `git/project_path` | `""` (this project) |
| `git/poll_interval_seconds` | `2.0` |

## Tests

Run the complete suite with Godot 4.8:

```powershell
.\Godot.exe --headless --path . --script res://tests/run_all_tests.gd
```

Individual suites are also available:

```powershell
.\Godot.exe --headless --path . --script res://tests/line_diff_test.gd
.\Godot.exe --headless --path . --script res://tests/git_status_test.gd
.\Godot.exe --headless --path . --script res://tests/git_repository_integration_test.gd
.\Godot.exe --headless --path . --script res://tests/run_editor_tests.gd
```

The editor test creates a separate temporary Godot project and real Git repository. It does not modify this demo project or your global Git configuration.

## Scope of this version

Staging, commits, branch switching, push/pull, and a full Source Control file list are intentionally not included yet. The core Git/diff/status modules are separated from the UI so those features can be added later.
