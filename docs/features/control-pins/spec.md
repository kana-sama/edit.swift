# Control pins

In Control, Shift-Return toggles the pin on the selected file or command. A pin icon marks the row immediately. Toggling the pin keeps the current rows and selection in place until the list is rebuilt. Return still opens the file or runs the command.

With an empty query in Go to File, show pinned files and scratches first, then ordinary recent results. Sort both groups newest first by the last opening recorded in history. A pin without an opening record sorts by name after the pins with opening records. A file deliberately pinned from a folder result stays available in the empty list. A query uses the ordinary matching and ranking, including matching pinned files that are absent from history. An explicit directory query keeps its directory scope.

Pin a regular file in the window’s active worktree, including when the file is outside that worktree. Each worktree has its own pins. Windows without a worktree share their own set of file pins. A file may appear as an ordinary search result wherever it is otherwise eligible. Pinned [scratches](../scratch-files/spec.md#go-to-file) follow their folder association when moved.

When upgrading old pins saved without a worktree, use the closest known worktree containing the saved path, then try the resolved path. Keep pins with no matching worktree in the set for windows without a worktree.

Command pins are shared across windows. An empty Command Mode query shows available pinned commands first in their saved order. Drop a pinned command on the insertion line above or below another pin. The dragged row moves to that position and the intervening results shift in order. Option-Shift-Up and Option-Shift-Down move the selected command through the visible pinned slots. The moved row stays selected and the visible command pins’ relative order is saved across launches.

## Acceptance

Filter for a file and for a command and toggle their pins with Shift-Return. Check that only the pin marker changes. Open two pinned files and then an unpinned file. Reopen Go to File with an empty query and verify that the pinned files come first, newest first. Reopen the older pin and verify that it moves to the top. Remove its history entry and check that it stays accessible. Verify that dragging and Option-Shift-Up leave file order alone. In Command Mode, drag a pinned command above and below a nonadjacent pin, then move one with the keyboard and verify its saved order on reopening.

Pin a shared recent file in one worktree. Check its row in another worktree and in a window without one, with and without a query. Pin it in the second worktree, unpin it in the first, and remove the recent entry. Check that the second worktree still shows the pin and the first no longer shows the file.
