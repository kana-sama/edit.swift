# Relative file links in the terminal

Command-click a relative file path in the [embedded terminal](../terminal/spec.md) to open the file in the same Edit window. In a folder window, resolve it from the folder root, including when viewing a deeply nested file. In a standalone window, resolve it from the containing directory of the file displayed at the time of the click. An untitled window uses the home directory. Changing the shell’s working directory leaves this base in place.

Recognize printed paths such as `Sources/main.swift`, `./notes.txt`, `../README.md`, and bare filenames. A relative OSC 8 hyperlink uses its encoded target even if its visible label is different. A trailing `:line` or `:line:column` moves the caret to that one-based position in text. Use the complete path printed in a compiler diagnostic even when terminal link detection recognizes only its last components. An existing file with the full literal name takes precedence. Missing files leave the current document in place. The same location syntax works in [Go to File](../control/spec.md).

Use the normal file-opening flow for saving and replacing the current document. A plain click and a selection drag keep their usual terminal behavior. SwiftTerm handles web URLs, absolute paths and links from remote sessions.

## Acceptance

- Put a file with the same name in the project root and in a nested directory. Open the project and a nested document, change the shell directory to the nested directory, and Command-click `./target.txt:2:3`. The root file opens with the caret at line two, column three. The previous document and title stay visible together while the file loads.
- Print `src/main.zig:111:34: error: expected expression` and Command-click the location. The first presentation of `main.zig` has the caret at line 111, column 34. Repeat on the filename portion of `src%/main.zig:111:34` and check that Edit opens the complete relative path without a link error.
- Open the nested document as a standalone file and Command-click the bare filename. The sibling file opens. Open a document in another directory in the same window and follow a relative hyperlink from the existing terminal pane. Its target resolves from the newly displayed document.
