import Foundation

enum PlaydateSerialCheck {
    static func run() throws {
        let header = Data("~screen:\n".utf8)
        let trailer = Data("\r\n".utf8)
        // Pixel bytes are opaque, including an entire text header or a newline in the image.
        var first = Data((0..<12000).map { UInt8(truncatingIfNeeded: $0) })
        first.replaceSubrange(51..<(51 + header.count), with: header)
        let second = Data(first.reversed())
        var decoder = PlaydateSerialDecoder()
        var frames: [Data] = []
        var lines: [String] = []
        func feed(_ data: Data) {
            for start in stride(from: 0, to: data.count, by: 173) {
                let end = min(start + 173, data.count)
                decoder.receive(Data(data[start..<end]), frame: { frames.append($0) }, line: { lines.append($0) })
            }
        }
        feed(Data("start ü\n".utf8) + header + first + trailer + Data("button A\r\n".utf8))
        // One observed failure during a game switch is a truncated framebuffer immediately
        // followed by the next USB response. The stale partial picture must never reach the LCD.
        feed(header + second.prefix(9100) + header + second + trailer)
        feed(header + second.prefix(55))
        decoder.discardIncompleteResponse()
        feed(Data([0xff, 0x00]) + header + first + trailer + Data("ready\n".utf8))
        guard frames == [first, second, first], lines == ["start ü", "button A", "ready"] else {
            throw NSError(domain: "PlaydateSerialCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Keep complete USB frames and game logs in order across truncated reads."
            ])
        }

        var version = PlaydateVersionReply()
        guard !version.consume("crashed=1"),
              version.consume("~version:"),
              version.consume("build=3.0.2-fixture"),
              version.consume("crashed=1"),
              version.consume("pcbver=0x13"),
              version.crashed, version.finished, !version.consume("game log") else {
            throw PlaydateBuildError("Recognize a crash flag in the firmware version response.")
        }

        decoder.discardIncompleteResponse()
        decoder.expectsVersion = true
        lines.removeAll()
        feed(Data([0xff, 0x00]) + Data("~version:\r\nbuild=3.0.2-fixture\r\ncrashed=1\r\n".utf8))
        guard lines == ["~version:", "build=3.0.2-fixture", "crashed=1"] else {
            throw PlaydateBuildError("Read the version reply after a truncated framebuffer.")
        }
    }
}
