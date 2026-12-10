import AppKit

/// Projects source line boundaries onto the same vertical axis for overview paint and navigation.
@MainActor
struct EditorOverviewGeometry {
    enum Boundary { case beforeSpacing, paragraph, text }

    private struct Reservation {
        let line: Int
        let totalBefore: CGFloat
        let afterPreviousParagraph: CGFloat
        let height: CGFloat
    }

    private let reservations: [Reservation]
    private let reservedRanges: [EditorLayoutSpacing.ID: Range<CGFloat>]
    let origin: CGFloat
    private let lineHeight: CGFloat
    private let wrappedOffsets: [CGFloat]?
    let height: CGFloat

    init(editor: EditorTextView, lineStarts: [Int], wrappedOffsets: [CGFloat]? = nil) {
        self.wrappedOffsets = wrappedOffsets
        let spacing = editor.layoutSpacing
        let origin = spacing.unspacedOriginY ?? editor.textContainerOrigin.y
        let lineHeight = editor.defaultParagraphStyle?.minimumLineHeight ?? 18
        self.origin = origin
        self.lineHeight = lineHeight
        var gaps: [Int: [EditorLayoutSpacing.Block]] = [:]
        for block in spacing.reservedBlocks {
            let line = Self.line(containing: block.paragraph, starts: lineStarts)
            let boundary = min(block.edge == .before ? line : line + 1, lineStarts.count)
            gaps[boundary, default: []].append(block)
        }
        var total: CGFloat = 0
        var ranges: [EditorLayoutSpacing.ID: Range<CGFloat>] = [:]
        reservations = gaps.keys.sorted().map { line in
            let before = total
            let base = origin + (wrappedOffsets?[line] ?? CGFloat(line) * lineHeight)
            let blocks = gaps[line, default: []]
            var afterPrevious: CGFloat = 0
            // Space after the previous paragraph precedes space before the next paragraph.
            for block in blocks.sorted(by: { $0.edge == .after && $1.edge == .before }) {
                let top = base + total
                total += block.height
                if block.edge == .after { afterPrevious += block.height }
                ranges[block.id] = top..<(base + total)
            }
            return Reservation(line: line, totalBefore: before, afterPreviousParagraph: afterPrevious, height: total - before)
        }
        reservedRanges = ranges
        let textHeight = wrappedOffsets?.last ?? CGFloat(lineStarts.count) * lineHeight
        height = max(lineHeight, textHeight) + total
    }

    func position(at line: Int, boundary: Boundary = .beforeSpacing) -> CGFloat {
        let reservationIndex = lowerBound(reservations.count) { reservations[$0].line >= line }
        let current = reservationIndex < reservations.count ? reservations[reservationIndex] : nil
        let totalBefore = current?.totalBefore ?? reservations.last.map { $0.totalBefore + $0.height } ?? 0
        let offset = wrappedOffsets?[line] ?? CGFloat(line) * lineHeight
        let top = origin + offset + totalBefore
        guard let current, current.line == line else { return top }
        switch boundary {
        case .beforeSpacing: return top
        case .paragraph: return top + current.afterPreviousParagraph
        case .text: return top + current.height
        }
    }

    func paragraph(atY y: CGFloat, lineStarts: [Int]) -> (offset: Int, top: CGFloat)? {
        guard !lineStarts.isEmpty else { return nil }
        let next = lowerBound(lineStarts.count) { position(at: $0, boundary: .paragraph) > y }
        let line = max(0, next - 1)
        return (lineStarts[line], position(at: line, boundary: .paragraph))
    }

    func start(of mark: JJLineMark, reservation: EditorLayoutSpacing.ID?) -> CGFloat {
        reservation.flatMap { reservedRanges[$0]?.lowerBound } ?? position(at: mark.lines.lowerBound, boundary: .text)
    }

    func fraction(at position: CGFloat) -> CGFloat { min(1, max(0, (position - origin) / height)) }

    func range(for reservation: EditorLayoutSpacing.ID) -> Range<CGFloat>? { reservedRanges[reservation] }

    private static func line(containing offset: Int, starts: [Int]) -> Int {
        var lower = 0
        var upper = starts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if starts[middle] <= offset { lower = middle + 1 }
            else { upper = middle }
        }
        return max(0, lower - 1)
    }

    private func lowerBound(_ count: Int, satisfying condition: (Int) -> Bool) -> Int {
        var lower = 0
        var upper = count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if condition(middle) { upper = middle }
            else { lower = middle + 1 }
        }
        return lower
    }
}
