import Foundation

struct PlaydateCrashReports: Sendable {
    struct Entry: Equatable, Sendable {
        let file: String
        let timestamp: String
        let text: String
    }

    let entries: [Entry]

    init(at mount: URL) {
        entries = ["errorlog.txt", "crashlog.txt"].compactMap { file in
            guard let handle = try? FileHandle(forReadingFrom: mount.appendingPathComponent(file)) else { return nil }
            defer { try? handle.close() }
            return try? Self.latestEntry(in: handle, file: file)
        }
    }

    private static func latestEntry(in handle: FileHandle, file: String) throws -> Entry? {
        let end = try handle.seekToEnd()
        let limit: UInt64 = 64 * 1024
        try handle.seek(toOffset: end > limit ? end - limit : 0)
        let data = try handle.read(upToCount: Int(limit)) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        let header = /(?m)^(?:--- (?:crash|watchdog reset) at )?([0-9]{4}\/[0-9]{2}\/[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2})(?:---)?\r?$/
        // Forced resets in crashlog.txt are separate records and may follow a crash.
        let boundary = #/(?m)^--- forced reset at /#
        guard let match = text.matches(of: header).last else { return nil }
        let endIndex = text[match.range.upperBound...].firstMatch(of: boundary)?.range.lowerBound ?? text.endIndex
        let entry = text[match.range.lowerBound..<endIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        return Entry(file: file, timestamp: String(match.1), text: entry)
    }

    func newEntries(since previous: Self?) -> [Entry] {
        if let previous { return entries.filter { !previous.entries.contains($0) } }
        let latest = entries.map(\.timestamp).max()
        return entries.filter { $0.timestamp == latest }
    }
}
