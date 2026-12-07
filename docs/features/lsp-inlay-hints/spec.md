# Inlay hints

Edit shows inferred types, parameter names and other labels at the positions supplied by a language server. The labels sit on compact, softly rounded gray backgrounds and share the baseline of the code. Edit reserves the width of each label, with zero added spaces on either side. TextKit wraps the displayed line within the editor. Selection, occurrence highlights, search highlights and bracket outlines stay on the source glyphs. The buffer, selection offsets, copied text, saved file and Undo history use the source text.

**View → Toggle Inlay Hints** and the same switch in **Command Mode** enable or disable the labels. They are enabled by default. Edit remembers the choice for the open workspace and shares it across its windows. Standalone files share a separate preference. The switch is independent of semantic highlighting.

Edit sends [`textDocument/inlayHint`](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.17/language/inlayHint.md) to the first ready provider that advertises it. For Zig this prefers zig-analyzer and can fall back to ZLS. Edit reads both forms of label, trims surrounding whitespace and keeps the server's order at a shared position. Labels are read-only.

For Zig, hide a parameter hint if its name appears in an identifier and accounts for more than half of the argument expression, such as `solve:` before `solve1`. Hide `gpa:` when the argument contains an identifier with `alloc`. Show explicit error sets as `error{...}`. Keep short generic names such as `ArrayList(u64)` and abbreviate the arguments of a generic application longer than 30 characters, such as `*Custom(...)`.

An edit hides the hints on its logical line starting with the first edited frame. They return when the caret leaves that line. Moving through an unedited line or selecting text keeps its hints visible. Edit batches requests after typing and handles server refresh requests. Hints at surviving offsets on other lines can remain for up to 750 ms during a refresh. Edit discards superseded responses and removes the visible hints when their provider goes away, the switch is turned off, or the buffer is replaced. During a pending file switch, the outgoing hints stay with the outgoing file.

Run `./script/check --only lsp-inlay [screenshot-path]` with zig-analyzer on PATH to exercise the native editor with inferred types and argument names, highlight bounds on both sides of a label, the workspace preference, unsaved changes and Undo, and a held file switch.
