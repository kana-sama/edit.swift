# Unicode input

Click the file icon in the [document header](../document-header/spec.md) and toggle **Unicode input**. It defaults to on in Lean 4 and off in every other language mode. Until the first explicit choice, follow the current language mode, including manual language changes. Switching input off cancels a pending abbreviation and leaves its spelling in the text. The switch does not change the language mode.

Remember an explicit choice for this file across language changes, reopening, relaunching and moves in Worktree. Apply it to other open views of the file. An untitled draft keeps its choice through recovery and its first save. Save As from a named file uses the destination’s setting.

When enabled, type a backslash followed by a Lean abbreviation such as `\alpha` for `α`. Complete a unique spelling immediately. Tab completes the shortest matching spelling, and typing a character that ends the abbreviation commits the symbol and continues typing. Place the caret between matched delimiters for abbreviations such as `\<>`. Undo restores the typed spelling. Use the extension’s ordered Unicode table, including its cursor placeholders. [Lean Unicode input](https://github.com/leanprover/vscode-lean4/tree/master/lean4-unicode-input)

## Verification

Use `./script/check --only files` to check the switch, independent file settings, draft recovery, first save, moves, literal input in Lean and conversion in Plain Text. Use `./script/check --only lsp-lean` for native key events, Tab, delimiters and Undo in Lean.
