# Demo changes

Open `changed_example.gd` in Godot's Script workspace and try the gutter rollback menu.

## Try every feature here

1. **Gutter indicators** — `changed_example.gd` shows modified lines with a blue stripe, `untracked_example.gd` shows added lines with a green stripe, and a deleted line gets a red stripe.
2. **Change window** — click a stripe. The previous code is highlighted in red, the new code in green, and the rollback button sits at the top of that window.
3. **Rollback** — use the button in the change window or the rollback commands in Godot's **Tools** menu. Both rollback paths are undoable with **Ctrl+Z**.
4. **Inline blame** — select a line and look right after the code for gray `contributor, relative time, commit message` text. Locally edited lines report the commit that last touched them.
5. **Git Changes tab** — it sits next to Inspector, Signals, and Groups. Click any listed file to open it. It shows modified, created, deleted, renamed, and untracked files.
6. **FileSystem badges** — expand this folder to see the status letters and folder dots.

This folder intentionally contains:

- `changed_example.gd` — modified lines plus an added function and a deleted debug function
- `untracked_example.gd` (and its `.uid`) — `U` and added-line indicators
- `staged_example.gd` — staged new file with `A`
- `renamed_new.gd` — renamed tracked file with `R`
- `deleted_example.gd` — deleted tracked file, counted by Git even though FileSystem no longer has a file item
- `unchanged_example.gd` — clean tracked control file

The Git bottom panel shows all changes and the status legend. These are demo files, not dependencies of the reusable add-on.

> The working tree of this demo is committed in the current checkout, so there is nothing to show until you change a file. Edit `changed_example.gd` and save, or run `git status` to see what the demo expects to be dirty.
