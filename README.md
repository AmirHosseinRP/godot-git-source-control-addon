# Git Source Control for Godot 4.8

A pure-GDScript editor add-on that brings VS Code-style Git change indicators to Godot 4.8. No native DLL/GDExtension is needed. Git must be installed and available on `PATH`.

1. **Script-editor gutter indicators and per-change rollback** (GDScript and native Shader Editor)
2. **FileSystem file-status letters and inherited folder dots**
3. **Git Changes tab** next to Inspector, Signals, and Groups — a list of every changed file; clicking one opens it
4. **Inline blame** — contributor, relative time, and commit message after the selected line

## Try this project

This folder is a ready-to-open Godot 4.8 demo repository. The add-on is already enabled.

1. Open `project.godot` with Godot 4.8, or run `Godot.exe` from this folder.
2. In the **Script** workspace, open `demo/changed_example.gd`.
3. Look in the gutter beside the line numbers:
   - **Green stripe:** added lines
   - **Blue stripe:** modified lines
   - **Red stripe:** deleted lines
4. **Click a stripe.** The change window fits the code when possible, capped at 80% of the usable screen and by the editor window; scrollbars appear only when the diff exceeds those limits. Previous/new lines have light red/green tints, changed words have stronger red/green highlights, and the rollback button is at the top.
5. Roll back a change with the button in its window, or use the rollback commands in Godot's **Tools** menu. **Ctrl+Z** undoes the rollback.
6. Select a line and look right after the code: gray text shows `contributor, relative time, commit message`.
7. Open the **Git Changes** tab next to **Inspector, Signals, and Groups**. It lists every modified, created, deleted, renamed, and untracked file — click one to open it.
8. In **FileSystem**, expand `demo/` to see file-status letters and colored dots on folders containing changes.
9. Open the **Git** bottom panel for the branch, changed-file count, status legend, refresh button, and settings.

The demo intentionally contains modified, untracked, staged, renamed, and deleted sample files so you can see several statuses immediately. For a clean project, copy the add-on into your own project instead of using this demo's Git history.

## Install in another Godot project

1. Copy `addons/git_source_control/` into your project's `addons/` directory.
2. Open **Project → Project Settings → Plugins** and enable **Git Source Control**.
3. Make sure your project is inside a Git working tree. If necessary, run `git init` in the project folder.
4. Open a saved script. The **Git** bottom panel reports repository/Git errors instead of blocking the editor.

Use **Git → Settings** in the bottom panel to configure:

- Gutter, FileSystem, and Git Changes indicators
- Line colour highlighting and inline blame
- Comparison against the **Git index** (default) or **HEAD**
- Untracked-file added-line indicators
- Ignored-file `I` badges
- Git executable, project path, and refresh interval

The project path can be inside a nested Git repository. Normal repositories, worktrees (`.git` files), spaces, Unicode paths, and symlinked project folders are supported.

## Gutter indicators and rollback

- Diffs update from the **live editor buffer**, including unsaved edits.
- **Added lines get a green stripe, modified lines a blue stripe, and deleted lines a red stripe** beside the line numbers.
- **Click a stripe** to open the change window. No rollback button is drawn in the gutter, whether hovered or not; the rollback action is in the window. Previous/new lines have light red/green tints, while actual changed words are more strongly red/green. The window grows to fit its content, capped at 80% of the usable screen and by the editor window; scrollbars appear only when the diff exceeds those limits.
- Rollback is available in the change window and through the **Tools → Git Source Control** rollback commands. **Ctrl+Z** undoes a rollback.
- By default, changes are compared with the **Git index**. This keeps unstaged edits separate from staged changes. Choose **HEAD** when you want both staged and unstaged changes in the gutter.
- Rollback restores only the selected change, including deleted lines. Other edits are preserved.
- Rollback uses Godot's native **CodeEdit Undo/Redo** stack. It does not write to disk, stage files, run `git reset`, or run `git checkout`.
- Successful actions, including rollback and opening files, do not show toast notifications. Errors remain available in the Git panel's status area.
- Untracked files have an empty Git baseline. Removing their added lines requires confirmation and clears the editor buffer only; the file is **not** deleted on disk.
- Merge-conflicted files do not receive misleading line markers until the conflict is resolved.
- Very large diffs use a bounded, whole-file modified marker rather than freezing the editor.

## Git Changes tab

- The **Git Changes** tab sits next to **Inspector, Signals, and Groups** (it follows that dock wherever you have moved it) and lists every modified, added, created, deleted, renamed, untracked, and conflicted file in this project.
- **Click a file to open it.** If the file is already open, the caret jumps to its first changed line.
- Deleted files stay in the list because Git still knows about them; clicking one reports the deletion in the Git panel's status area instead of failing.
- Filenames and their status letters use matching colours: blue `M` for modified, green `U` for untracked, red `D` for deleted, and corresponding colours for added, renamed, conflicted, and ignored files.
- The filter box and the status dropdown narrow the list. The list is sorted conflicts → deleted → modified → added/renamed → untracked.

## Inline blame

- Select a line (or put the caret on one) and gray text appears right after the code:
  `a.rezapanah, 4 days ago, initial commit`
- Locally edited lines have no commit of their own, so the text falls back to the commit that last touched that line's content instead of saying "Not Committed Yet".
- Blame is read with `git blame` in the background and cached per file. No Git command runs on the editor's main thread.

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
| `gutter/inline_blame` | `true` |
| `filesystem/enabled` | `true` |
| `changes/enabled` | `true` |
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
.\Godot.exe --headless --path . --script res://tests/inline_diff_test.gd
.\Godot.exe --headless --path . --script res://tests/change_popup_test.gd
.\Godot.exe --headless --path . --script res://tests/git_status_test.gd
.\Godot.exe --headless --path . --script res://tests/git_blame_test.gd
.\Godot.exe --headless --path . --script res://tests/git_repository_integration_test.gd
.\Godot.exe --headless --path . --script res://tests/run_editor_tests.gd
```

The editor test creates a separate temporary Godot project and real Git repository. It does not modify this demo project or your global Git configuration. It covers real gutter hover without rollback buttons, stripe clicks and the change window, stale/reindexed change handling, inline changed-word highlighting and popup size limits, coloured indicators and status rows, rollback commands, shader opening, inline blame, and the Git Changes tab in the inspector dock. Editor actions do not produce toast notifications.

## Scope of this version

Staging, commits, branch switching, and push/pull are intentionally not included yet. The core Git/diff/status/blame modules are separated from the UI so those features can be added later.
