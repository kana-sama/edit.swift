# Initial window

Launching Edit opens one empty, centered AppKit window titled **Edit**. Its initial content area is 720 by 480 points. macOS supplies the appearance, title bar, and close, minimize, and zoom controls. The window can be resized. Closing it or choosing **Quit Edit** exits the application.

The application menu contains only **Quit Edit** (Command-Q) and a disabled label below it showing `rev. <change ID> · <commit ID>`. The build embeds the first 12 characters of each ID so the label identifies the running copy even after another build replaces it on disk. An empty Jujutsu working copy with one parent uses that parent's IDs. Git-only builds show just the commit ID. Builds without revision metadata show `rev. unknown`.

Edit's app icon shows lowercase `edit` on a near-white rounded square. The letters `ed` are blue and `it` are purple. macOS displays the bundled icon in Finder and the Dock.

## Acceptance

- Build from Terminal with the macOS 27 SDK and Swift 6.4.
- Confirm that macOS resolves the bundled Edit icon for `Edit.app`.
- Launch the signed `Edit.app` and confirm that the empty window uses standard macOS chrome and appearance.
- Run `./script/check` to exercise window creation and rendering in a separate app bundle without activating it.
