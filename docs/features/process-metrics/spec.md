# Edit and language server process metrics

Show an **Edit** card above the individual servers in the [Language Servers popover](../lsp/spec.md#header-and-controls). The Edit card covers every window in the current editor instance and all descendants, including shells, commands, language servers and their helpers. Each server card shows the process of that server in the current window and its descendants.

Show CPU as an average over the sample interval. A fully used logical CPU counts as 100%, so a process tree can exceed 100%. Count work from processes still present at the end of the interval. Show memory as the sum of each sampled process's physical memory footprint. Show a dash when a process is unavailable or CPU has no previous sample. Clear a server's history if its process changes.

Sample off the main thread while the popover is visible. Read memory on opening and take the first CPU reading a quarter of a second later. Then refresh both values every five seconds. Show recent samples as faint graphs behind the labels. Preserve the position of labels and actions as values change. Scroll within the popover when the cards exceed the available height. Pause collection when the popover closes.

## Acceptance

Run `./script/check --only process-metrics` in the isolated test app. Verify that the Edit total includes the resources used by a child and a grandchild, and that the live server card shows only its subtree. Verify metric labels for a stopped server. Close the popover and verify collection stops.
