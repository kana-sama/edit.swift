# Odin Language Server

Edit starts Odin Language Server (OLS) for named, editable Odin files. It finds the first `ols` executable on the same PATH used for ZLS, including the login shell's PATH for Finder and Dock launches. The OLS card shows **Not on PATH** when the executable is missing. Use a compatible Odin toolchain and OLS installation. [OLS installation and configuration][ols]

For an Odin file, use the nearest `ols.json` within the opened folder, or the opened folder for loose sources. When opening a file on its own, search its parent directories for `ols.json` before falling back to the file's directory. An opened folder with an Odin project keeps the OLS card available on non-Odin files. Initialize the server with the discovered root so OLS can load workspace collections and settings. Restart OLS after changing its configuration.

Use the shared server card for OLS status and its Start, Stop and Restart actions. A window reuses its OLS connection between files in the same project. Closing the window or changing root ends the previous connection. Stop is remembered independently for OLS in the current workspace and applies to its other windows. [Language Servers controls](../lsp/spec.md#header-and-controls)

Use the existing **Go to Definition**, **Find All References**, **Hover**, occurrence highlighting, document and workspace symbols, and **Rename Symbol** actions when OLS advertises the relevant capability. Send Odin buffers as `odin` and synchronize unsaved edits before requests. Use UTF-16 positions and preserve reserved characters in OLS file locations during navigation and rename. Forward changes to Odin files in the project so OLS can refresh its index.

Use [completion](../lsp-editing/spec.md#completion) for OLS postfix operations. Choosing `for` after `input.` or `input.fo` replaces the expression, dot and typed prefix with the loop supplied by OLS. Keep the line's indentation, use the document's indent unit and line endings, and place the caret inside the block. Use the default binding names for map iteration. Apply the same behavior to `switch` blocks and put the caret at the missing argument in calls such as `append`. Undo restores the original expression and caret in one step.

After a save or autosave writes the current revision, send `textDocument/didSave` with the text when requested by OLS. Display [diagnostics](../lsp-diagnostics/spec.md) from both the parser and the compiler. OLS controls when to run the compiler through its project settings. By default it checks the saved package on save.

Ask OLS for semantic tokens by default and respect a workspace `ols.json` setting of `"enable_semantic_tokens": false`. Full-file semantic tokens augment [Tree-sitter highlighting](../odin/spec.md) through the existing LSP Highlighting toggle.

Show an OLS signature in the same selectable code block as a Zig declaration, with Odin syntax colors. Render the following documentation as Markdown, including inline code, links, fenced examples, and tables with aligned rows and columns. Preserve authored line breaks. When a top-level paragraph pads three or more label and value pairs to a shared column, align their values with a tab stop so the column survives proportional fonts and wrapped values. Give the labels slightly less emphasis than their values. The naming rules in `base:runtime` use this layout. Show indentation-based examples attached to top-level prose as code, including the format verbs in the `core:fmt` package hover. Ignore an OLS hover range that does not contain the hovered character and anchor the card to the hovered word.

## Acceptance

Run `./script/check --only lsp-odin` with OLS on PATH. The hidden native fixture checks package hovers opened by pointer events over the `core:fmt` and `base:runtime` imports. It verifies the signature, inline code, indented examples, authored line breaks, aligned naming values, table columns, and scrolling. It also covers a nested workspace, a path with reserved characters, an emoji before the queried identifier, semantic paint, and the source and destination frames of cross-file navigation. With both highlighting layers enabled, type in a procedure and undo the edit. Check that `core:` keeps its string color and `fmt` its namespace color in the first frame and as the layers refresh in either order. Edit `scanner` inside `import "core:text/scanner"` and hold the OLS response. Check that the whole package name keeps its namespace color as its length changes and that `core:text/` keeps its string color. Command-click either part of the import and verify that the package files are selectable. Choose `fmt.odin` and verify its title, contents and caret position. The fixture checks rename in the open buffer and a closed file, indexing a subsequent external change, and reloading the project settings on restart.

In the same OLS check, choose postfix completions with the keyboard for a string, a map and a dynamic array. Verify the resulting source, caret and Undo with both an empty and a partially typed prefix.

Run `./script/check --only lsp-diagnostics` with Odin and OLS on PATH. Save a procedure with two local declarations of `input` in the same scope. Verify that the second declaration is underlined and that saving the correction clears the error.

[ols]: https://github.com/DanielGavin/ols#installation
