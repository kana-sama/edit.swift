import AppKit
import QuartzCore

enum EditorHoverPresentation: Sendable {
    struct Section: Sendable {
        enum Kind: String, Sendable {
            case declaration = "Declaration"
            case type = "Type"
            case documentation = "Description"
            case note = "Note"
            case references = "Links"
            case parameters = "Parameters"
            case returns = "Returns"
            case size = "Size"
            case alignment = "Alignment"
            case offset = "Offset"
            case fullName = "Full name"
            case errors = "Errors"
            case embeddedFile = "Embedded file"
            case source = "Source"
            case instances = "Instances"
            case instance = "Instance"
            case inferredResult = "Inferred result"
            case defaultValue = "Default"
            case example = "Example"
            case backslash = "Backslash"

            var isCode: Bool {
                switch self {
                case .declaration, .type, .fullName, .errors, .instance, .inferredResult, .defaultValue, .example: true
                default: false
                }
            }
            var showsLabel: Bool {
                switch self {
                case .declaration, .documentation, .note, .parameters, .returns: false
                default: true
                }
            }
            var showsHeading: Bool { self == .parameters || self == .returns }
            var followsDivider: Bool { showsLabel || showsHeading }
        }

        let kind: Kind
        let content: EditorHoverContent
        var isPlaceholder = false
    }

    case markdown(EditorHoverContent)
    case structured([Section])
    case diagnostics([DiagnosticEntry], leanInput: EditorHoverContent?)

    var maximumWidth: CGFloat {
        switch self {
        case .markdown: 460
        case .structured: 560
        case .diagnostics: 520
        }
    }

    init(text: String, isMarkdown: Bool, server: LanguageServer? = nil, solidityDocumentation: SolarHover.Documentation? = nil,
         zlsSupplement: ZLSHover? = nil, awaitsZLSSupplement: Bool = false) {
        if isMarkdown, server == .solidity {
            let content = EditorHoverContent(text: SolarHover.markdownWithoutCommentMargins(text), isMarkdown: true)
            let sections = content.natSpecSections(source: solidityDocumentation)
            self = sections.count == 1 && sections.first?.kind == .documentation
                ? .markdown(sections[0].content) : .structured(sections)
            return
        }
        if isMarkdown, server == .odin, let hover = OLSHover(markdown: text) {
            var sections = [Section(kind: .declaration, content: EditorHoverContent(code: [hover.declaration], language: .odin))]
            if let documentation = hover.documentation {
                sections.append(Section(kind: .documentation, content: EditorHoverContent(
                    text: documentation, isMarkdown: true, preservesSoftBreaks: true)))
            }
            self = .structured(sections)
            return
        }
        if server == .zigAnalyzer {
            let analyzer = isMarkdown ? ZigAnalyzerHover.sections(in: text) : nil
            var type = zlsSupplement.flatMap(Self.zlsType)
            var links = zlsSupplement.flatMap(Self.zlsLinks)
            if awaitsZLSSupplement {
                let status = EditorHoverContent(text: "Waiting for ZLS…", isMarkdown: false)
                type = Section(kind: .type, content: status, isPlaceholder: true)
                links = Section(kind: .references, content: status, isPlaceholder: true)
            }
            if analyzer != nil || type != nil || links != nil {
                var sections = analyzer ?? [Section(kind: .documentation, content: EditorHoverContent(text: text, isMarkdown: isMarkdown))]
                if let type {
                    let firstMetadata = sections.firstIndex { $0.kind.followsDivider } ?? sections.endIndex
                    sections.insert(type, at: firstMetadata)
                }
                if let links { sections.append(links) }
                self = .structured(sections)
                return
            }
        }
        guard isMarkdown, server == .zls, let hover = ZLSHover(markdown: text) else {
            self = .markdown(EditorHoverContent(text: text, isMarkdown: isMarkdown))
            return
        }

        var sections = [Section(kind: .declaration, content: EditorHoverContent(code: [hover.declaration], language: .zig))]
        if let documentation = hover.documentation {
            sections.append(Section(kind: .documentation, content: EditorHoverContent(text: documentation, isMarkdown: true)))
        }
        if let type = Self.zlsType(hover) { sections.append(type) }
        if let links = Self.zlsLinks(hover) { sections.append(links) }
        self = .structured(sections)
    }

    private static func zlsType(_ hover: ZLSHover) -> Section? {
        guard !hover.types.isEmpty else { return nil }
        let types = hover.hasMoreTypes ? hover.types + ["…"] : hover.types
        return Section(kind: .type, content: EditorHoverContent(code: types, language: .zig))
    }

