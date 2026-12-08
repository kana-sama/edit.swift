# Restart Edit

After running `./script/install`, choose **Edit → Restart Edit** or search for **Restart Edit** in [Command Mode](../control-commands/spec.md). Restart the whole application from its original launch path, where the installer publishes the updated bundle. With no update, reopen the same build. Leave other copies of Edit alone.

Use the normal [quit and restore](../files/spec.md#new-close-and-restore) sequence for all document windows. Finish pending writes and save the session before launching one new instance. Restore the active window, frames, full-screen state, workspaces, files, drafts, selections, scroll positions and panels. [Terminals](../terminal/spec.md#quit-and-reopen) restore history and start fresh shells. Do not replay the original command-line file requests.

Keep Restart unavailable during startup, shutdown and operations that block quitting. If saving the session or launching the replacement fails, report the error and keep the existing windows editable. A subsequent ordinary quit must remain an ordinary quit.

## Acceptance

- Run `./script/check --only restart`. Replace the running test bundle at its launch path. Search for the command and press Return. Verify the updated build restores two distinct window frames, a named edit, its folder and selection, and an untitled draft.
- Block the session write, then try an incomplete replacement bundle. Verify that the windows stay editable after each failure and that a subsequent restart succeeds.
- Run `./script/check --only files` to check the first presentation of restored windows with delayed reads and full-screen staging.
