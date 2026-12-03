# Document header

The [native glass header](../../design.md#document-header) presents the open project as a rounded toolbar button. It shows a pointing hand and opens Recent Worktrees on click. Beside it, show the directory with its trailing slash, the file icon, and `filename:line:column` on one line. Set the filename in bold primary text and the directory and coordinates in light-weight secondary text, all at the system title size.

In a folder window, show the parent directory relative to the open folder and omit it for files at the root. For standalone files and files outside the open folder, use the absolute directory, abbreviated with `~` under the home directory. The filename and path tooltips show the full file path. Omit the directory for untitled documents and scratches.

Show the active end of the primary selection as `line:column`. Both numbers start at 1. Count logical lines and user-perceived characters, with each tab counting as one character. Keep the position current during editing and navigation, including when restoring a selection or using multiple carets. Show it on text surfaces, including read-only source, and hide it in rendered Markdown and other file previews.

Keep the filename readable as the window or its sidebars resize. Show the entire path when space permits. Truncate it from the beginning to preserve the directories closest to the file, and hide it when too little fits. Keep the coordinate suffix whole while space allows. The path and coordinates yield before the filename and existing header controls. Keep outgoing metadata with its content during a document switch, and show the incoming metadata with the new presentation and its restored selection.

Click the filename in the editable source view to open the settings for the current file or untitled buffer. Choose [indent style and tab width](../smart-typing/spec.md#file-indentation) in separate segmented controls. The [Language mode](../syntax-highlighting/spec.md) button shows the current language and opens the searchable language picker. The [Word wrap](../word-wrap/spec.md) and [Clean up on save](../save-cleanup/spec.md) rows have their labels on the left and switches on the right. Changes apply immediately. Secondary click opens the sibling-file menu when the document has a file path.

## Acceptance

- Open a nested file in a folder window, a file at its root, and a file outside it. Check the directory beside each filename and the full path on hover. With Worktree open and closed, resize the window in both directions through the points where the path truncates and disappears. The project button must keep its fitted width on every frame, including the first layout at each window size.
- Move the primary caret through multiple lines, select backward across characters, and add a second caret. Check a line with a tab and composed characters, the empty line after a final newline, and the position after an insertion. Toggle Markdown Preview and check the position on return to the source.
- Hold a switch between two documents with different paths and positions. Verify that the outgoing path, filename, and position match the visible buffer while the destination is pending and that the destination metadata matches its restored position on the first frame.