    private static func zlsLinks(_ hover: ZLSHover) -> Section? {
        guard !hover.references.isEmpty else { return nil }
        return Section(kind: .references, content: EditorHoverContent(references: hover.references))
    }
}

@MainActor
struct EditorHoverLayout {
    let view: NSView
    let textViews: [HoverTextView]

    init?(_ presentation: EditorHoverPresentation, maximumWidth: CGFloat, fixedWidth: Bool = false) {
        switch presentation {
        case .markdown(let content):
            let inset = NSSize(width: 12, height: 10)
            let attributed = content.attributedText(maximumWidth: maximumWidth - 2 * inset.width, decoratesBlocks: true)
            guard attributed.length > 0 else { return nil }
            let text = HoverTextView(width: maximumWidth, text: attributed, inset: inset)
            guard let natural = text.measure(at: maximumWidth) else { return nil }
            let width = min(maximumWidth, max(84, natural.width))
            guard let size = text.measure(at: width) else { return nil }
            text.setFrameSize(NSSize(width: width, height: size.height))
            view = text
            textViews = [text]
        case .structured(let sections):
            guard let contents = HoverSectionsView(sections, maximumWidth: maximumWidth, fixedWidth: fixedWidth) else { return nil }
            view = contents
            textViews = contents.textViews
        case .diagnostics(let entries, let leanInput):
            guard let contents = DiagnosticHoverRows(entries: entries, leanInput: leanInput, maximumWidth: maximumWidth) else { return nil }
            view = contents
            textViews = contents.textViews
        }
    }
}

@MainActor
private final class DiagnosticHoverRows: NSView {
    let textViews: [HoverTextView]

    override var isFlipped: Bool { true }

    init?(entries: [DiagnosticEntry], leanInput: EditorHoverContent?, maximumWidth: CGFloat) {
        let inset: CGFloat = 12
        let rowPadding: CGFloat = 8
        let iconSize: CGFloat = 14
        let textLeading = inset + iconSize + 9
        let spaceForText = maximumWidth - textLeading - inset
        guard spaceForText > 0, !entries.isEmpty else { return nil }

        let font = NSFont.systemFont(ofSize: 13)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 2
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
        ]
        let rows = entries.map { entry in
            HoverTextView(width: spaceForText, text: NSAttributedString(string: entry.text, attributes: attributes), inset: .zero)
        }
        let hint = leanInput.flatMap {
            HoverSectionsView([.init(kind: .backslash, content: $0)], maximumWidth: maximumWidth)
        }
        let naturalWidth = rows.compactMap { $0.measure(at: spaceForText)?.width }.max() ?? 0
        let textWidth = min(spaceForText, max(120, naturalWidth))
        let width = max(textLeading + textWidth + inset, hint?.frame.width ?? 0)
        textViews = rows + (hint?.textViews ?? [])
        super.init(frame: .zero)

        var top: CGFloat = 0
        for (index, text) in rows.enumerated() {
            if index > 0 {
                let separator = NSBox(frame: NSRect(x: textLeading, y: top, width: textWidth, height: 1))
                separator.boxType = .separator
                separator.setAccessibilityElement(false)
                addSubview(separator)
                top += 1
            }
            guard let size = text.measure(at: textWidth), let baseline = text.firstTextBaseline else { return nil }
            let bodyTop = top + rowPadding
            let symbol = NSImageView(frame: NSRect(x: inset, y: bodyTop + baseline - font.capHeight / 2 - iconSize / 2,
                                                   width: iconSize, height: iconSize))
            let (icon, color, label): (String, NSColor, String) = switch entries[index].severity {
            case .error: ("xmark.circle", .systemRed, "Error")
            case .warning: ("exclamationmark.triangle", .systemYellow, "Warning")
            case .information: ("info.circle", .systemBlue, "Information")
            }
            symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: iconSize, weight: .medium))
            symbol.contentTintColor = color
            symbol.setAccessibilityElement(false)
            addSubview(symbol)

            text.setAccessibilityLabel(label)
            text.frame = NSRect(x: textLeading, y: bodyTop, width: textWidth, height: size.height)
            addSubview(text)
            top = max(symbol.frame.maxY, text.frame.maxY) + rowPadding
        }
        if let hint {
            let separator = NSBox(frame: NSRect(x: inset, y: top, width: width - 2 * inset, height: 1))
            separator.boxType = .separator
            separator.setAccessibilityElement(false)
            addSubview(separator)
            hint.frame.origin = NSPoint(x: 0, y: top + 1)
            addSubview(hint)
            top = hint.frame.maxY
        }
        setFrameSize(NSSize(width: width, height: top))
    }

    required init?(coder: NSCoder) { fatalError("Diagnostic hover rows are created in code.") }
}

