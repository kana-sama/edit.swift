# Document header

The [native glass header](../../design.md#document-header) shows the file icon and filename with a compact column to their right. Stack the directory above the caret position, left-aligned in the same 9 pt secondary text. Center the column vertically beside the filename within the existing toolbar height. If only one value is visible, center that line. Hide the column when both values are absent.

In a folder window, show the parent directory relative to the open folder and omit it for files at the root. For standalone files and files outside the open folder, use the absolute directory, abbreviated with `~` under the home directory. The filename and path tooltips show the full file path. Omit the directory for untitled documents and scratches.

Show the active end of the primary selection as `line:column`. Both numbers start at 1. Count logical lines and user-perceived characters, with each tab counting as one character. Keep the position current during editing and navigation, including when restoring a selection or using multiple carets. Show it on text surfaces, including read-only source, and hide it in rendered Markdown and other file previews.

Keep the filename readable as the window or its sidebars resize. Cap the path width, truncate its beginning to preserve the directories closest to the file, and hide it when too little of it fits. Keep the coordinate pair whole while space allows. The path and coordinates yield before the filename and existing header controls. Keep outgoing metadata with its content during a document switch, and show the incoming metadata with the new presentation and its restored selection.

Click the filename in the source editor to open [file indentation settings](../smart-typing/spec.md#file-indentation). Secondary click opens the sibling-file menu when the document has a file path.

## Acceptance

- Open a nested file in a folder window, a file at its root, and a file outside it. Check the directory beside each filename and the full path on hover. Resize the editor pane in both directions while a long path is visible.
- Move the primary caret through multiple lines, select backward across characters, and add a second caret. Check a line with a tab and composed characters, the empty line after a final newline, and the position after an insertion. Toggle Markdown Preview and check the position on return to the source.
- Hold a switch between two documents with different paths and positions. Verify that the outgoing path, filename, and position match the visible buffer while the destination is pending and that the destination metadata matches its restored position on the first frame.
