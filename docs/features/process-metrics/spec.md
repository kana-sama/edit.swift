# Edit and language server process metrics

Place **Edit** first in a two-column grid in the [Language Servers popover](../lsp/spec.md#header-and-controls). Give it the app icon and the same header and action layout as the server cards. Its header has no status or description. Place [Hot Swap and Restart](../restart-edit/spec.md) in the bottom row, with Hot Swap first. The Edit card covers every window in the current editor instance and all descendants, including shells, commands, language servers and their helpers. Each server card shows the process of that server in the current window and its descendants.

Show CPU as an average over the sample interval. A fully used logical CPU counts as 100%, so a process tree can exceed 100%. Count work from processes still present at the end of the interval. Show memory as the sum of each sampled process's physical memory footprint. Show a dash when a process is unavailable or CPU has no previous sample. Clear a server's history if its process changes.

Stack CPU above RAM to the right of the title. Give each current value a matching scale underneath. The CPU scale fills at 100% and the numeric value still shows higher readings. The RAM scale shows the fraction of the current Edit total. A missing value leaves its scale empty.

Draw recent CPU and RAM readings as faint, separate lines across the card header, with teal for CPU and purple for RAM. The history traces use their own vertical ranges to show changes over time. Keep them behind the title and the current readings. Preserve the position of labels and actions as values change. Scroll within the popover when the cards exceed the available height.

Use one sampler for the running editor. Warm it up at startup, sample off the main thread and refresh every five seconds. Show cached measurements in the first presented frame. When a running process has no CPU measurement yet, collect two readings a quarter of a second apart before opening. Retain values and history when the popover closes and pause updates to its views until it reopens.

## Acceptance

Run `./script/check --only process-metrics` in the isolated test app. Verify that the Edit total includes the resources used by a child and a grandchild, and that the live server card shows only its subtree. Check the two columns, the Edit icon, and both actions. Inspect the metrics at the first presentation and on reopening. Verify that stopping a server clears its measurement and dismissing the popover keeps the last Edit reading.
