import AppKit

extension NSMenu {
    func addItemWithNewWindowAlternate(_ item: NSMenuItem) {
        addItem(item)
        let alternate = NSMenuItem(title: item.title + " — Open in New Window", action: item.action, keyEquivalent: "")
        alternate.target = item.target
        alternate.representedObject = item.representedObject
        alternate.image = item.image
        alternate.preferredImageVisibility = item.preferredImageVisibility
        alternate.state = item.state
        alternate.isAlternate = true
        alternate.keyEquivalentModifierMask = .option
        addItem(alternate)
    }
}

extension Edit {
    @discardableResult
    func openPickedURL(_ url: URL, isWorktree: Bool, in document: DocumentWindow, newWindow: Bool,
                       filePosition: LSPPosition? = nil, shouldFocus: () -> Bool) async throws -> DocumentWindow? {
        if isWorktree {
            return try await openInWorktreeWindow(url, from: document, newWindow: newWindow, shouldFocus: shouldFocus)
        }
        if newWindow {
            return try await openInAnotherWindow(url, filePosition: filePosition, filesOnly: true, shouldFocus: shouldFocus)
        }
        return try await openFile(url, in: document, filePosition: filePosition.map(FileOpeningLocation.position), filesOnly: true)
    }

    func openRecentItem(_ item: NSMenuItem, isWorktree: Bool, in document: DocumentWindow?) {
        guard let url = item.representedObject as? URL, let document else { return }
        let newWindow = item.isAlternate
        let shouldFocus = focusForPick(in: document)
        Task {
            do {
                _ = try await openPickedURL(url, isWorktree: isWorktree, in: document, newWindow: newWindow, shouldFocus: shouldFocus)
            } catch {
                await recentFiles.removeIfMissing(url)
                if documents.contains(where: { $0 === document }), (!newWindow && !isWorktree) || shouldFocus() {
                    await document.showError("Could Not Open “\(url.lastPathComponent)”", detail: error.localizedDescription)
                }
            }
        }
    }
}
