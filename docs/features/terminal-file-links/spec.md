# File links in the terminal

Command-click a local file link in the [embedded terminal](../terminal/spec.md) to open the file in the same Edit window. In a folder window, resolve relative paths from the folder root, including when viewing a deeply nested file. In a standalone window, resolve them from the containing directory of the file displayed at the time of the click. An untitled window uses the home directory. Changing the shell’s working directory leaves this base in place.

Recognize relative and absolute printed paths, paths starting with `~/`, bare filenames, and local `file://` URLs. An OSC 8 hyperlink uses its encoded target even if its visible label is different. A trailing `:line`, `:line:column`, or `(line:column)` moves the caret to that one-based position in text. Use the complete path printed in a compiler diagnostic even when terminal link detection recognizes only its last components. An existing file with the full literal name takes precedence. Missing files leave the current document in place. Relative locations also work in [Go to File](../control/spec.md).

Use the normal file-opening flow for saving and replacing the current document. A plain click and a selection drag keep their usual terminal behavior. SwiftTerm handles web URLs and links from remote sessions.

## Acceptance

- Put a file with the same name in the project root and in a nested directory. Open the project and a nested document, change the shell directory to the nested directory, and Command-click `./target.txt:2:3`. The root file opens with the caret at line two, column three. The previous document and title stay visible together while the file loads.
- Print `src/main.zig:111:34: error: expected expression` and Command-click the location. The first presentation of `main.zig` has the caret at line 111, column 34. Repeat on the filename portion of `src%/main.zig:111:34` and check that Edit opens the complete relative path without a link error.
- Command-click an absolute location such as `/path/to/aoc/aoc.zig:219:42` and verify the first presentation shows the file with the caret at line 219, column 42. Repeat with a local OSC 8 `file://` URL targeting a filename with an encoded space.
- Command-click the path in an Odin diagnostic such as `/path/to/main.odin(24:3) Syntax Error: expected expression`. Verify the first presentation shows the caret at line 24, column 3. Repeat with a relative path and click on the line and column suffix.
- Open the nested document as a standalone file and Command-click the bare filename. The sibling file opens. Open a document in another directory in the same window and follow a relative hyperlink from the existing terminal pane. Its target resolves from the newly displayed document.
