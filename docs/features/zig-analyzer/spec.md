# Zig language server selection

Open **Language Servers** in the document header and choose **ZLS** or **zig-analyzer** from the Zig row. ZLS is the default. The selected server owns that window's Zig requests, status, progress and Start, Stop and Restart controls. The selector is available over any file in a recognized Zig project, including when the server is stopped or its executable is missing.

Edit remembers the choice for the opened folder, including nested projects. For a standalone file the preference belongs to the discovered Zig project root. Other windows on the same workspace adopt the change. Each server retains its own saved Stop state. Changing the selection ends the previous connection and opens the current buffer, including unsaved edits, on the newly selected server if enabled.

## Protocol and presentation

Find the selected executable in the login-shell PATH or use its [folder settings](../folder-settings/spec.md) override. Launch zig-analyzer over standard input and output in the Zig project root. Send the workspace folder and UTF-16 positions. Identify Zig source as `zig` and ZON as `zon`. Synchronize buffer changes, report saves and forward relevant workspace file changes. A missing or failed executable leaves the selected server visible with its status and controls. [Server setup](https://github.com/jinzhongjia/zig-analyzer/blob/v0.5.2/docs/editors.md)

Use Edit's existing capability-gated navigation, references, document highlights, document and workspace symbols, rename, completion, signature help, formatting, diagnostics, semantic tokens and progress. Render the analyzer's Markdown or plain text directly in the ordinary selectable hover popover. Preserve its code fences, headings, paragraphs and order. The structured Zig hover presentation belongs to ZLS.

## Verification

Run `./script/check --only lsp-zig-analyzer` with both servers on PATH. The check exercises the native selector, switching across windows, recovery from a missing executable, editing requests, published diagnostics, the live hover, and restoration after relaunch. An optional PNG path captures the analyzer's hover. Run `./script/check --only lsp` for the existing ZLS interactions.
