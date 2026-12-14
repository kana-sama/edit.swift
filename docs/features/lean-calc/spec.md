# Lean calc alignment

While editing a Lean proof, keep consecutive single-line equality steps in a `calc` block aligned. A blank line starts a separate group. Include an initial equality on the `calc` line or the following line, including when the declaration and proof share a line as in `:= calc a + b = c := h`. Leave a starting expression without an equality unchanged, as in `:= calc enc k m_1 ^^^ enc k m_2`.

Align the leading `_` placeholders, the `=` signs, the right-hand expressions, the `:=` signs and the proofs. Adding or removing spaces on either side of an operator in any row changes that gap for the whole group. Preserve the extra padding that shorter expressions need. Growing or shortening an expression adjusts padding to the widest expression in its column while retaining the gap beside the widest one. Ignore operators inside nested terms and proofs.

Apply the spacing change together with the single-caret edit. Keep the caret at the edit. Undo and Redo restore both text and selection. Leave unrelated lines, comments, line endings and other languages alone. Alignment works without a language server.

## Acceptance

Run `./script/check --only editor`. Edit spaces on both sides of each operator, including before `:=` in a short row. Grow a short expression past the longest one and shorten it again. Verify a first equality and a standalone starting expression, independent groups across a blank line, Unicode input, and Undo and Redo.
