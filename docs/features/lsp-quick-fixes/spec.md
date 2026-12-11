# Diagnostic quick fixes

For a visible error or warning with an applicable language-server fix, place a small **Quick Fix** button immediately after the source and any **Run test** button, before the diagnostic message. Keep the source, gutter width and row height stable. Include the button in horizontal scrolling and hide it when it cannot fit alongside wrapped code.

Clicking the button opens a native menu with the server-provided title of each fix, including a single available fix. List preferred fixes first and expose the titles as a tooltip. Choosing a title applies that fix's edits together to the open buffer and maps the existing selections. Dismissing the menu preserves the source and selections. One Undo restores the original text and selections.

Request `textDocument/codeAction` for visible diagnosed rows from a server advertising support. Send its original published diagnostics, including opaque data, with the requested `quickfix` kind. Show a button only for a complete edit applicable to the current document revision. Validate every URI, version and UTF-16 range and check for overlapping edits. Commands, resource operations and multi-file actions require additional client workflows. Hide these actions in their entirety. Retire old buttons and menu choices on document edits, report replacement and server restart.

The isolated `./script/check --only lsp-diagnostics` check opens a Zig file containing a never-mutated variable and verifies the real ZLS fix's position. It opens the menu, inspects the single title, dismisses the choice, reopens it and applies the fix. It checks the resulting source, stale menu actions and clicks, Undo, Redo and the disappearance of the fixed diagnostic.
