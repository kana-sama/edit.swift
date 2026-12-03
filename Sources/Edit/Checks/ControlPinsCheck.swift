import AppKit

@MainActor
enum ControlPinsCheck {
    static func run() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let first = base.appending(path: "first.swift", directoryHint: .notDirectory)
        let second = base.appending(path: "second.swift", directoryHint: .notDirectory)
        let third = base.appending(path: "third.swift", directoryHint: .notDirectory)
        let alias = base.appending(path: "alias.swift", directoryHint: .notDirectory)
        let hardLink = base.appending(path: "hard-link.swift", directoryHint: .notDirectory)
        try Data().write(to: first)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: first)
        try FileManager.default.linkItem(at: first, to: hardLink)
        guard let recent = RecentFile.read(alias), let hardLinkIdentity = FileIdentity.at(hardLink) else {
            throw Failure("read file aliases")
        }

        let domain = "Edit.ControlPinsCheck.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: domain) else { throw Failure("create isolated defaults") }
        defer { defaults.removePersistentDomain(forName: domain) }
        let pins = ControlPins(defaults: defaults)

        let firstEntry = ControlEntry(id: recent.url.absoluteString, title: "alias.swift", recent: recent)
        let secondEntry = ControlEntry(id: second.absoluteString, title: "second.swift", folderFileURL: second)
        let thirdEntry = ControlEntry(id: third.absoluteString, title: "third.swift", folderFileURL: third)
        let hardLinkEntry = ControlEntry(id: hardLink.absoluteString, title: "hard-link.swift",
                                         folderFileURL: hardLink, folderFileIdentity: hardLinkIdentity)
        let canonicalEntry = ControlEntry(id: recent.canonicalURL.absoluteString, title: "first.swift",
                                          folderFileURL: recent.canonicalURL)
        let copy = ControlEntry(id: "copy", title: "Edit: Copy")
        let save = ControlEntry(id: "save", title: "File: Save")
        let firstPin = ControlPin.file(recent.url, canonicalURL: recent.canonicalURL, identity: recent.identity)
        let secondPin = ControlPin.file(second, canonicalURL: second, identity: nil)
        let thirdPin = ControlPin.file(third, canonicalURL: third, identity: nil)
        let copyPin = ControlPin.command(copy.id)
        let savePin = ControlPin.command(save.id)

        pins.toggle(copyPin, for: copy, in: base)
        pins.toggle(firstPin, for: firstEntry, in: base)
        pins.toggle(savePin, for: save, in: nil)
        pins.toggle(secondPin, for: secondEntry, in: base)
        pins.toggle(thirdPin, for: thirdEntry, in: base)
        try expect(pins.pin(matching: canonicalEntry, in: base) == firstPin, "recognize the canonical file path")
        try expect(pins.pin(matching: hardLinkEntry, in: base) == firstPin, "recognize hard links by identity")
        try expect(pins.pin(matching: secondEntry, in: base) == secondPin, "pin a file directly from folder search")

        let other = base.appending(path: "other", directoryHint: .isDirectory)
        pins.toggle(firstPin, for: firstEntry, in: other)
        pins.toggle(secondPin, for: secondEntry, in: other)
        try expect(pins.reorder([thirdPin, firstPin], in: base), "reorder one visible subset without moving a hidden file")
        try expect(pins.reorder([savePin, copyPin], in: base), "reorder the pinned commands")
        try expect(!pins.reorder([firstPin, savePin], in: base), "keep the two orders independent")
        try expect(!pins.reorder([firstPin, firstPin], in: base), "reject duplicate pins")
        try expect(!pins.reorder([firstPin, .file(alias, canonicalURL: alias, identity: nil)], in: base), "reject an unpinned file")
        try expect(!pins.reorder([savePin, copyPin], in: nil), "preserve the existing order on a no-op")
        let restored = ControlPins(defaults: defaults)
        try expect(restored.entries(in: base) == [thirdPin, secondPin, firstPin, savePin, copyPin], "restore the project's pin order")
        try expect(restored.entries(in: other) == [firstPin, secondPin, savePin, copyPin], "restore the other project's pin order")
        try expect(restored.entries(in: nil) == [savePin, copyPin], "keep command pins in a folderless window")

        let aliasPin = ControlPin.file(hardLink, canonicalURL: hardLink, identity: hardLinkIdentity)
        restored.toggle(aliasPin, for: hardLinkEntry, in: base)
        try expect(restored.pin(matching: firstEntry, in: base) == nil, "unpin through a different spelling of the path")
        try expect(restored.pin(matching: firstEntry, in: other) == firstPin, "unpin independently across projects")
        try expect(ControlPins(defaults: defaults).entries(in: base) == [thirdPin, secondPin, savePin, copyPin], "persist removal")

        let scratch = ScratchFile(name: "Notes.txt", folderPath: WorktreeFileOperations.path(base))
        let scratchPin = ControlPin.scratch(scratch.id)
        restored.toggle(scratchPin, for: ControlEntry(scratch: scratch), in: base)
        try expect(restored.reorder([scratchPin, thirdPin], in: base), "reorder a scratch alongside regular files")
        var moved = scratch
        moved.name = "Notes 2.txt"
        moved.folderPath = WorktreeFileOperations.path(other)
        let reloaded = ControlPins(defaults: defaults)
        try expect(reloaded.entries(in: base) == [scratchPin, secondPin, thirdPin, savePin, copyPin], "persist scratch pin order")
        try expect(reloaded.pin(matching: ControlEntry(scratch: moved), in: other) == scratchPin, "recognize a moved scratch")

        let nestedFile = other.appending(path: "nested.swift", directoryHint: .notDirectory)
        let nestedPin = ControlPin.file(nestedFile, canonicalURL: nestedFile, identity: nil)
        let outside = base.deletingLastPathComponent().appending(path: "outside.swift", directoryHint: .notDirectory)
        let outsidePin = ControlPin.file(outside, canonicalURL: outside, identity: nil)
        defaults.set(try JSONEncoder().encode([thirdPin, firstPin, nestedPin, outsidePin, savePin]), forKey: "control-pins")
        let legacy = ControlPins(defaults: defaults)
        try expect(legacy.needsProjectMigration, "read the original flat pin archive")
        legacy.migrateProjects(using: [base, other])
        let migrated = ControlPins(defaults: defaults)
        try expect(!migrated.needsProjectMigration, "persist migrated scopes")
        try expect(migrated.entries(in: base) == [thirdPin, firstPin, savePin], "restore old pins in the matching project")
        try expect(migrated.entries(in: other) == [nestedPin, savePin], "assign nested files to the closest known project")
        try expect(migrated.entries(in: nil) == [outsidePin, savePin], "keep old pins with no known project in folderless windows")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message) }
    }

    private struct Failure: LocalizedError {
        let message: String

        init(_ message: String) { self.message = message }

        var errorDescription: String? { "Control pins could not \(message)." }
    }
}
