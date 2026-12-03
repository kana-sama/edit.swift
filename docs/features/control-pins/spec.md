# Control pins

In Control, Shift-Return toggles the pin on the selected file or command. A pin icon marks the row immediately. The current rows and selection stay in place until the list is rebuilt or the user rearranges pins. Return still opens the file or runs the command.

An empty query shows pinned entries in their saved order ahead of the ordinary results. File and command pins have separate orders and are remembered across launches. File pins are independent of recent history. A file deliberately pinned from a folder result stays available in the empty list. Command pins appear when the command is available. A query uses the ordinary matching and ranking, including matching pinned files that are absent from history. An explicit directory query keeps its directory scope.

Pin a regular file in the window’s active worktree, including when the file is outside that worktree. Each worktree has its own pins and order. Windows without a worktree share their own set of file pins. A file may appear as an ordinary search result wherever it is otherwise eligible. Command pins are shared across windows. Pinned [scratches](../scratch-files/spec.md#go-to-file) follow their folder association when moved.

When upgrading old pins saved without a worktree, use the closest known worktree containing the saved path, then try the resolved path. Keep pins with no matching worktree in the set for windows without a worktree. Preserve the order within each set.

Drop a pinned row on the insertion line above or below another pin. The dragged row moves to that position and the intervening results shift in order. Option-Shift-Up and Option-Shift-Down move the selected pin through the visible pinned slots. The moved row stays selected and the visible pins’ relative order is saved.

## Acceptance

Filter for a file and for a command and toggle their pins with Shift-Return. Check that only the pin marker changes. Clear the query and reopen Control to verify the pinned entries come first. Drop a pin above and below a nonadjacent pin and verify that the rows between them keep their relative order. Move a pin with the keyboard, then reopen and verify the saved pin order. Remove a pinned file from recent history and check that it stays accessible.

Pin a shared recent file in one worktree. Check its row in another worktree and in a window without one, with and without a query. Pin it in the second worktree, unpin it in the first, and remove the recent entry. Check that the second worktree still shows the pin and the first no longer shows the file.
