# Git Source Control — Godot 4.8

Copy this folder into your Godot project's `addons/` directory, then enable **Git Source Control** in **Project → Project Settings → Plugins**.

Requires Godot 4.8 and Git on `PATH`. The project must be inside a Git working tree; `git init` is enough for a new repository.

## Use

### Gutter indicators and rollback

- Open a saved script to see a coloured stripe beside the line numbers: **added lines in green**, **modified lines in blue**, **deleted lines in red**.
- **Click the stripe** to open the change window. No rollback button is drawn in the gutter, whether hovered or not. Previous/new lines have light red/green tints and changed words have stronger red/green highlights, with the rollback button at the top. The window fits its content up to the visible script area or 80% of the screen, then uses scrollbars.
- Rollback is available in the change window and through the rollback commands in Godot's **Tools** menu. **Ctrl+Z** undoes a rollback.
- FileSystem items show `M`, `U`, `A`, `R`, `D`, `C`, `T`, and optionally `I`. Folders containing changes receive a small colored dot.

### Git Changes tab

- The **Git Changes** tab sits next to **Inspector, Signals, and Groups** and lists every modified, added, created, deleted, renamed, untracked, and conflicted file in this project.
- **Click a file to open it** in the editor. When a file is already open, the caret jumps to its first changed line.
- Deleted files are still listed — Git knows about them even though FileSystem no longer has a file item — and are reported in the Git panel's status area instead of failing silently.
- Filenames and status letters are coloured together, including blue `M` for modified, green `U` for untracked, and red `D` for deleted files.
- Use the filter box and the status dropdown to narrow the list.

### Inline blame

- Select a line (or put the caret on one) to see its origin in **gray text right after the code**: `contributor, relative time, commit message`, for example `a.rezapanah, 4 days ago, initial commit`.
- Locally edited lines have no commit of their own, so the text falls back to the commit that last touched that line's content.
- The blame text disappears while you type and returns as soon as the file settles.

The **Git** bottom panel shows the branch, file count, errors, legend, refresh control, and settings.

## Safe by design

The default baseline is the **Git index**, so gutter markers show working-buffer changes against the index. **HEAD** is available as an alternative.

Rollback changes only the editor buffer, is undoable with Godot's native Undo/Redo, and never runs `git reset` or `git checkout`. It does not save files, stage changes, or create commits. Removing added lines in an untracked file clears only the editor buffer after confirmation; it does not delete the file. Editor actions do not show toast notifications; errors remain in the Git panel's status area.

Inline blame only runs read-only `git blame`. No Git command is ever executed on the editor's main thread.

## Configuration

Open **Git → Settings** in the bottom panel, or edit the `git_source_control/` section in `project.godot`.

- `gutter/enabled`
- `gutter/inline_blame` — contributor, time, and commit message after the selected line
- `filesystem/enabled`
- `changes/enabled` — show the Git Changes tab
- `gutter/baseline` — `"index"` or `"head"`
- `gutter/show_untracked`
- `filesystem/show_ignored`
- `git/executable`
- `git/project_path`
- `git/poll_interval_seconds`

The default Git executable is `git`. The default project path is this project; leave it empty for automatic Git-root discovery. Nested repositories and linked Git worktrees are supported. A project folder reached through a symlink (for example macOS `/var` → `/private/var`) is reported in the same spelling you configured.

Disabling the plugin restores native gutter space, FileSystem item decorations, and the native FileSystem list, and removes the Git Changes tab from the inspector dock.

## Known engine details

- Gutter indicators use Godot's native custom drawing. Clicking a stripe opens the change window; rollback is available in that window and through the editor's Tools commands, with no rollback buttons drawn in the gutter.
- The change window is a real popup window. It measures its font metrics and content, including the popup stylebox, and grows to fit without fixed small-window caps. It is limited by the visible script area and 80% of the usable screen, and scrolls only when the diff exceeds those limits.
