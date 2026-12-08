import AppKit
import EditHost

final class AboutEditPanel: NSPanel {
    let details: NSGridView
    let github = NSTextField(labelWithString: "")

    init() {
        let info = EditorRuntimeLoader.shared.buildInfo
        let change = info["EditChangeID"] as? String ?? ""
        let commit = info["EditCommitID"] as? String ?? "unknown"
        let built = (info["EditBuildTime"] as? NSNumber).map {
            Date(timeIntervalSince1970: $0.doubleValue).formatted(date: .abbreviated, time: .shortened)
        }
        func row(_ name: String, _ value: String, monospaced: Bool = true) -> [NSView] {
            let label = NSTextField(labelWithString: name)
            label.textColor = .secondaryLabelColor
            let field = NSTextField(labelWithString: value)
            field.isSelectable = true
            if monospaced { field.font = .monospacedSystemFont(ofSize: 13, weight: .regular) }
            return [label, field]
        }
        var rows = [[NSView]]()
        if !change.isEmpty { rows.append(row("JJ Change", change)) }
        rows.append(row("Commit", commit))
        rows.append(row("Built", built ?? "unknown", monospaced: false))
        details = NSGridView(views: rows)
        details.rowAlignment = .firstBaseline
        details.column(at: 0).xPlacement = .trailing
        details.column(at: 1).xPlacement = .leading
        details.columnSpacing = 12
        details.rowSpacing = 6
        details.widthAnchor.constraint(equalToConstant: details.fittingSize.width).isActive = true

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 96).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 96).isActive = true
        let name = NSTextField(labelWithString: "Edit")
        name.font = .boldSystemFont(ofSize: 24)
        github.isSelectable = true
        github.allowsEditingTextAttributes = true
        github.attributedStringValue = NSAttributedString(string: "GitHub", attributes: [
            .link: URL(string: "https://github.com/kana-sama/edit.swift")!,
            .foregroundColor: NSColor.linkColor, .font: NSFont.systemFont(ofSize: 13),
        ])

        let stack = NSStackView(views: [icon, name, details, github])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 16
        stack.setCustomSpacing(4, after: icon)
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 36, bottom: 24, right: 36)
        stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        super.init(contentRect: NSRect(origin: .zero, size: stack.fittingSize),
                   styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        title = "About Edit"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        contentView = stack
    }
}
