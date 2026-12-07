# Inlay hints

Show inferred types and call signatures to the right of the code on every applicable row. Draw on the source baseline in a smaller monospaced font. Keep hints outside text layout, after any Run test action and diagnostic message. They never change wrapping, scroll width, line height, selection, hit testing, clipboard contents, file contents or Undo. Carets and selections leave hints visible.

**View → Toggle Inlay Hints** and the same switch in **Command Mode** enable or disable the labels. They are enabled by default. Edit remembers the choice for the open workspace and shares it across its windows. Standalone files share a separate preference. The switch is independent of semantic highlighting.

Use the first ready provider of [`textDocument/inlayHint`](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.17/language/inlayHint.md). Zig prefers zig-analyzer and can fall back to ZLS. Read string and multipart labels. Ask both Zig servers for single-argument calls and zig-analyzer for repeated parameter names. Exclude struct initializer field types on Zig. Only use information returned by the provider. Never request signature help for each call or guess missing parameters.

- Show each inferred binding as `name: type` on its declaration row. Leave explicitly typed bindings alone. For Zig, show explicit error sets as `error{...}` and shorten generic applications longer than 30 characters to `Name(...)`.
- Combine parameter labels with the called name, in source order. For `const y = g(a, b, h(d));`, show separate labels for `y: i32` and `g(name, surname, age: h(gender))` when those names and that type are available. Show independent calls separately. Skip missing names. Use the callee row for a multiline call.
- Highlight the innermost parameter under each caret. Moving from `h` to `d` changes the highlight from `age` to `gender`. Ignore delimiters inside strings and comments using the editor’s syntax data.
- Align adjacent hint rows when the difference between the leftmost and rightmost natural starts is at most 12 source character widths. Break the group at larger gaps. Give up alignment before truncating at the visible edge. Omit a hint if even a short label cannot fit.
- Use the original rounded gray background without a stroke. The plain review variant omits the fill. Both use the same padding, 75% font size and active parameter color. The review bundle setting `EditInlayHintBackground` defaults to true.

Batch requests after typing and handle server refresh requests. Hints at surviving offsets can remain for up to 750 ms during a refresh. Discard superseded responses and remove visible hints when their provider goes away, the switch is turned off, or the buffer is replaced. During a pending file switch, keep the outgoing hints with the outgoing file.

Run `./script/check --only lsp-inlay [screenshot-path]` with zig-analyzer on PATH to check inferred types, nested and single-argument calls, missing names, alignment limits, caret and selection behavior, unchanged source geometry, the workspace switch, unsaved changes, Undo and a held file switch.
