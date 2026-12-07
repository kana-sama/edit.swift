# Clean up on save

On explicit Save, Save As, or Save as Scratch, remove trailing whitespace from each line and collapse the trailing blank lines to a single line ending. Preserve the line ending immediately after the last content and keep files with no final line ending unterminated. Keep leading and interior whitespace, interior blank lines, and the original line endings of retained lines. For a buffer containing only whitespace, preserve its first line ending if it has one.

Keep whitespace that the current syntax or semantic tokens identify as part of a string literal, including whitespace-only lines and a blank tail inside an unfinished string. Trim normally after a closing delimiter and in comments. Check the current text even outside the viewport, independently of whether syntax colors are shown. Use the active language. If Auto Detect has only found Plain Text, use the destination filename to detect the language. If parsing fails or the buffer changes during analysis, save without applying those deletions.

The [file settings](../document-header/spec.md) switch **Clean up on save** is on by default and can be disabled per file. A named file keeps its setting across reopening, relaunching, and a move in the Worktree sidebar. An untitled buffer carries an opt-out into its first save. Save As uses the current buffer's setting for the write and the destination's setting for later saves.

Apply cleanup after any [language-server formatting](../format-on-save/spec.md), including when an earlier autosave already saved the buffer. The cleaned text appears in the editor, and Undo restores the removed whitespace and the previous selections. Save from Focus, an inline rename, or an editable conflict or diff projection preserves the text associated with that editing session. [Autosave](../autosave/spec.md), **Save Without Format**, and the write before Run Test bypass cleanup.

## Acceptance

- Save text with trailing spaces and tabs, interior blank lines, mixed line endings, and a blank tail. Check the editor, destination bytes, caret and Undo. With no final line ending, verify Save As preserves its absence.
- Save a Zig multiline string on first Save As and an offscreen triple-quoted Python string in a manually selected mode. Verify the bytes inside the strings, cleanup outside them and Undo. Delete a closing Ruby quote and save immediately. Check that the blank tail remains part of the string.
- Run Autosave and Save Without Format on text with trailing whitespace and verify the exact bytes. Follow with regular Save to verify cleanup on a clean buffer. Disable cleanup in the file settings and verify the opt-out applies only to that file and survives reopening.
