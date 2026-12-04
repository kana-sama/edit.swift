# LSP editing commands

Completion, signature help, and document formatting are shared Edit features. Use the same commands and interaction for Solar, ZLS, OLS, and SourceKit-LSP, including the C-family modes that SourceKit-LSP serves through clangd. Offer each command when the language server is ready and advertises its capability for the active source.

## Completion

**Complete** (Control-Space) asks the server for suggestions at a single caret. Follow the default [VS Code trigger rules](https://github.com/microsoft/vscode/blob/main/src/vs/editor/contrib/suggest/browser/suggestModel.ts) for new automatic sessions. Quick suggestions start after typing at the end of a word, or after inserting a single character at its start. Skip numeric words and tokens identified as strings or comments. Server trigger characters can request their own suggestions. Backspace can refresh a session for the same word while a prefix remains. With the list closed, deleting the space in `by |rw` leaves it closed.

Match the server's filter text, with identifier prefixes ahead of subsequence matches. When the server has no matching prefix for an unqualified identifier, offer matching words from the current buffer with their source excerpts and a plain replacement of the typed prefix. This keeps identifiers such as `Operation` available when Solar's analysis of an unfinished `Ope` statement reports a parse error and loses access to its symbols.

When Solar cannot complete a member after an unfinished `Enum.` access, offer the members of the visible enum declaration in the current contract or source unit. Use the current syntax tree to find the declaration and insert only the chosen member name.

Place the list to the right of the caret and below its line when space permits. Fit it on the active screen, shifting to the other side or above the caret line when needed. Use a rounded panel with a list and a documentation column on its right. Render the selected item's Markdown or plaintext documentation and resolve it when available. Show brief detail or a source excerpt when that is what the candidate provides. Keep the caret in the editor and pair the documentation with the selected row as requests finish.

Use Up and Down to move the selection and scroll it into view. Scroll the list with the wheel or trackpad without changing the selection. Use Return or Tab to accept and Escape to dismiss. During the first 200 ms after the list opens automatically, Return dismisses it and inserts a newline. Tab, clicking a row, and Return after navigating the list accept immediately. Apply the initial server edit and additional edits together as one undoable operation. Validate the current document, revision, and caret before inserting. Keep matching rows from the previous response briefly visible during a compatible refresh and suspend acceptance until the current response arrives.

## Signature help and formatting

**Show Signature Help** (Control-Shift-Space) opens a card at a single caret. Also request help on the server's trigger characters. As in [VS Code](https://github.com/microsoft/vscode/blob/main/src/vs/editor/contrib/parameterHints/browser/parameterHintsModel.ts), refresh an active card after edits and caret movement, pass the previous signature to the server, and keep it visible while the new request is pending. Emphasize the active parameter using the returned UTF-16 label offsets or the ordered parameter labels. Dismiss it when the current reply has no signatures, on Escape, on a mouse click in the editor, or when the editor loses focus.

**Format Document** (Option-Shift-F) formats the current buffer using the language server's formatter and project settings. Apply the response as one Undo action and retain caret positions across whitespace changes. When formatting removes trailing whitespace from a line that keeps its line ending, a caret in the removed whitespace moves to the end of that line. Discard replies superseded by a buffer change, server restart, or file switch. Offer document formatting outside Focus so the server can edit the whole document. Use the ordinary save flow for disk writes.

The commands appear in Edit and Control. Capabilities and results follow the currently installed language server. [LSP checklist](../../lsp-checklist.md)

## Acceptance

In an optimized agent build, type `@Enu` and `playdate.graph` in Zig. Check that matching suggestions stay visible after the trigger and each letter. Confirm that the list refreshes on Backspace and Return replaces the prefix after the grace period. Press Return as soon as a fresh automatic list opens and check that it inserts a newline. In Lean, delete the space in `by |rw` with the list closed and check that it stays closed. Hold a signature response while editing an argument and confirm that the current card stays visible and that navigating to another argument changes the active parameter.

Run `./script/check --only lsp-editing` with compatible ZLS, OLS, and SourceKit-LSP toolchains. Complete a prefix, view the item documentation, select the second parameter, format, and undo in Zig, Odin, Swift, and C. In a long Zig member list, scroll to the last row and use Down and Up to verify that each selected row comes into view. Run `./script/check --only lsp-solidity` with Forge for editing commands and Solar's incomplete-statement recovery. With a disposable BarterLend copy in `EDIT_SOLIDITY_CHECK_PROJECT`, type `Ope` before the `return` in `LeverageRouter.sol`, wait for the error and completion, then dismiss and reopen the list. Accept `Operation`. Try `Operation.` before the same `return` with and without a semicolon. Verify that both list the enum values and that accepting a value completes only the member access.
