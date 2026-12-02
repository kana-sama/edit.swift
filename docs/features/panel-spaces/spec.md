# Panel spaces

Show a Playdate screen, its live log and a running build terminal together. The window has a leading sidebar with its existing mode picker and two independent panels below and to the right of the document. The right panel spans the height of the window. The bottom panel occupies the width of the exposed document between the open sidebars.

## Showing panels

Toggle Bottom Panel and Toggle Right Panel are available in Command Mode and the View menu. Two buttons at the right of the existing document header perform the same actions and reflect which panels are visible. Each panel remembers its size, spaces and selection. Both can be open at once. Hiding one leaves the other in place. Keep editor content scrolling beneath the glass and preserve its scroll position when the available area changes.

Each panel gives the available space to its frames or overview. Frame headers hold the split commands. The right panel uses the native trailing inspector. Its toolbar has a Spaces button that opens the overview or returns to the current space. The bottom panel starts directly with its frames. The dividers of both sidebars align with the title bar in regular windows and full screen, including when AppKit detaches the toolbar. The bottom panel keeps its chosen height in points. It can shrink to make room for the document and returns to that height when space permits. Restore the right panel's width after entering full screen.

## Arranging a space

Each panel has its own list of spaces. Selecting one displays that space's split tree with its saved divider proportions. Creating a space or showing a panel for the first time presents one empty frame. The terminal shortcut can create a space with a shell directly.

An empty frame offers Terminal, Playdate Preview, Playdate Log, Tests and [Lean Infoview](../lean/spec.md) as a grid of large buttons. Each button shows its symbol above its name. Fit two rows when possible, wrap longer labels in narrow tiles, and use a single row in shallow frames. When the tiles cannot fit, provide every choice in one pull-down. At minimum row height, place the pull-down in the header. Split Right and Split Down create an empty frame and focus its chooser. The arrow keys navigate the visible buttons and Return opens the focused type.

Each frame has a slim header showing its type symbol and title. Align the type symbol, title and action glyphs along the same visual center. The symbol stays visible when the pointer enters the header. Drag the symbol, title or free space to move the frame. Split Right, Split Down and Close Frame appear beside the trailing Frame Actions button when space permits. As the frame narrows, move Split Down, then Split Right, then Close Frame into Frame Actions, leaving room for the title or content chooser. When both split directions are in a menu, show their icons side by side in a native palette. A single remaining direction keeps its icon and label. A secondary click on the header opens the full menu. Frame Actions also offers Show All Spaces, Frame Type and Move to Space. The Playdate Preview header displays the game path and reserves a trailing folder button for choosing the game.

Changing away from Terminal or Tests asks for confirmation before discarding its session and output. A one-point gray border surrounds the entire frame, including the top edge of the uppermost header. When keyboard focus enters a frame, its whole outline takes the translucent system keyboard-focus tint used by the Playdate screen and other native controls. Adjacent frames share one border and only the part touching the focused frame is accented.

Dragging a divider resizes the frames touching it. All other parallel dividers stay at their positions in the space, including dividers nested on either side. The drag stops when a neighboring frame reaches its minimum along that axis. Allow a row to shrink to 32 points so the header stays accessible and three stacked frames can still be adjusted at the default bottom-panel height. The minimum column width is 72 points. Resizing the whole panel uses the saved split proportions.

