# Lean 4

Open a Lean proof, move the caret through the tactics, and inspect the hypotheses and target beside the source. The reference is the official Lean 4 extension for VS Code, version 0.0.240. [Extension manual](https://github.com/leanprover/vscode-lean4/blob/master/vscode-lean4/manual/manual.md)

## Editing

Recognize `.lean` files, including `lakefile.lean`, and offer **Lean 4** in Change Language Mode. Use the bundled Tree-sitter grammar while typing, including when the language server is stopped. Default to two spaces where indentation cannot be inferred. Return after a tactic bullet and its text indents the next line. Toggle line comments with `--`. Highlight Lean code fences in Markdown. Show the extension’s file glyph for Lean in both macOS appearances. Match Unicode delimiter pairs such as `⟨…⟩`, `⦃…⦄`, and `‹…›`. Typing an opening delimiter around a selection surrounds the selected text. Literal text in interpolated strings keeps its string color, while code inside `{…}` uses Lean highlighting and bracket matching. [Lean language configuration](https://github.com/leanprover/vscode-lean4/blob/master/vscode-lean4/language-configuration.json)

After typing a backslash in Lean mode, type a symbol abbreviation. Complete a unique spelling immediately. Tab completes the shortest matching spelling, and typing a character that ends the abbreviation commits the symbol and continues typing. Place the caret between matched delimiters for abbreviations such as `\<>`. Undo restores the typed spelling. Use the extension’s ordered Unicode table, including its cursor placeholders. [Lean Unicode input](https://github.com/leanprover/vscode-lean4/tree/master/lean4-unicode-input)

## Language server

Use the installed Lean toolchain for named, editable files. Discover the project from `lakefile.toml`, `lakefile.lean`, or `lean-toolchain`. Use the owning project’s toolchain when navigating into a dependency under `.lake/packages`. Start `lake serve --` in a Lake package and `lean --server` for a standalone file. Use Edit’s shared server status, workspace Start, Stop and Restart, and the editor features advertised by the server. Send the current buffer, including unsaved changes. [LSP checklist](../../lsp-checklist.md#lean-4)

## Lean Infoview

When opening the first Lean source for a folder in a window, show **Lean Infoview** on the right and keep the editor focused. Respect a restored frame’s placement and visibility. **Toggle Lean Infoview** in View or Command Mode shows or hides its panel. In a Lean document the shortcut is Command-Shift-Return. A frame can also be chosen, split, moved, closed and restored in either panel through the usual frame controls. When creating a frame, use an available empty frame or a new space and keep existing contents. [Panel spaces](../panel-spaces/spec.md)

Show the filename and one-based caret position with its tactic state, local hypotheses, expected type, and messages for that line. Distinguish a completed proof from a position outside a tactic. **All Messages** lists the current file’s diagnostics, including warnings, errors and the informational output of commands such as `#check`. A message location takes the editor to its source range. Each frame can pause its displayed report independently.

Share requests across visible frames of the same window. Debounce caret movement and discard replies superseded by a change of position, edit, file, or server generation. Keep the last report and its location together briefly while a new result is pending. Disable stale location links, and show a pending state when the wait exceeds 350 ms. Clear a different document’s proof immediately when its replacement is installed. A non-Lean document shows an invitation to open a Lean file. An untitled Lean buffer asks to be saved. Stopping or failing to start the server displays its status in the frame. Read tactic and term reports through Lean’s plain goal protocol. [Lean protocol](https://github.com/leanprover/lean4/blob/v4.36.0/src/Lean/Data/Lsp/Extra.lean)

## Acceptance

Run `./script/check --only lsp-lean` with Lean and Lake on PATH. Open a project proof and a standalone proof. Inspect an open goal, a completed goal, a term, and a `#check` message. Check Unicode conversion and Undo, a held goal reply, the first presentation after switching to a text file, and Stop and Start. An optional screenshot path captures the frame beside its proof.

Run `./script/check --only syntax` for the first edited and settled frames with LSP off, and `./script/check --only terminal` for frame selection, layout, and restoration.
