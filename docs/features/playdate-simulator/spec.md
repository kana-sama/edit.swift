# Playdate Simulator prototype

**View → Open Playdate Simulator (Prototype)** opens a movable auxiliary window attached to the current Edit window, including in full screen. The same command is available in Command Mode (⇧⌘P). It works in an untitled window. Invoking the command again brings the existing panel to the originating editor.

The panel starts Panic’s installed Playdate Simulator at the SDK’s system Launcher. The owner can browse the menu and open a built-in application such as Settings. Edit supplies a temporary simulator profile and disk for each session. Closing the panel, closing its parent, or quitting Edit ends that session.

The panel displays the live LCD and provides a clickable D-pad, A, B and Menu. The arrow keys move, S presses A, A presses B, and Escape opens the system menu. Keys work while the panel has focus. Clicking back into the editor releases held buttons and resumes editing. ⌘W closes the focused panel.

## Integration

Discover the SDK from `PLAYDATE_SDK_PATH`, the SDKRoot in `~/.Playdate/config`, the standard developer directory, or the Homebrew SDK location. Launch a separate instance in the background. Capture its main window with ScreenCaptureKit and forward key-down and key-up events to its process. At 1× zoom, identify the 400 × 240 LCD by the two simulated device colors. When the captured layout cannot be recognized, display the complete simulator window.

macOS asks for Screen & System Audio Recording access to show the simulator and Accessibility access to forward input. A failed start shows the reason and a retry button in the panel. [Playdate Simulator controls](https://help.play.date/manual/simulator/) · [ScreenCaptureKit single-window capture](https://developer.apple.com/videos/play/wwdc2022/10155/)

## Acceptance

Open the command from an untitled editor in full screen. Browse the launcher with the arrow keys, click A to open a system app, and click Menu to reach its Home action. Return focus to the editor and type. Reopen the command and close the panel with ⌘W. The editor should stay in the same Space throughout.

Run `./script/check --only playdate` to verify the menu, command palette, panel lifetime, and input inside an isolated Edit instance.
