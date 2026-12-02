# Panel spaces

Show a Playdate screen, its live log and a running build terminal together. The window has a leading sidebar with its existing mode picker and two independent panels below and to the right of the document. The right panel spans the height of the window. The bottom panel occupies the width of the exposed document between the open sidebars.

## Showing panels

Toggle Bottom Panel and Toggle Right Panel are available in Command Mode and the View menu. Two buttons at the right of the existing document header perform the same actions and reflect which panels are visible. Each panel remembers its size, spaces and selection. Both can be open at once. Hiding one leaves the other in place. Keep editor content scrolling beneath the glass and preserve its scroll position when the available area changes.

The right panel uses the native trailing inspector, with its space controls in the title bar. The dividers of both sidebars align with the title bar in regular windows and full screen, including when AppKit detaches the toolbar. The bottom panel keeps its chosen height in points. It can shrink to make room for the document and returns to that height when space permits. Restore the right panel's width after entering full screen.

## Arranging a space

Each panel has its own list of spaces. Selecting one displays that space's split tree with its saved divider proportions. Creating a space or showing a panel for the first time presents one empty frame. The terminal shortcut can create a space with a shell directly.

An empty frame offers Terminal, Playdate Preview and Playdate Log. Split Right and Split Down add an empty frame beside the chosen frame and focus the new chooser. Dividers can be dragged and splits can nest. Each frame has a slim header with its title at the leading edge and its menu at the trailing edge.

Drag the header to move the live frame within the current space or into the visible space on the other panel. Dropping on a frame edge splits that side of the target. An empty target can receive the frame in its place. Show the destination during the drag. A cancelled drag leaves both layouts intact. Use Move to Space in the frame menu to send it to an existing space. Moving a terminal preserves its shell, working directory and scrollback. Moving a preview or log preserves its device session.

The space picker lists the titles of its frames in layout order, including each title once. Terminal titles follow the foreground process or the current directory. Two spaces with the same title remain independently selectable. The panel header offers controls to create or delete spaces and to split the focused frame. Deleting a space asks for confirmation before ending its shells.

Close Frame removes the frame and lets its sibling occupy the freed space. A space left without content offers an empty frame. Exiting or killing a shell clears only the contents of its frame. Its header, location and share of the split stay in place. The last frame of the last space remains available as an empty chooser.

## Folder and window sessions

Save both panels with the owning window and folder, including independent visibility, size, ordered spaces, selected space, frame contents and split proportions. Restore a legacy terminal layout in its former dock position, with its terminal history and saved size. Restore the former Playdate view as a preview and log in a space, preserving the selected game and existing terminal spaces. The terminal and Playdate specifications define the lifetimes of shell processes, build watches and device connections.

## Acceptance

- Show both panels from Command Mode. Toggle each from the document header while all three sidebars are open. Check its saved dimensions, the other panel's selection and the editor viewport.
- In a new space put the Playdate preview in the first frame, split right for the log, then split down for a terminal. Resize both dividers. Observe the mirror and log while using the shell. Switch spaces in one panel and keep the other panel visible.
- Drag a running terminal onto the other panel and move it to another space through its menu. Check its process and transcript. Cancel a second drag and check both layouts.
- Exit the shell and check the empty chooser at the same coordinates. Choose another content type there. Close that frame and check that its sibling expands. Repeat on the last frame.
- Save a window with both panels populated. Reopen it, switch folders and return. Verify the layouts and game path, restored terminal history, fresh shells and independence from a second window.
