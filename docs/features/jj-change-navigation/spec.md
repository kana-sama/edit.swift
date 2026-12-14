# Jujutsu change navigation

The document header provides one navigator for the ordinary inline diff hunks and confirmed conflict blocks in the open file. Use the displayed document's comparison and visible source offsets, including unsaved edits. An inherited conflict can have ordinary edits against its materialized merged parent.

- Open a document in **Conflicts** when it has unresolved blocks. Otherwise use **Changes** when there are ordinary hunks. Hide the navigator when both lists are empty.
- Show a scope menu when both lists have targets. Show Conflicts as a warning triangle with a tooltip and an accessible name. Keep its full name in the menu. Show Changes as text. With one list, the scope is passive. Switching the menu preserves the selection and scroll position. Resolving the last conflict selects Changes if ordinary hunks remain.
- Display the scope, counter, previous arrow and next arrow in that order. Inside a target, show its one-based index and the total. Between targets, show only the total. Keep both arrows in place as the counter changes.
- Navigate from the primary caret. Between targets, each arrow visits the nearest target in its direction. Within a target, visit the adjacent one. Disable a direction once it has no destination. A deletion at the caret counts as a target. Disable jumps that depend on a stale comparison.
- A change jump expands its destination and reveals its start with the same layout as the inline hunk controls. A conflict jump reveals the opening marker. Conflict format and dimming stay available in either scope while unresolved blocks remain.
- Use one flat rounded background behind the scope, counter, and arrows. Use the neutral header control fill for Changes and a dark, smoky purple for Conflicts. Keep the document header and conflict format controls in their normal appearance.
