# Inlay hints

Edit shows inferred types, parameter names and other labels at the positions supplied by a language server. The labels share the baseline of the code, use a secondary text color, and reserve horizontal space in the displayed paragraph. TextKit wraps the displayed line within the editor. The buffer, selection offsets, copied text, saved file and Undo history use the source text.

**View → Toggle Inlay Hints** and the same switch in **Command Mode** enable or disable the labels. They are enabled by default. Edit remembers the choice for the open workspace and shares it across its windows. Standalone files share a separate preference. The switch is independent of semantic highlighting.

Edit sends [`textDocument/inlayHint`](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.17/language/inlayHint.md) to the first ready provider that advertises it. For Zig this prefers zig-analyzer and can fall back to ZLS. Edit reads both forms of label, keeps the server's order at a shared position and uses the server's optional padding. Labels are read-only.

Edit batches requests after typing and handles server refresh requests. Hints at surviving offsets can remain for up to 750 ms during a refresh. Edit discards superseded responses and removes the visible hints when their provider goes away, the switch is turned off, or the buffer is replaced. During a pending file switch, the outgoing hints stay with the outgoing file.

Run `./script/check --only lsp-inlay [screenshot-path]` with zig-analyzer on PATH to exercise the native editor with inferred types and argument names, the workspace preference, unsaved changes and Undo, and a held file switch.
