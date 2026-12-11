# Diagnostic error navigation

When the displayed file has language-server errors, show a compact red control in the document header, beside the change and conflict controls. Place an error symbol, a count, and previous and next arrows on its rounded background. Use the same error publications, displayed ranges and edit remapping as the editor underlines. Warnings and information do not contribute to the count.

From the primary caret each arrow selects and reveals the nearest error in its direction. Within an error, visit the adjacent error in source order. Allow separate messages with the same underline to be visited individually. Show the current error message in the control’s tooltip. Inside an error show its one-based index and the total. Between errors show the total. Disable each arrow at its respective boundary.

The Go menu and Command Mode expose **Next Error** (F8) and **Previous Error** (Shift-F8). Each jump focuses the editor and participates in navigation history.

The control belongs to the displayed document in its own window. Refresh it when diagnostics arrive, move after an edit, expire, or clear. Hide it when no errors remain. During an asynchronous file switch, keep the count with the outgoing document until the replacement appears.

The isolated `./script/check --only lsp-diagnostics` check covers header navigation, errors sharing a range, warning-only updates, independent windows, and a held document switch.
