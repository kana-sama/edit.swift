# Reopen Closed File

Use Shift-Command-T to reopen the most recently closed file, [panel frame or space](../panel-spaces/spec.md). Compare file closes across the session with panel closes in the active window and folder, even when the inspector is hidden. The File menu and [Command Mode](../control-commands/spec.md) name the next item Reopen Closed File, Reopen Closed Frame or Reopen Closed Space. Each successful reopen consumes one entry. The shortcut follows [Safari’s reopen convention](https://support.apple.com/guide/mac-help/browse-the-web-mchlgtd_web01/mac).

Keep the last 20 panel closes in memory until the window closes or changes folder. Record only completed closes. Closing the last frame records its space once. Restore a space at its previous index with its split tree and focus. Restore a frame beside its surviving siblings with the original direction and proportions. Preserve the other frames and their running processes. Reveal the panel and focus the restored content immediately. Restore terminal history and working directory in a fresh shell without replaying stopped commands.

Closing a named file, scratch, or preview records it after the normal [close flow](../files/spec.md#new-close-and-restore) succeeds. Record the close when the window closes or when ⌘W in a folder window reaches **No File Open**.

Reuse the originating folder window when it is still open on **No File Open** for the same folder. Otherwise, open a separate window with the original folder context. Focus the reopened file and restore its saved editor position through the normal file-opening path. A failed reopen keeps its history entry available for retry. The command is available when there is a closed item to reopen and the active window can accept the command.

## Acceptance

- Close a split terminal, then its last sibling. Press Shift-Command-T twice and check the restored panel, split, terminal output and focus. Close a background space from the overview and reopen its complete layout. Interleave file and frame closes and check reverse order.

- Close a file in a folder window. Press Shift-Command-T and check that the file returns in the same window with its selection restored.
- Close a standalone file, then a file in a folder window. Open another file in the folder window. Run Reopen Closed File from Command Mode and check that it opens the most recently closed file in a separate window with the original folder. Press Shift-Command-T to reopen the standalone file next.
- Run the command with an empty close history and after canceling a close. Close a scratch and reopen it with its scratch identity. Verify that a failed reopen keeps its place in the history.
