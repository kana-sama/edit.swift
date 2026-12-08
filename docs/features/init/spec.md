# Initial window

Launching Edit opens one empty, centered AppKit window titled **Edit**. Its initial content area is 720 by 480 points. macOS supplies the appearance, title bar, and close, minimize, and zoom controls. The window can be resized. Closing it or choosing **Quit Edit** exits the application.

The application menu contains **About Edit** first, a separator, [Hot Swap Edit and Restart Edit](../restart-edit/spec.md), and **Quit Edit** (Command-Q). About Edit opens a single reusable window with the app icon, selectable JJ change and commit IDs in that order, the local build date and time, and a link to [Edit on GitHub](https://github.com/kana-sama/edit.swift). Command-W closes the focused About window without closing the document.

The build embeds the first 12 characters of each ID and the packaging time. Reusing a cached bundle preserves its date. An empty Jujutsu working copy with one parent uses that parent's IDs. Git-only builds show just the commit ID. Builds without revision metadata show `unknown` for the commit.

Edit's app icon shows lowercase `edit` on a near-white rounded square. The letters `ed` are blue and `it` are purple. macOS displays the bundled icon in Finder and the Dock.

## Acceptance

- Build from Terminal with the macOS 27 SDK and Swift 6.4.
- Confirm that macOS resolves the bundled Edit icon for `Edit.app`.
- Launch the signed `Edit.app` and confirm that the empty window uses standard macOS chrome and appearance.
- Run `./script/check` to exercise window creation and rendering in a separate app bundle without activating it.
