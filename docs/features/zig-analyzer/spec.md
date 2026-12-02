# Zig language server selection

Open **Language Servers** in the document header and click the Zig provider name or its trailing chevron. The Zig card shows a **Zig language server** picker with **ZLS** and **zig-analyzer**. Mark the selected provider with a checkmark and give it keyboard focus. The other server cards stay in place with their controls available. Choosing a provider returns to the Zig card overview. **Back** or Escape returns to the overview with the current choice intact. Return keyboard focus to the provider name.

The full width of each provider row accepts a click, including its logo, empty space and checkmark. Pressing in the row and releasing outside it cancels the choice.

ZLS is the default. The selected server owns that window's Zig requests, status, progress and Start, Stop and Restart controls. The picker is available over any file in a recognized Zig project, including when the server is stopped or its executable is missing.

Edit remembers the choice for the opened folder, including nested projects. For a standalone file the preference belongs to the discovered Zig project root. Other windows on the same workspace adopt the change. Each server retains its own saved Stop state. Changing the selection ends the previous connection and opens the current buffer, including unsaved edits, on the newly selected server if enabled.

## Protocol and presentation

Find the selected executable in the login-shell PATH or use its [folder settings](../folder-settings/spec.md) override. Launch zig-analyzer over standard input and output in the Zig project root. Send the workspace folder and UTF-16 positions. Identify Zig source as `zig` and ZON as `zon`. Synchronize buffer changes, report saves and forward relevant workspace file changes. A missing or failed executable leaves the selected server visible with its status and controls. [Server setup](https://github.com/jinzhongjia/zig-analyzer/blob/v0.5.2/docs/editors.md)

Use Edit's existing capability-gated navigation, references, document highlights, document and workspace symbols, rename, completion, signature help, formatting, diagnostics, semantic tokens and progress.

Use the [Zig hover layout](../lsp/spec.md#hover) for analyzer declarations. Show the syntax-highlighted signature first and the Markdown documentation directly below it. Below the divider, label each field supplied by the analyzer. Show size, alignment and field offset in bytes, fully qualified names and error sets as Zig code, and inference sources with their clickable locations. Keep an embedded file’s path, size and literal preview together. For builtins and generic instances, keep the inferred result or alternative declaration with its own fields and documentation. Show a configuration setting’s default and example when provided. Preserve plain text and unfamiliar Markdown in the selectable popover.

## Verification

Run `./script/check --only lsp-zig-analyzer` with both servers on PATH. The check exercises the inline provider picker, switching across windows, recovery from a missing executable, editing requests, published diagnostics, the live hover, and restoration after relaunch. An optional PNG path captures a live struct hover with its documentation, size and alignment. Run `./script/check --only lsp` for the existing ZLS interactions.
