# Hot Swap and Restart Edit

After running `./script/install`, use **Hot Swap** in the [Edit card](../process-metrics/spec.md), **Edit → Hot Swap Edit**, or **Hot Swap Edit** in [Command Mode](../control-commands/spec.md). Load the editor module from the bundle at the application's original launch path. The host owns the native windows, the application event loop, and the live SwiftTerm views. The installed editor module uses a distinct Swift module name, so it can create its own controllers in the existing process.

Finish pending writes and save the window session. Keep the existing editor and title visible until the new presentation is ready, then install it in the same native windows in one main-thread update. Preserve their positions, ordering, full-screen state and Spaces. Restore workspaces, files, drafts, selections, scroll positions and panels. Reattach each live terminal view by pane ID so its PTY, process, terminal screen and output survive. Resume normal terminal ownership in the replacement window. Closing a pane, switching its workspace, or quitting still ends its shell.

Language server connections belong to the editor module. Retiring it closes its sessions, and the replacement starts the applicable servers. The old Swift code remains mapped until the application quits. If the installed host changed, show a sheet explaining why the update needs a restart. **Restart Edit** runs the regular restart action directly. **Cancel** or Escape returns to the editor. If saving the session or preparing the replacement fails, report the error and keep the existing windows editable.

**Restart** in the Edit card, **Edit → Restart Edit** and **Restart Edit** in Command Mode save the window session and launch the bundle at the original path in a new process. The current process quits once macOS launches the replacement. The replacement restores windows, documents, drafts and terminal history and starts fresh shells. If saving or launching fails, keep the current app running and report the error.

Keep both actions unavailable during startup, shutdown and operations that block quitting.

## Acceptance

- Run `./script/check --only restart`. Publish a second Swift module at the running test bundle's path, search for **Hot Swap Edit** and press Return. Verify the original document and title while preparation is paused. Check the new module, the same windows and frames, a named edit with its selection, and an untitled draft. Send a command to the original shell after the swap and check its output, PID and PTY.
- Block the session write and try an incomplete replacement bundle. Verify that the windows remain editable after each failure.
- Run `./script/check --only full-restart`. Use **Restart Edit** in the menu and check that failures in saving or launching keep the app running. Hot swap with an incompatible host, cancel, then choose **Restart Edit** from the same alert. Verify that the replacement restores both document windows in a new process.
- Run `./script/check --only terminal` to verify terminal handoff also keeps an active alternate screen and a subsequent close ends the process.
