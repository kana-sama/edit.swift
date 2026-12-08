import AppKit

@MainActor
final class ProcessUsageView: NSStackView {
    private let cpu = Metric(name: "CPU", color: .systemTeal, minimumScale: 100,
                             help: "Average CPU since the previous sample. 100% is one fully used logical CPU.")
    private let memory = Metric(name: "Memory", color: .systemPurple, minimumScale: 1,
                                help: "Total physical memory footprint of the sampled processes.")
    private var pid: pid_t?
    private var sampleTime: UInt64?

    init() {
        super.init(frame: .zero)
        identifier = .init("Edit.LanguageServer.usage")
        orientation = .vertical
        alignment = .leading
        distribution = .fillEqually
        spacing = 4
        addArrangedSubview(cpu)
        addArrangedSubview(memory)
        NSLayoutConstraint.activate([
            cpu.widthAnchor.constraint(equalTo: widthAnchor),
            memory.widthAnchor.constraint(equalTo: widthAnchor),
            heightAnchor.constraint(equalToConstant: 38),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func clearIfProcessChanged(to pid: pid_t?) {
        if self.pid != pid { update(nil, pid: pid) }
    }

    func update(_ usage: ProcessUsage?, pid: pid_t? = nil, sampleTime: UInt64? = nil) {
        if let sampleTime, self.sampleTime == sampleTime, pid == self.pid { return }
        if usage == nil || self.pid != pid {
            cpu.clear()
            memory.clear()
        }
        self.pid = pid
        self.sampleTime = sampleTime
        let percent = usage?.cpuPercent
        cpu.update(percent, text: percent.map { String(format: "%.1f%%", $0) })
        let bytes = usage?.memoryBytes
        memory.update(bytes.map(Double.init), text: bytes.map {
            ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .memory)
        })
    }

    private final class Metric: NSView {
        private let name: String
        private let color: NSColor
        private let minimumScale: Double
        private let label = NSTextField(labelWithString: "")
        private var samples: [Double] = []
        private static let sampleLimit = 24

        init(name: String, color: NSColor, minimumScale: Double, help: String) {
            self.name = name
            self.color = color
            self.minimumScale = minimumScale
            super.init(frame: .zero)
            label.identifier = .init("Edit.LanguageServer.usage.\(name.lowercased())")
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            label.toolTip = help
            toolTip = help
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            update(nil, text: nil)
        }

        required init?(coder: NSCoder) { nil }

        func clear() {
            samples.removeAll(keepingCapacity: true)
        }

        func update(_ value: Double?, text: String?) {
            label.stringValue = "\(name) \(text ?? "—")"
            if let value {
                samples.append(value)
                if samples.count > Self.sampleLimit { samples.removeFirst() }
            }
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let shape = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            NSColor.labelColor.withAlphaComponent(0.055).setFill()
            shape.fill()
            guard samples.count > 1 else { return }

            let scale = max(samples.max() ?? 0, minimumScale)
            let step = rect.width / CGFloat(Self.sampleLimit - 1)
            let start = rect.maxX - CGFloat(samples.count - 1) * step
            let points = samples.enumerated().map { index, value in
                NSPoint(x: start + CGFloat(index) * step, y: rect.minY + 2 + (rect.height - 4) * value / scale)
            }
            let line = NSBezierPath()
            line.move(to: points[0])
            for point in points.dropFirst() { line.line(to: point) }
            let fill = NSBezierPath()
            fill.append(line)
            fill.line(to: NSPoint(x: rect.maxX, y: rect.minY))
            fill.line(to: NSPoint(x: start, y: rect.minY))
            fill.close()

            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            color.withAlphaComponent(0.13).setFill()
            fill.fill()
            color.withAlphaComponent(0.55).setStroke()
            line.lineWidth = 1
            line.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}
