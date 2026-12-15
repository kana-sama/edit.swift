import AppKit

struct PanelSpacePreview {
    let id: UUID
    let layout: Layout
    var snapshot: NSImage? = nil

    var snapshotPixels: CGImage? { (snapshot?.representations.first as? NSBitmapImageRep)?.cgImage }

    static func recentLines(in text: String) -> [String] {
        let sample = text.suffix(1024)
        return sample.split(whereSeparator: \.isNewline)
            .lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(4)
            .map { String($0.prefix(60)) }
    }

    indirect enum Layout: Equatable {
        case frame(kind: PanelFrameKind, title: String, lines: [String] = [], image: CGImage? = nil)
        case split(direction: TerminalSplitDirection, firstFraction: CGFloat, first: Layout, second: Layout)

        var frameDescriptions: [String] {
            switch self {
            case let .frame(kind, title, _, _): return [title == kind.title ? title : "\(kind.title), \(title)"]
            case let .split(_, _, first, second): return first.frameDescriptions + second.frameDescriptions
            }
        }

        /// The miniature uses flipped coordinates, with the first child at the left or top.
        @MainActor
        func draw(in rect: NSRect) {
            guard rect.width > 0, rect.height > 0 else { return }
            switch self {
            case let .frame(kind, title, lines, image):
                drawFrame(kind, title: title, lines: lines, image: image, in: rect)
            case let .split(direction, fraction, first, second):
                let verticalDivider = direction == .right
                let edge: CGRectEdge = verticalDivider ? .minXEdge : .minYEdge
                let length = verticalDivider ? rect.width : rect.height
                let divider = min(PanelFrameBorder.width, length)
                let fraction = fraction.isFinite ? min(1, max(0, fraction)) : 0.5
                let (leading, remaining) = rect.divided(atDistance: (length - divider) * fraction, from: edge)
                let (line, trailing) = remaining.divided(atDistance: divider, from: edge)
                first.draw(in: leading)
                PanelFrameBorder.restingDividerColor.setFill()
                line.fill()
                second.draw(in: trailing)
            }
        }

        @MainActor
        private func drawFrame(_ kind: PanelFrameKind, title: String, lines: [String], image: CGImage?, in rect: NSRect) {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSBezierPath(rect: rect).addClip()
            let ink: NSColor = switch kind {
            case .empty: .secondaryLabelColor
            case .tests: .systemPurple
            case .leanInfoview: .systemBlue
            case .terminal, .preview, .legacyLog: .labelColor
            }

            let inside = rect.insetBy(dx: 4, dy: 3)
            let hasBody = (!lines.isEmpty || kind == .preview) && inside.height >= 26 && inside.width >= 28
            var body = NSRect(x: inside.minX, y: inside.minY + 14, width: inside.width, height: inside.height - 14)
            if kind == .preview && hasBody {
                // Fit the LCD first, just as the live preview does.
                let height = min(body.height, (body.width - 4) * 0.6 + 4)
                let console = body.height - height >= 14 ? body.height - height : 0
                let screen = body.divided(atDistance: body.height - console, from: .minYEdge)
                let box = aspectFit(NSSize(width: 400, height: 240), inside: screen.slice.insetBy(dx: 2, dy: 2))
                PlaydatePreviewView.rimColor.setFill()
                NSBezierPath(roundedRect: box.insetBy(dx: -2, dy: -2), xRadius: 4, yRadius: 4).fill()
                NSColor.black.setFill()
                NSBezierPath(roundedRect: box.insetBy(dx: -1, dy: -1), xRadius: 3, yRadius: 3).fill()
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2).addClip()
                if let image {
                    NSGraphicsContext.current?.imageInterpolation = .none
                    NSImage(cgImage: image, size: box.size).draw(in: box, from: .zero, operation: .sourceOver,
                                                               fraction: 1, respectFlipped: true, hints: nil)
                } else {
                    PlaydatePreviewView.lcdColor.setFill()
                    box.fill()
                }
                NSGraphicsContext.restoreGraphicsState()
                body = screen.remainder.offsetBy(dx: 0, dy: 4)
                body.size.height = max(0, body.height - 4)
            }
            guard inside.width >= 6, inside.height >= 6 else { return }
            let symbol = NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [ink]))
            let showTitle = inside.width >= 32 && inside.height >= 12
            let iconSize = min(hasBody ? 10 : 15, inside.height, inside.width)
            var iconBox = NSRect(x: inside.midX - iconSize / 2, y: inside.midY - iconSize / 2,
                                 width: iconSize, height: iconSize)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            paragraph.alignment = .center
            var titleBox = NSRect.zero
            if hasBody || (showTitle && inside.height < 28) {
                iconBox.origin = NSPoint(x: inside.minX, y: hasBody ? inside.minY + 1 : inside.midY - iconSize / 2)
                paragraph.alignment = .left
                titleBox = NSRect(x: iconBox.maxX + 3, y: iconBox.midY - 5.5,
                                  width: max(0, inside.maxX - iconBox.maxX - 3), height: 12)
            } else if showTitle {
                iconBox.origin.y -= 6
                titleBox = NSRect(x: inside.minX, y: iconBox.maxY + 2, width: inside.width, height: 12)
            }
            if let symbol {
                let box = aspectFit(symbol.size, inside: iconBox)
                symbol.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            if showTitle && titleBox.width > 4 {
                (title as NSString).draw(in: titleBox, withAttributes: [
                    .font: NSFont.systemFont(ofSize: 9, weight: .medium),
                    .foregroundColor: kind == .empty ? ink : NSColor.labelColor, .paragraphStyle: paragraph,
                ])
            }
            guard hasBody, !lines.isEmpty else { return }
            let font = MonospaceFont.regular.at(8)
            paragraph.alignment = .left
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
            ]
            for (index, line) in lines.suffix(max(0, Int(body.height / 10))).enumerated() {
                let box = NSRect(x: body.minX, y: body.minY + CGFloat(index) * 10, width: body.width, height: 11)
                (line as NSString).draw(in: box, withAttributes: attributes)
            }
        }
    }
}

private func aspectFit(_ size: NSSize, inside rect: NSRect) -> NSRect {
    guard size.width > 0, size.height > 0 else { return .zero }
    let scale = min(rect.width / size.width, rect.height / size.height)
    let width = size.width * scale, height = size.height * scale
    return NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
}
