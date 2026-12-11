# Control symbol preview

In Control's document (`:`) and workspace (`#`) symbol modes, selecting a row reveals and selects the symbol name in the document area. Preview the first result automatically. Keep keyboard focus in the query while the user browses with the arrows. A selection already visible beside the palette keeps its scroll position. If the palette covers the name, scroll it into view above or below the palette. A short document with no available scroll travel can move the palette aside.

Use the current buffer for local symbols, including unsaved text. For a workspace result in another file, prepare the same source the ordinary open command would read. Show its source, selected name and filename together. Keep the last complete presentation visible while the query or file is loading. A superseded request cannot update the screen.

Escape, dismissal, leaving symbol mode or a query with no symbol results restores the original document, viewport, selections and their active ends. Browsing preserves Undo, recent files and Go Back history. Return or clicking a row accepts the usual symbol jump. Keep a displayed external preview visible until the real editor can take its place at the destination.

## Acceptance

- In a long file, browse distant symbols with the arrows. The active name is visible, typing still filters the results, and Escape restores the original viewport and multiple carets.
- Preview a workspace result in another file. Check its filename and selected name together, then cancel. Repeat while the file is loading and verify that the late result stays dismissed.
- Accept the external result while holding the file switch pending. Check the visible title and selected name during the wait, the editor caret on completion, and the original position after Go Back.
