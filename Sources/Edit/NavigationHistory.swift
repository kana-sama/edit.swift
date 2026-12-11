import Foundation

/// The unfiltered editor location stack. A nearby ordinary selection updates its current stop.
@MainActor
final class NavigationHistory {
    enum Direction {
        case back, forward

        fileprivate var step: Int { self == .back ? -1 : 1 }
    }

    enum Reason {
        case selection, edit, jump
    }

    enum Resource: Equatable {
        case file(URL)
        case buffer(UUID)
        case revision(String)
    }

    struct Selection: Equatable {
        private struct Position: Equatable {
            let line: Int
            let column: Int
        }

        private let start: Position
        private let end: Position
        let isBackward: Bool

        fileprivate var line: Int { start.line }

        init?(range: NSRange, in text: NSString, activeEnd: Int?, lines: LineEditing.LineIndex) {
            guard range.location >= 0, range.location <= text.length,
                  range.length >= 0, range.length <= text.length - range.location else { return nil }

            let firstLine = LineEditing.line(at: range.location, in: text)
            let firstLineNumber = lines.number(at: firstLine.start, in: text)
            let lastLine = LineEditing.line(at: range.upperBound, in: text)
            start = Position(line: firstLineNumber, column: range.location - firstLine.start)
            end = Position(line: lines.number(at: lastLine.start, in: text),
                           column: range.upperBound - lastLine.start)
            isBackward = range.length > 0 && activeEnd == range.location
        }

        func range(in text: NSString, lines: LineEditing.LineIndex) -> NSRange {
            let startOffset = offset(of: start, in: text, lines: lines)
            let endOffset = end == start ? startOffset : offset(of: end, in: text, lines: lines)
            return NSRange(location: startOffset, length: max(0, endOffset - startOffset))
        }

        private func offset(of position: Position, in text: NSString, lines: LineEditing.LineIndex) -> Int {
            guard let start = lines.start(of: position.line, in: text) else { return text.length }
            let line = LineEditing.line(at: start, in: text)
            let offset = min(line.contentEnd, line.start + position.column)
            return offset > line.start && offset < text.length && (0xDC00...0xDFFF).contains(text.character(at: offset))
                ? offset - 1 : offset
        }
    }

    struct Location: Equatable {
        let resource: Resource
        let selection: Selection?
        var markdown: MarkdownViewState? = nil
    }

    struct Move: Equatable {
        fileprivate let id: UInt64
        fileprivate let index: Int
        let location: Location
    }

    private static let limit = 50
    private static let nearbyLineCount = 10
    private var entries: [Location] = []
    private var index = -1
    private var moveID: UInt64 = 0
    private var pending: Move?

    var isEmpty: Bool { entries.isEmpty }

    func record(_ location: Location, reason: Reason) {
        guard !entries.indices.contains(index) || entries[index] != location else { return }
        pending = nil
        if let current = entries.indices.contains(index) ? entries[index] : nil,
           current.resource == location.resource {
            if let old = current.selection, let new = location.selection {
                let distance = abs(old.line - new.line)
                if distance == 0 || (distance < Self.nearbyLineCount && reason != .jump) {
                    entries[index] = location
                    return
                }
            } else if current.selection == nil {
                entries[index] = location
                return
            } else if location.selection == nil {
                return
            }
        }
        entries.replaceSubrange((index + 1)..., with: [location])
        if entries.count > Self.limit { entries.removeFirst() }
        index = entries.count - 1
    }

    func canGo(_ direction: Direction) -> Bool {
        entries.indices.contains((pending?.index ?? index) + direction.step)
    }

    func begin(_ direction: Direction) -> Move? {
        let next = (pending?.index ?? index) + direction.step
        guard entries.indices.contains(next) else { return nil }
        moveID &+= 1
        let move = Move(id: moveID, index: next, location: entries[next])
        pending = move
        return move
    }

    func isPending(_ move: Move) -> Bool { pending?.id == move.id }

    func finish(_ move: Move, opened: Bool) {
        guard let pending, pending.id == move.id else { return }
        if opened { index = pending.index }
        self.pending = nil
    }

    func remove(resource: Resource) {
        remove { $0.resource == resource }
    }

    func removeFiles(matching isRemoved: (URL) -> Bool) {
        remove { location in
            guard case .file(let url) = location.resource else { return false }
            return isRemoved(url)
        }
    }

    func moveFiles(using destination: (URL) -> URL?) {
        for index in entries.indices {
            let location = entries[index]
            guard case .file(let url) = location.resource, let moved = destination(url) else { continue }
            entries[index] = Location(resource: .file(moved), selection: location.selection,
                                      markdown: location.markdown)
            if pending?.index == index { pending = nil }
        }
    }

    private func remove(matching isRemoved: (Location) -> Bool) {
        let survivors = entries.enumerated().filter { !isRemoved($0.element) }
        guard survivors.count != entries.count else { return }
        if let pending, let newIndex = survivors.firstIndex(where: { $0.offset == pending.index }) {
            self.pending = Move(id: pending.id, index: newIndex, location: pending.location)
        } else {
            pending = nil
        }
        index = survivors.lastIndex(where: { $0.offset <= index }) ?? -1
        entries = survivors.map(\.element)
    }
}
