# Demo changes

Open `changed_example.gd` in Godot's Script workspace and try the gutter rollback menu.

This folder intentionally contains:

- `changed_example.gd` — modified lines plus an added function and a deleted debug function
- `untracked_example.gd` (and its `.uid`) — `U` and added-line indicators
- `staged_example.gd` — staged new file with `A`
- `renamed_new.gd` — renamed tracked file with `R`
- `deleted_example.gd` — deleted tracked file, counted by Git even though FileSystem no longer has a file item
- `unchanged_example.gd` — clean tracked control file

The Git bottom panel shows all changes and the status legend. These are demo files, not dependencies of the reusable add-on.
