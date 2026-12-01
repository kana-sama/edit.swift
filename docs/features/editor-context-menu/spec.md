# Editor context menu

Secondary-click or Control-click in the editor to open its native code-editing menu. In plain text the menu contains **Cut**, **Copy**, and **Paste**. These use the same selection, whole-line clipboard behavior, and availability as the editor’s [Edit commands](../editor/spec.md#editing). The editor supplies the menu contents and opts out of macOS context-menu plug-ins and Writing Tools.

When the pointer is over a symbol and its language server is ready, show the supported navigation commands first, followed by Rename in its own group. Clipboard commands follow these groups. Available test commands appear last.

- **Go to Definition** requests `textDocument/definition` and navigates to the returned location. Go Back returns to the clicked symbol as soon as the destination is visible, including while recent-file history is being saved.
- **Find References** runs the [reference lookup](../lsp/spec.md#references-in-the-sidebar) directly.
- **Rename…** opens the [inline symbol name field](../lsp-rename/spec.md) also available with F2. Return submits the new name and Escape cancels.

Symbol commands use the pointer position. Opening the menu leaves the editor’s selection intact. Ignore a menu’s symbol commands if the document or language-server session changes before they run.

## Acceptance

- Open the menu in a plain-text file, over whitespace in a Zig file, and over a symbol after stopping ZLS. Check that each menu contains the three clipboard commands.
- Open the menu over a Zig symbol while the caret is elsewhere. Check the six command titles and run each symbol command. Confirm that the definition, references, and rename field refer to the clicked symbol.
