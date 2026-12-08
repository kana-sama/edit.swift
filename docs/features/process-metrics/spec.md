# Edit, terminal and language server process metrics

Place **Edit** and **Terminals** in the first row of a two-column grid in the [Language Servers popover](../lsp/spec.md#header-and-controls). Give Edit the app icon and the same header and action layout as the server cards. Place [Hot Swap and Restart](../restart-edit/spec.md) in the bottom row, with Hot Swap first. Give Terminals a terminal icon and a full-width **Stop** button.

**Stop** closes the terminal sessions in all Edit windows, including hidden panels, other spaces and running Tests. Leave empty frames in their places and preserve the panel layouts and completed Tests output. Keep the popover available to see the updated usage. Disable Stop when there are no sessions to close.

Measure the current Edit instance and its process tree. Attribute the roots of all terminal sessions and their descendants to **Terminals**. Include hidden panels, unselected spaces, and terminal commands and runs from every window. Attribute every language server and its descendants to its own group. Show individual server cards for the current window. Attribute the remaining process tree to **Edit**, including work inside the editor process such as terminal rendering. The sum of the shown cards covers Edit and Terminals across all windows plus the current window's servers. With no running terminals, show zero terminal usage.

Show CPU as an average over the sample interval. A fully used logical CPU counts as 100%, so a process tree can exceed 100%. Count work from processes still present at the end of the interval. Show memory as the sum of each sampled process's physical memory footprint. Show a dash when a process is unavailable or CPU has no previous sample. Clear a server's history if its process changes.

Stack CPU above RAM to the right of the title. Give each current value a matching scale underneath. The CPU scale fills at 100% and the numeric value still shows higher readings. The RAM scale shows the fraction of the sum of the visible cards. A missing value leaves its scale empty.

Draw recent CPU and RAM readings as faint, separate lines across the card header, with teal for CPU and purple for RAM. The history traces use their own vertical ranges to show changes over time. Keep them behind the title and the current readings. Preserve the position of labels and actions as values change. Scroll within the popover when the cards exceed the available height.

Use one sampler for the running editor. Warm it up at startup, sample off the main thread and refresh every five seconds. Show cached measurements in the first presented frame. When a running process has no CPU measurement yet, collect two readings a quarter of a second apart before opening. Retain values and history when the popover closes and pause updates to its views until it reopens.

## Acceptance

Run `./script/check --only process-metrics` in the isolated test app. Verify that terminals in two windows contribute their complete subtrees to Terminals, including while one panel is hidden. Check that the shown cards account for the process tree with the other window's server excluded and that the current server card shows its own subtree. Check the first row, the Edit icon, and both editor actions. Inspect the metrics at the first presentation and on reopening. Verify that stopping a server clears its measurement. Click Stop in Terminals and check that both shells and their commands exit, both windows stay open, the button is disabled, and the next reading shows zero terminal usage. Start a fresh session in the same panel. Verify that dismissing the popover keeps the last Edit reading.