@MainActor
private final class HoverSectionsView: NSView {
    private static let fieldHeadingColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(white: isDark ? 0.76 : 0.31, alpha: 1)
    }

    let textViews: [HoverTextView]

    override var isFlipped: Bool { true }

    init?(_ sections: [EditorHoverPresentation.Section], maximumWidth: CGFloat, fixedWidth: Bool = false) {
        let inset: CGFloat = 12
        let rowSpacing: CGFloat = 8
        let fieldGroupSpacing: CGFloat = 16
        let columnSpacing: CGFloat = 14
        let quoteInset: CGFloat = 12
        let codePadding = HoverTextView.codeInset
        let codeCornerRadius: CGFloat = 6
        let textWidth = maximumWidth - 2 * inset
        let sideLabelFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        let fieldFont = MonospaceFont.regular.at(10.5)
        let fieldWidth = ceil(sections.lazy.filter { $0.kind.showsHeading }
            .map { $0.content.natSpecNameWidth(using: fieldFont) }.max() ?? 0)
        let fieldColumn = fieldWidth + 8
        let natSpecLayout = EditorHoverContent.NatSpecLayout(
            labelFont: fieldFont, descriptionColumn: fieldWidth > 0 && fieldColumn <= textWidth * 0.6 ? fieldColumn : nil)
        let rows: [(label: NSTextField, body: HoverTextView, isCode: Bool)] = sections.map { section in
            let kind = section.kind
            let name = kind.rawValue
            let label = NSTextField(labelWithString: name)
            label.identifier = .init("EditorLanguageHover.\(name).label")
            label.font = kind.showsHeading ? .systemFont(ofSize: 12, weight: .semibold) : sideLabelFont
            label.textColor = kind.showsHeading ? Self.fieldHeadingColor : .secondaryLabelColor
            label.alignment = kind.showsHeading ? .left : .right
            label.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
            label.isHidden = !kind.followsDivider

            let bodyWidth = textWidth - (kind.isCode ? 2 * codePadding.width : 0)
            let text = section.content.attributedText(maximumWidth: bodyWidth,
                                                       natSpecLayout: kind.showsHeading ? natSpecLayout : nil, decoratesBlocks: !kind.isCode)
            let body = HoverTextView(width: maximumWidth, text: text, inset: .zero)
            if section.isPlaceholder {
                body.identifier = .init("EditorLanguageHover.\(name).status")
                body.isSelectable = false
                body.setAccessibilityRole(.staticText)
                let range = NSRange(location: 0, length: text.length)
                body.textStorage?.addAttribute(.foregroundColor, value: NSColor.labelColor.withAlphaComponent(0.64), range: range)
                if kind.isCode { body.textStorage?.addAttribute(.font, value: EditorTextView.defaultFont, range: range) }
            } else {
                body.identifier = .init("EditorLanguageHover.\(name).body")
            }
            if label.isHidden { body.setAccessibilityLabel(name) }
            return (label: label, body: body, isCode: kind.isCode)
        }
        let labelWidth = sections.indices.filter { sections[$0].kind.showsLabel }.map { index in
            let row = rows[index]
            let insets = row.label.alignmentRectInsets
            return ceil(row.label.fittingSize.width - insets.left - insets.right)
        }.max() ?? 0
        let labeledLeading = inset + labelWidth + columnSpacing
        let bodyInsets = zip(rows, sections).map { row, section -> (leading: CGFloat, trailing: CGFloat) in
            // Standalone code rows draw their padding outside the text view. Markdown fences draw inside it.
            let padding = row.isCode ? codePadding.width : 0
            let leading = if section.kind == .note { inset + quoteInset }
                else if section.kind.showsLabel { labeledLeading }
                else { inset + padding }
            return (leading, inset + padding)
        }
        var preferredWidth: CGFloat = 0
        for (row, insets) in zip(rows, bodyInsets) {
            let availableWidth = maximumWidth - insets.leading - insets.trailing
            guard availableWidth > 0, let size = row.body.measure(at: availableWidth) else { return nil }
            preferredWidth = max(preferredWidth, insets.leading + max(104, size.width) + insets.trailing)
        }
        let width = fixedWidth ? maximumWidth : min(maximumWidth, preferredWidth)
        textViews = zip(sections, rows).compactMap { section, row in section.isPlaceholder ? nil : row.body }
        super.init(frame: .zero)

        var top = inset
        for (index, row) in rows.enumerated() {
            let kind = sections[index].kind
            if index > 0, kind.followsDivider, kind.showsHeading || kind == .instance || !sections[index - 1].kind.followsDivider {
                let separator = NSBox(frame: NSRect(x: inset, y: top, width: width - 2 * inset, height: 1))
                let name = kind.showsHeading ? "\(kind.rawValue).separator" : "separator"
                separator.identifier = .init("EditorLanguageHover.\(name)")
                separator.boxType = .separator
                addSubview(separator)
                top += 1 + rowSpacing
            }
            let insets = bodyInsets[index]
            let bodyLeading = insets.leading
            let bodyWidth = width - bodyLeading - insets.trailing
            guard let size = row.body.measure(at: bodyWidth), let bodyBaseline = row.body.firstTextBaseline else { return nil }
            let padding = row.isCode ? codePadding : .zero
            let labelHeight = ceil(row.label.fittingSize.height)
            let labelFrame: NSRect
            let bodyTop: CGFloat
            if kind.showsHeading {
                labelFrame = NSRect(x: bodyLeading, y: top, width: bodyWidth, height: labelHeight)
                bodyTop = labelFrame.maxY + 4
            } else {
                let labelBaseline = row.label.firstBaselineOffsetFromTop
                let baseline = top + max(labelBaseline, padding.height + bodyBaseline)
                labelFrame = NSRect(x: inset, y: baseline - labelBaseline, width: labelWidth, height: labelHeight)
                bodyTop = baseline - bodyBaseline
            }
            let bodyFrame = NSRect(x: bodyLeading, y: bodyTop, width: bodyWidth, height: size.height)
            let paddedBody = bodyFrame.insetBy(dx: -padding.width, dy: -padding.height)
            row.label.frame = row.label.frame(forAlignmentRect: labelFrame)
            addSubview(row.label)
            if row.isCode {
                let background = NSBox(frame: paddedBody)
                background.boxType = .custom
                background.titlePosition = .noTitle
                background.borderWidth = 0
                background.cornerRadius = codeCornerRadius
                background.fillColor = HoverTextView.codeBackground
                background.setAccessibilityElement(false)
                addSubview(background)
            }
            if kind == .note {
                let rail = NSBox(frame: NSRect(x: inset, y: bodyFrame.minY, width: 2, height: bodyFrame.height))
                rail.identifier = .init("EditorLanguageHover.Note.rail")
                rail.boxType = .custom
                rail.borderWidth = 0
                rail.cornerRadius = 1
                rail.fillColor = .controlAccentColor
                rail.setAccessibilityElement(false)
                addSubview(rail)
            }
            if sections[index].isPlaceholder {
                let highlight = HoverLoadingHighlight(frame: paddedBody, cornerRadius: codeCornerRadius)
                highlight.identifier = .init("EditorLanguageHover.\(kind.rawValue).loadingHighlight")
                addSubview(highlight)
            }
            row.body.frame = bodyFrame
            addSubview(row.body)
            top = max(labelFrame.maxY, paddedBody.maxY)
            if index < rows.count - 1 {
                top += kind == .parameters && sections[index + 1].kind == .returns ? fieldGroupSpacing : rowSpacing
            }
        }
        setFrameSize(NSSize(width: width, height: top + inset))
    }

    required init?(coder: NSCoder) { fatalError("Hover sections are created in code.") }
}

private final class HoverLoadingHighlight: NSView {
    private let gradient = CAGradientLayer()

    init(frame: NSRect, cornerRadius: CGFloat) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        let width = frame.width * 0.65
        gradient.frame = CGRect(x: -width, y: 0, width: width, height: frame.height)
        layer?.addSublayer(gradient)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("Hover loading highlights are created in code.") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let clear = NSColor.labelColor.withAlphaComponent(0).cgColor
            gradient.colors = [clear, NSColor.labelColor.withAlphaComponent(0.09).cgColor, clear]
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            gradient.removeAllAnimations()
            return
        }
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = gradient.position.x
        sweep.toValue = bounds.maxX + gradient.bounds.midX
        sweep.duration = 1.5
        sweep.repeatCount = .infinity
        gradient.add(sweep, forKey: "sweep")
    }
}
