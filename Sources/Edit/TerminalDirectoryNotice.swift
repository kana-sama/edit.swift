import AppKit

@MainActor
final class TerminalDirectoryNotice: NSView {
    let go = NSButton(title: "Go to Project", target: nil, action: nil)
    let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)!,
                         target: nil, action: nil)
    private let warning = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                                      accessibilityDescription: nil)!)
    private let label = NSTextField(labelWithString: "Outside project")
    static let height: CGFloat = 24

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("Edit.Terminal.DirectoryNotice")
        warning.contentTintColor = .systemOrange
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.lineBreakMode = .byTruncatingTail
        go.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        go.imagePosition = .imageLeading
        go.bezelStyle = .inline
        go.controlSize = .small
        go.setAccessibilityLabel("Go to Project Folder")
        close.isBordered = false
        close.imagePosition = .imageOnly
        close.setAccessibilityLabel("Dismiss Directory Warning")
        close.toolTip = "Dismiss until the shell returns to the project and leaves again"
        for view in [warning, label, go, close] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemOrange.withAlphaComponent(0.15).setFill()
        dirtyRect.fill()
    }

    override func layout() {
        super.layout()
        let iconWidth = min(20, bounds.width / 2)
        close.frame = NSRect(x: bounds.maxX - iconWidth, y: 0, width: iconWidth, height: bounds.height)
        go.imagePosition = bounds.width < 136 ? .imageOnly : .imageLeading
        let goWidth = min(close.frame.minX, go.imagePosition == .imageOnly ? iconWidth : ceil(go.fittingSize.width) + 4)
        go.frame = NSRect(x: close.frame.minX - goWidth, y: 1, width: goWidth, height: bounds.height - 2)
        warning.isHidden = go.frame.minX < 24
        warning.frame = NSRect(x: 6, y: (bounds.height - 13) / 2, width: 13, height: 13)
        let start = warning.frame.maxX + 4
        let size = label.intrinsicContentSize
        label.frame = NSRect(x: start, y: floor((bounds.height - size.height) / 2),
                             width: max(0, go.frame.minX - start - 3), height: size.height)
    }
}