A Tests frame displays output from the editor’s Run test action. It can sit beside a shell or a device view and keeps its transcript after the test exits and when the space is restored. [Running a test](../test-codelens/spec.md#running-a-test)

Drag the header to lift the frame out of its space. A miniature of its contents travels at the pointer while its sibling occupies the freed area. Dragging the only frame leaves the panel surface exposed. The expanded layout and the other panel's visible layout accept drops. Dropping on a frame edge splits that side of the target. An empty target can receive the frame in its place. Mark the destination half or replacement frame with an inset accent outline. Label the operation when the target has room. Cancelling or releasing outside a destination restores the original split proportions, contents and keyboard focus. Use Move to Space in the frame menu to send a frame to an existing space or carry it into a new space. Moving a terminal preserves its shell, working directory and scrollback. Moving a preview or log preserves its device session.

Pinch inward over the layout or choose Show All Spaces from a frame’s action menu or Command Mode. The overview occupies the panel body, leaving the editor and the other panel available. It shows a scrollable grid of miniatures in space order followed by a same-size plus tile. The zoom starts at the clicked tile’s on-screen rectangle, including after scrolling and when creating a space from the plus tile. It tracks the same content into its final location. Preserve the panel aspect in the tiles and throughout the transition. A pinch tracks the fingers and settles when released. When a card expands, give its contents keyboard focus once they reach their final position. A key pressed during expansion finishes the transition and reaches the selected frame. Moving focus outside the panel during the transition keeps it there. Reversing a partial pinch or cancelling it leaves the starting space selected. Honor Reduce Motion.

Keep the panel’s native glass visible between the cards while browsing, zooming and refreshing previews. Each miniature and the plus tile have their own solid background.

Show terminal output, log text, device pixels and split proportions for each space. Refresh changed visible thumbnails periodically while the overview is open, including spaces that are running in the background. When panel dimensions change, resize the cards along with the divider and refresh their content at the new dimensions. A restored space can show its saved layout while its first native preview is preparing. Opening the overview preserves the running sessions and device presentation. Keep card names in tooltips and accessibility descriptions.

Mark the current space in the grid. Click a miniature or pinch outward over it to open its layout. The arrow keys navigate the grid and Return opens the focused tile. Escape returns to the current space. The plus tile creates a space and focuses its empty frame. The close control on each miniature and the Delete key act on that space. Confirm before closing a populated space. Closing a background space preserves the active layout. Closing the current space selects a neighbor. Keep a single empty space available when the last populated one closes. Position numbers are local to the panel and follow the current order.

Target 60 frames per second for click transitions, interactive pinch and panel resize. Keep thumbnail updates outside the interactive layout and animation path.

Close Frame removes the frame and lets its sibling occupy the freed space. A space left without content offers an empty frame. Exiting or killing a shell clears only the contents of its frame. Its header, location and share of the split stay in place. The last frame of the last space remains available as an empty chooser.

## Folder and window sessions

Save both panels with the owning window and folder, including independent visibility, size, ordered spaces, selected space, frame contents and split proportions. Restore a legacy terminal layout in its former dock position, with its terminal history and saved size. Restore the former Playdate view as a preview and log in a space, preserving the selected game and existing terminal spaces. The terminal and Playdate specifications define the lifetimes of shell processes, build watches and device connections.

## Acceptance

- Open the overview on each panel. Create two spaces with identical shell titles and different output, open the intended layout by its miniature and switch back using the keyboard. Open and cancel a partial pinch, then pinch outward over a different miniature. Check the rendered first frame after clicking a scrolled card and the plus tile. Watch new output arrive in a background terminal or device card, then resize the panel and check its updated contents. Cancel a close, then close a background space and verify the selected shell stays in place.
- Shrink an empty frame to a narrow column and a minimum-height row. Choose each content type from the visible controls, change an occupied frame in place and cancel replacing a running terminal.

- Show both panels from Command Mode. Toggle each from the document header while all three sidebars are open. Check its saved dimensions, the other panel's selection and the editor viewport.
- In a new space put the Playdate preview in the first frame, split right for the log, then split down for a terminal. Resize both dividers. Observe the mirror and log while using the shell. Switch spaces in one panel and keep the other panel visible.
- Put Tests beside a terminal. Run a Zig test from the editor while another space has a Tests frame. Check that the visible frame receives the result, keeps the editor focused and restores the transcript after reopening the window.
- Focus an empty frame, a terminal, Tests, the preview, the log and Lean Infoview in turn. Check all four edges, including the header and any shared divider, while resizing the frame and the panel, then return focus to the editor.
- Stack three frames, drag the lower divider and check that the upper divider stays in place. Repeat with the upper divider, with side-by-side frames and after restoring the space.
- Drag a running terminal onto the other panel and move it to another space through its menu. Check its process and transcript. Cancel a second drag and check both layouts.
- Exit the shell and check the empty chooser at the same coordinates. Choose another content type there. Close that frame and check that its sibling expands. Repeat on the last frame.
- Save a window with both panels populated. Reopen it, switch folders and return. Verify the layouts and game path, restored terminal history, fresh shells and independence from a second window.
