# Document header

The [glass header](../../design.md#document-header) presents the open project as a rounded toolbar button. It shows a pointing hand and opens Recent Worktrees on click. Beside it, show the directory with its trailing slash, the file icon, and `filename:line:column` on one line. Set the filename in bold primary text and the directory and coordinates in light-weight secondary text, all at the system title size.

In a folder window, show the parent directory relative to the open folder and omit it for files at the root. For standalone files and files outside the open folder, use the absolute directory, abbreviated with `~` under the home directory. The filename and path tooltips show the full file path. Omit the directory for untitled documents and scratches.

Show the active end of the primary selection as `line:column`. Both numbers start at 1. Count logical lines and user-perceived characters, with each tab counting as one character. Keep the position current during editing and navigation, including when restoring a selection or using multiple carets. Show it on text surfaces, including read-only source, and hide it in rendered Markdown and other file previews.

Keep the filename readable as the window or its sidebars resize. Show the entire path when space permits. Truncate it from the beginning to preserve the directories closest to the file, and hide it when too little fits. Keep the coordinate suffix whole while space allows. The path and coordinates yield before the filename and existing header controls. Keep outgoing metadata with its content during a document switch, and show the incoming metadata with the new presentation and its restored selection.

Click the file icon in the editable source view to open the settings for the current file or untitled buffer. Choose [indent style and tab width](../smart-typing/spec.md#file-indentation) in separate segmented controls. The [Language mode](../syntax-highlighting/spec.md) button shows the current language and opens the searchable language picker. The [Word wrap](../word-wrap/spec.md), [Unicode input](../unicode-input/spec.md) and [Clean up on save](../save-cleanup/spec.md) rows have their labels on the left and switches on the right. Changes apply immediately. Click a filename to choose another file from its directory. Right-click or Control-click the filename or icon for the same commands as its Worktree row. The header targets only the displayed file, even when multiple rows are selected in Worktree. Opening the menu keeps the sidebar in place. Choosing Rename reveals the row and selects its basename. Standalone files offer Open With, Show in Finder, Copy and Copy Absolute Path.

## Glass and window controls

Keep a single 40-point row in the window content, except when using the [camera area](#camera-area-in-full-screen). For grouped windows, follow the [window tabs layout](../window-tabs/spec.md#header). The compact window frame holds the standard macOS buttons. Preserve the row, its glass and the native window transition on entry to full screen. Release the leading space as the buttons leave the window. Keep them hidden until requested and restore their original positions on exit.

For a single full-screen document outside the camera area, reaching the top edge reveals standard AppKit buttons inside the same row. Slide the leading controls with them and keep the trailing toggle fixed. Use an arrow over the window buttons. Keep the buttons still while the green button’s menu is open. Close and Exit Full Screen target the document window. Minimize stays disabled. Show the edited state on Close. Leave hover symbols to AppKit. Honor Reduce Motion, keyboard navigation and VoiceOver.

Only suppress a detached compact frame that contains all three original buttons. If AppKit presents an unfamiliar frame, leave it under system control and omit the inline group.

At the top of the document the center is clear. Fade in the backdrop and its subtle one-pixel bottom edge together over 160 ms when the visible surface scrolls down or the pointer enters the center. Fade out when both conditions clear. Honor Reduce Motion and Reduce Transparency. Track the visible surface after opening or closing an inline diff, switching previews, or restoring a reading position.

Apply the native background blur directly above the live document in the same parent view. Text, the current line, selection and diff colors must move together under the tint. Keep the controls sharp. Fit the backdrop to the exposed editor on every frame of a panel slide. The sidebar material and dividers continue through their headers.

## Camera area in full screen

On a display with a camera cutout and an automatically hidden menu, use the areas on either side of the camera for the glass header. Match the height of the top inset, leaving eight points clear on each side of the cutout. Keep the content, glass, scroll position and header stationary when the system menu and native window controls appear over them. Reveal the [native tab bar](../window-tabs/spec.md#header) with those controls even when only one document is open.

Keep the selected tab at the top edge throughout tab switches and closes, including the transition to a single tab. Carry the menu state and fade across tab switches. Hide the detached toolbar and its hit targets as soon as the menu or toolbar starts hiding. A replacement toolbar must not flash or restart a reveal. A new visit to the edge or keyboard menu navigation may reveal it again. Honor Reduce Motion.

Use the ordinary layout in windows, in Split View, on displays without a cutout, with a permanently visible menu or when the required system interfaces are unavailable. The camera layout uses private AppKit and SkyLight interfaces adapted from [UTM #7885](https://github.com/utmapp/UTM/pull/7885). Keep the hooks in EditHost, check the method signatures before installation and limit frame and menu changes to eligible document windows and their full-screen Spaces.

## Fitting controls

Keep the project button's eight-point insets, the four-point gaps between merge controls and the full arrow hit areas. Use a warning triangle for Conflicts. Size both navigation counters to the displayed total or index and total. Keep the arrows anchored at the trailing edge as the number of digits changes.

With a cutout, shorten the directory before moving the filename. Leave the project on the left when the filename and its icon need to move right. The line and column can cross together without the filename.

1. Shorten Dim and the format selector down to their icons before moving controls.
2. Pack the format selector, Dim, conflict navigation and error navigation individually from the trailing edge. Preserve their order. After each crossing, expand Dim and the format selector independently into free space on their respective sides. Prefer two readable labels. Expanding a label must preserve the visible coordinates and the side of every control.
3. When neither side has room, hide Dim, then the format selector, then conflict navigation and finally error navigation. Restore them in reverse order.

Follow the [panel interaction rules](../panel-spaces/spec.md#showing-panels) throughout.

## Acceptance

- At zero scroll move from text onto each header control from below. Check the pointing hand, the fade over the center and the clear background on exit. Scroll a selection, the current line and added and removed lines beneath the glass. Toggle a gutter diff, scroll to the top and repeat. Check rendered Markdown and file previews.
- In a window and in full screen, click both panel toggles in either order. Keep the toggles pinned, move the titles behind them and keep All spaces in the inspector. Collapse and reopen the sidebar in one divider drag. Verify the whole title. Repeat with the window controls visible.
- Enter full screen with the pointer away from the top. Watch for a flash of the frame or buttons. Reveal the buttons above the window with the sidebar open and closed. Move from text onto the buttons, hold green and enter its menu. Check the cursor, menu position and dismissal. Exit and check the window controls again.
- Relaunch directly into full screen. On the first reveal in the active window, Close and Exit Full Screen should have their active colors without an extra click. Restoring another window behind it must preserve focus.
- Narrow the editor with both panels open. Keep Language Servers, the full filename and the project ahead of Changes. Restore the path and position last. Keep every control within its pane.

- Open a nested file in a folder window, a file at its root, and a file outside it. Check the directory beside each filename and the full path on hover. With Worktree open and closed, resize the window in both directions through the points where the path truncates and disappears. Keep the project at its fitted width whenever it fits beside Language Servers and the filename, including the first layout at each window size.
- Scroll source text under the header. Open the left sidebar, then open the inspector and inspect the first frames of the slide. Compare the glass above the source with both panels open, either panel open, and both closed. Repeat with the opposite order.
- Move the primary caret through multiple lines, select backward across characters, and add a second caret. Check a line with a tab and composed characters, the empty line after a final newline, and the position after an insertion. Toggle Markdown Preview and check the position on return to the source.
- Hold a switch between two documents with different paths and positions. Verify that the outgoing path, filename, and position match the visible buffer while the destination is pending and that the destination metadata matches its restored position on the first frame.
- On a display with a cutout, switch tabs and close siblings during a menu fade. Check for flashes, a black strip, a shifted header or an unintended exit from full screen. Repeat the transition to a single tab, then exit full screen and check the ordinary header.
- Resize both panels in both directions with diagnostics and merge conflicts. Check each crossing and the expansion of the remaining labels. Open and close both panels by keyboard and by click. Verify the counter on intermediate frames of the slide.
