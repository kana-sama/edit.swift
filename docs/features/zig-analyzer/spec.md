# Zig language servers

Edit starts **zig-analyzer** and **ZLS** independently for recognized Zig projects. Both receive the editable Zig or ZON document, including unsaved changes. Discover the nearest project for the current document using the [shared rules](../lsp/spec.md#server-discovery-and-session). Resolve both executables from the login-shell PATH or their respective [folder settings](../folder-settings/spec.md) overrides.

Show a **zig-analyzer** card and a **ZLS** card in **Language Servers**. Both cards remain available over any file in a recognized Zig project. Each shows its own state, reported work and Start, Stop and Restart controls. The header summarizes both states. Save explicit stops per server and workspace, retain them across launches and apply them to peer windows. For standalone files the stop belongs to the discovered project root. Each server can start or fail independently.

## Request priorities

Use the preferred server when it is ready and supports the operation in the current context. Use the other when the preferred server is stopped, starting, unavailable, or lacks that capability. When only one server works, use its own complete results for shared features.

| Feature | Preferred server |
| --- | --- |
| Definition, references and semantic occurrence highlighting | zig-analyzer |
| Document symbols, including ZON, and workspace symbols | zig-analyzer |
| Prepare and apply Rename Symbol | zig-analyzer |
| Completion list, insertion, completion documentation and signature help | zig-analyzer |
| Semantic highlighting and deltas | zig-analyzer |
| Format Document and Format on Save | ZLS |
| Diagnostics and Worktree error markers | zig-analyzer |
| Save notifications | zig-analyzer |

Query workspace symbols through one eligible Zig server alongside the other applicable languages. Keep both phases of rename with the same server and apply one workspace edit. Use one reply for formatting and one semantic legend and delta stream per source session. During a same-buffer provider handoff, retain the current colors while waiting for the replacement, with a 750 ms limit. Clear colors from the outgoing document when the replacement document and title are installed.

Both sessions synchronize the same committed document contents, including unsaved edits. On file switch and Save As, open and close the correct document URI on each session. Cancel or discard responses for an old document, revision or connection. Use UTF-16 positions. zig-analyzer receives language IDs `zig` and `zon`. Send relevant workspace file changes to both sessions to keep their indexes current. Send saves to the preferred provider and to ZLS for a saved `build.zig` so it reloads its own module graph. On ZLS 0.17.0, evict stale closed-file contents on a disk change and refresh the workspace index before the next symbol query.

## Hover

Use the analyzer's declaration, documentation and metadata as the main hover. Below the divider, put the **Type** row from ZLS first, then the analyzer's metadata, and put ZLS's clickable **Links** last. The analyzer's fields include size, alignment, field offset, full name, error sets and links to inference sources. Preserve the analyzer's data for embedded files, builtins, generic instances and settings. Keep plain text and unfamiliar Markdown selectable.

Request both hovers for the same synchronized snapshot. Give ZLS 50 ms after the analyzer responds to complete the initial card. If ZLS is still pending, show the analyzer response with muted `Waiting for ZLS…` text in the **Type** row. Keep its usual padded code block. Sweep a soft highlight from left to right behind the message. With Reduce Motion enabled, show the same text with a still background. Replace the waiting text with the reported type and add **Links** only when ZLS supplies them. Keep the same card, width, anchor side and text selection as the height adjusts, using scrolling when needed. When only ZLS is ready, use its complete [Zig hover](../lsp/spec.md#hover).

## Completion

Take entries, insertion edits and resolved documentation from zig-analyzer. Request ZLS completion data for the same position and use its type information for matching entries, including type aliases and functions returning types that the servers classify differently. Show types next to their names in the left list and as the first code block in the selected item's documentation pane. Update the visible rows in place when the types arrive. When zig-analyzer is the sole provider, use the selected item's resolved type in both places and keep it in that row while the list is open. Resolve and apply the item on the connection that produced it. Discard supplemental data superseded by editing, caret movement, a file switch or a server restart.

Inside the string argument of `@import`, show a wider results list with module or file paths on the right, using the appropriate relative or absolute path where it is available. Size the list to the supplied paths within the available screen area. Use paths from ZLS for matching entries and paths available from the insertion source when ZLS is unavailable. Leave the path of a named module empty when the server provides only its name. Once a directory prefix is present, offer file and directory entries for that prefix. Hide the documentation pane there. Use the normal two-column popup for other completion results.

## Verification

Run `./script/check --only lsp-zig-analyzer` with both servers available. Hold a ZLS hover response and verify that the declaration appears with the Type label, its waiting message and the left-to-right background highlight. Check that Links appears only for a response with links. Release a single Type line and verify that the highlight disappears at the same card height while the card stays anchored and the selection stays in place. Check independent failure, start and stop, synchronized unsaved text and file switches, ZON symbols, completion metadata, and formatting with ZLS stopped. Check that ZLS takes over the shared modes when zig-analyzer is stopped and that independent workspace settings survive relaunch. Use the focused ZLS, language editing, syntax and diagnostics checks for the corresponding shared features. [Agent testing](../../agent-testing.md)
