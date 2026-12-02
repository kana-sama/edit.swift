import Foundation

/// Lean reports the location of the command keyword. The output belongs to its source line.
struct LeanInlineOutput: Equatable, Sendable {
    var sourceLine: NSRange
    let message: String

    init?(_ diagnostic: LeanMessage, in index: LSPTextIndex) {
        guard diagnostic.severity == 3, !diagnostic.isSilent,
              let range = index.nsRange(diagnostic.range, clampingColumns: false),
              let end = index.lineContentEnd(at: diagnostic.range.start.line) else { return nil }
        let start = range.location - diagnostic.range.start.character
        sourceLine = NSRange(location: start, length: end - start)
        message = diagnostic.message
    }

    func remapped(after changes: [EditorTextChange], in source: NSString) -> Self? {
        var output = self
        for change in changes {
            if change.range.upperBound <= sourceLine.location {
                output.sourceLine.location += change.delta
            } else if change.range.location < sourceLine.upperBound {
                return nil
            }
        }
        guard output.sourceLine.location >= 0, output.sourceLine.upperBound <= source.length else { return nil }
        let line = LineEditing.line(at: output.sourceLine.location, in: source)
        guard line.start == output.sourceLine.location, line.contentEnd == output.sourceLine.upperBound else { return nil }
        return output
    }
}
