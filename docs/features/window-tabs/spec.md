# Window tabs

Each tab is a document window with its own worktree, document, undo history, panels and terminals. Use AppKit window groups for selection, reordering, dragging between windows, detaching and closing. Keep the native tab titles, edited indicator, close controls and add button. Show the worktree name or, for a standalone document, its display name.

## Window menu

- **Merge All Windows** groups eligible Edit document windows. **Move Tab to New Window** detaches the selected tab. Use Control-Tab and Control-Shift-Tab for **Show Next Tab** and **Show Previous Tab**.
- **Open New Windows in Tabs** is a checkable item directly after **Merge All Windows**. It starts off and persists across launches. It affects future New Window requests (Shift-Command-N) and [automatic opens](../files/spec.md#open-and-save) that need a new window. With a current document window and the option enabled, add the new document to that window's group. Keep existing groups unchanged.
- The tab bar's plus always creates an untitled tab. Command-N keeps its New Document behavior. Explicit requests for a separate window (Option-open or `edit -n`) keep that destination. An open routed to an existing document selects its tab.

## Header

In a regular window with multiple tabs, place the native tab bar beside the window controls across the remaining width of the compact titlebar. Move the [document header](../document-header/spec.md) and the initial content of each pane down by one row. Return to the single-row layout as soon as one tab remains.

In full screen with the menu bar set to hide, let AppKit reveal the window controls and tabs together at the top edge, above the document header. Use a single opaque background behind the entire revealed row, including the window controls. Its color and width stay the same as either sidebar opens, resizes or closes. Keep the document header and scroll position stationary throughout the reveal. If the system keeps the toolbar visible, give it its own row. When using the [camera area](../document-header/spec.md#camera-area-in-full-screen), always reveal the native tab bar with the window controls, even for one document. The single tab and add button fill the remaining width. Otherwise a single document keeps the inline full-screen controls.

## Session

On quit and restart, remember the order and selection of each group along with its shared placement. Restore the group before showing its selected tab. Request one full-screen transition per group. Independent windows can appear while another group's files are loading. Restore detached windows, old sessions without group metadata and surviving single tabs as separate windows regardless of the new-window preference. If the selected tab cannot reopen, select the first surviving tab.

## Acceptance

- Open Search and the inspector in one tab. Switch to a tab with both closed, open its inspector at a different width and switch back. Each tab keeps its own panel visibility, content and widths, including when the other tab closes.
- Open three windows, merge, detach the middle tab, select the second remaining tab and quit. Relaunch with the preference enabled. Expect two windows, one with the two tabs in order and the other with no tab bar. Repeat with a missing file and with the preference off.
- Enter full screen beside the camera with one document. Reveal the tab, add a second, close it and reveal again. Repeat after merging two windows. With both sidebars open the background must span the window in one color. Exit with one document and check that its single compact row returns.
- Merge in a regular window, enter full screen, close the right tab and add another. Switch back and forth. Check the native reveal on both tabs and the two rows after exiting full screen.
- Toggle the preference and create windows both ways. Verify that plus still opens a tab when the preference is off, and explicit new-window commands stay separate when it is on.
