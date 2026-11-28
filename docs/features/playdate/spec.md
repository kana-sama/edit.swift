# Playdate panel

Use a USB-connected Playdate from the editor window while a shell builds the game. The trailing or bottom panel has a native title menu with Terminal first and Playdate second. Both modes share the dock position and divider. View → Toggle Playdate and Command Mode reveal or hide Playdate. The terminal shortcut still focuses the shell. Switching modes leaves shells, terminal splits and the build watch running in the current folder.

Playdate displays the current console screen even before a game is chosen. Read its 400 × 240 monochrome framebuffer directly over USB and scale it with nearest-neighbor sampling. Show the directional pad, A, B and Menu alongside the screen and a selectable live log below. Clicking the display or controls takes keyboard focus. Forward arrows, A, B and Escape while the controls have focus. Release held buttons when focus leaves the controls. The buffer, path field and shell keep their ordinary keyboard behavior.

Choose a compiled .pdx package or specify the build output path. Remember it with the window’s folder context. On selection, copy a complete device build to Games on the connected Playdate and run it. Watch the package and its contents, including when a build tool replaces the whole directory. Coalesce writes, wait for a usable build, upload the newest pending revision and relaunch it. Surface build, transfer and device errors in the panel. The shell owns the build command. While the shell is visible the selected game stays watched and its logs continue to arrive. Switching folders or closing the window ends that context’s watch and releases its device.

Deployment uses the Playdate’s USB data disk. Finish copying and verifying the game before ejecting, reconnect to the same device and launch the installed build. Keep unrelated games intact. A missing device or unfinished build can become ready after the panel opens.

## Acceptance

Switch a running terminal to Playdate and back in each dock position. Verify the same shell remains alive. With a connected device, choose a compiled game, receive its first frame and log, and drive it from both the keyboard and the panel buttons. Replace the selected build from a terminal watch and verify the updated game starts and emits its own startup log without another click. Disconnect and reconnect the device, reopen the folder and restore the saved path. Native checks use isolated windows and disposable builds.
