# Playdate Simulator prototype

**View → Open Playdate Simulator (Prototype)** opens a movable auxiliary window attached to the current Edit window, including in full screen. The same command is available in Command Mode (⇧⌘P). It works in an untitled window. Invoking the command again brings the existing panel to the originating editor.

The panel starts Panic’s installed Playdate Simulator at the SDK’s system Launcher. Its own windows stay out of view throughout startup and interaction. The owner can browse the menu and open a built-in application such as Game Library. Edit supplies a temporary simulator profile and disk for each session. Closing the panel, closing its parent, or quitting Edit ends that session.

The panel displays the live LCD and provides a clickable D-pad, A, B and Menu. The arrow keys move, S presses A, A presses B, and Escape opens the system menu. Keys work while the panel has focus. Clicking back into the editor releases held buttons and resumes editing. ⌘W closes the focused panel.

## Integration

Discover the SDK from `PLAYDATE_SDK_PATH`, the SDKRoot in `~/.Playdate/config`, the standard developer directory, or the Homebrew SDK location. Launch a separate instance hidden and wait for its device window to reach full size. Move the device and debug console beyond the desktop before ordering them in the background. The console stays fully outside every display even if a system app reports an error. The transparent bottom-right corner of the device window overlaps one point of a display so WindowServer continues rendering. Recheck placement when the display layout changes.

Read successive 1× snapshots of the device window with ScreenCaptureKit, with one capture in flight at a time. Locate the 400 × 240 LCD inside its bezel, including intermediate shades from the captured image. Keep the panel in its starting state until the LCD contains both ink and paper. Forward key-down and key-up events to the simulator process.

macOS asks for Screen & System Audio Recording access to show the simulator and Accessibility access to position its window and forward input. On a failed start or a paused SDK app, the panel shows the problem and offers to reopen the launcher. Settings in SDK 3.1.2 can pause with a Lua localization error on a fresh simulator disk. [Playdate Simulator controls](https://help.play.date/manual/simulator/) · [ScreenCaptureKit single-window capture](https://developer.apple.com/videos/play/wwdc2022/10155/)

## Acceptance

Open the command from an untitled editor in full screen. Browse the launcher with the arrow keys, click A to open a system app, and click Menu to reach its Home action. Return focus to the editor and type. Reopen the command and close the panel with ⌘W. The editor should stay in the same Space throughout.

Run `./script/check --only playdate` for the commands, panel lifetime, startup geometry and LCD rendering without privacy prompts. Set `EDIT_PLAYDATE_SOURCE_FRAME` to a saved 485 × 459 source PNG from SDK 3.1.2 to include the real menu in this check. With the SDK installed, `./script/check --only playdate-navigation` opens the built-in Game Library with the same controls and checks the result on the temporary disk. It uses existing input access and requires no screen recording. The optional `./script/check --only playdate-live` checks the actual rendered LCD before and after input and checks the desktop for a visible SDK window.
