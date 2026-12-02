# Panel spaces

Show a Playdate screen, its live log and a running build terminal together. The window has a leading sidebar with its existing mode picker and two independent panels below and to the right of the document. The right panel spans the height of the window. The bottom panel occupies the width of the exposed document between the open sidebars.

## Showing panels

Toggle Bottom Panel and Toggle Right Panel are available in Command Mode and the View menu. Two buttons at the right of the existing document header perform the same actions and reflect which panels are visible. Each panel remembers its size, spaces and selection. Both can be open at once. Hiding one leaves the other in place. Keep editor content scrolling beneath the glass and preserve its scroll position when the available area changes.

The right panel uses the native trailing inspector, with its space controls in the title bar. The dividers of both sidebars align with the title bar in regular windows and full screen, including when AppKit detaches the toolbar. The bottom panel keeps its chosen height in points. It can shrink to make room for the document and returns to that height when space permits. Restore the right panel's width after entering full screen.

## Arranging a space

Each panel has its own list of spaces. Selecting one displays that space's split tree with its saved divider proportions. Creating a space or showing a panel for the first time presents one empty frame. The terminal shortcut can create a space with a shell directly.

An empty frame offers Terminal, Playdate Preview, Playdate Log and Tests as native buttons with symbols and visible names. Reflow them into a row, a grid or a column as the frame resizes. When the labels cannot fit, provide the same four choices in one pull-down. At minimum row height, place the pull-down in the header. Split Right and Split Down create an empty frame and focus its chooser. The arrow keys navigate the visible buttons and Return opens the focused type.

Each frame has a slim header showing its type symbol and title. The symbol becomes a grip when the pointer enters the header. Open Frame Actions with the trailing button or a secondary click on the header. The menu can split the frame, change its type in place, move it, or close it. Changing away from Terminal or Tests asks for confirmation before discarding its session and output. A one-point gray border surrounds the entire frame, including the top edge of the uppermost header. When keyboard focus enters a frame, its whole outline takes the system accent color. Adjacent frames share one border and only the part touching the focused frame is accented.

Dragging a divider resizes the frames touching it. All other parallel dividers stay at their positions in the space, including dividers nested on either side. The drag stops when a neighboring frame reaches its minimum along that axis. Allow a row to shrink to 32 points so the header stays accessible and three stacked frames can still be adjusted at the default bottom-panel height. The minimum column width is 72 points. Resizing the whole panel uses the saved split proportions.

A Tests frame displays output from the editor’s Run test action. It can sit beside a shell or a device view and keeps its transcript after the test exits and when the space is restored. [Running a test](../test-codelens/spec.md#running-a-test)

Drag the header to move the live frame within the current space or into the visible space on the other panel. Dropping on a frame edge splits that side of the target. An empty target can receive the frame in its place. Show a compact drag image at the pointer and mark the destination half or replacement frame with an inset accent outline. Label the operation when the target has room. A cancelled drag leaves both layouts intact. Use Move to Space in the frame menu to send it to an existing space or carry it into a new space. Moving a terminal preserves its shell, working directory and scrollback. Moving a preview or log preserves its device session.

The Spaces button opens a native popover for that panel. Its short title includes the current position when there are multiple spaces. The overview shows a grid of miniatures in space order. Match each split’s direction and proportion. Show frame symbols, terminal directories or foreground commands, recent terminal and log text, and the latest available Playdate image. Take the preview from existing content when opening the overview. Opening it preserves the running sessions and device presentation. Scroll the grid for additional rows.

Mark the current space in the grid. Click its miniature to return to the layout, or navigate with the arrow keys and press Return to open the focused space. Escape dismisses the overview. New Space creates and focuses an empty frame. The close control on each miniature and the Delete key act on that space. Confirm before closing a populated space. Closing a background space preserves the active layout. Closing the current space selects a neighbor. Keep a single empty space available when the last populated one closes. Position numbers are local to the panel and follow the current order. The interaction follows Safari’s thumbnail overview. [Safari Tab Overview](https://support.apple.com/guide/safari/ibrwd0cea393/mac)

Close Frame removes the frame and lets its sibling occupy the freed space. A space left without content offers an empty frame. Exiting or killing a shell clears only the contents of its frame. Its header, location and share of the split stay in place. The last frame of the last space remains available as an empty chooser.

## Folder and window sessions

Save both panels with the owning window and folder, including independent visibility, size, ordered spaces, selected space, frame contents and split proportions. Restore a legacy terminal layout in its former dock position, with its terminal history and saved size. Restore the former Playdate view as a preview and log in a space, preserving the selected game and existing terminal spaces. The terminal and Playdate specifications define the lifetimes of shell processes, build watches and device connections.

## Acceptance

- Open the overview on each panel. Create two spaces with identical shell titles and different output, open the intended layout by its miniature and switch back using the keyboard. Cancel a close, then close a background space and verify the selected shell stays in place.
- Shrink an empty frame to a narrow column and a minimum-height row. Choose each content type from the visible controls, change an occupied frame in place and cancel replacing a running terminal.

- Show both panels from Command Mode. Toggle each from the document header while all three sidebars are open. Check its saved dimensions, the other panel's selection and the editor viewport.
- In a new space put the Playdate preview in the first frame, split right for the log, then split down for a terminal. Resize both dividers. Observe the mirror and log while using the shell. Switch spaces in one panel and keep the other panel visible.
- Put Tests beside a terminal. Run a Zig test from the editor while another space has a Tests frame. Check that the visible frame receives the result, keeps the editor focused and restores the transcript after reopening the window.
- Focus an empty frame, a terminal, Tests, the preview and the log in turn. Check all four edges, including the header and any shared divider, then return focus to the editor.
- Stack three frames, drag the lower divider and check that the upper divider stays in place. Repeat with the upper divider, with side-by-side frames and after restoring the space.
- Drag a running terminal onto the other panel and move it to another space through its menu. Check its process and transcript. Cancel a second drag and check both layouts.
- Exit the shell and check the empty chooser at the same coordinates. Choose another content type there. Close that frame and check that its sibling expands. Repeat on the last frame.
- Save a window with both panels populated. Reopen it, switch folders and return. Verify the layouts and game path, restored terminal history, fresh shells and independence from a second window.
