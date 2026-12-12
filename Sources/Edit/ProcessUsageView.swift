import AppKit

@MainActor
final class ProcessUsageView: NSView {
    private let cpu = Metric(id: "cpu", name: "CPU", color: .systemTeal, minimumHistorySpan: 5,
                             help: "Average CPU since the previous sample. A full bar is one logical CPU (100%).")
    private let memory = Metric(id: "memory", name: "RAM", color: .systemPurple, minimumHistorySpan: 1_048_576,
                                help: "Physical memory footprint. The bar shows the share of the sum of the cards in this window.")
    private let readings = NSStackView()
    private var pid: pid_t?
    private var sampleTime: UInt64?
    private var totalMemory: UInt64?

    init() {
        super.init(frame: .zero)
        identifier = .init("Edit.LanguageServer.usage")
        for metric in [cpu, memory] { readings.addArrangedSubview(metric) }
        readings.orientation = .vertical
        readings.alignment = .width
        readings.distribution = .fillEqually
        readings.spacing = 4
        readings.translatesAutoresizingMaskIntoConstraints = false
        addSubview(readings)
        let compactWidth = readings.widthAnchor.constraint(equalToConstant: 80)
        compactWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            readings.topAnchor.constraint(equalTo: topAnchor),
            readings.bottomAnchor.constraint(equalTo: bottomAnchor),
            readings.trailingAnchor.constraint(equalTo: trailingAnchor),
            compactWidth,
            cpu.widthAnchor.constraint(equalTo: readings.widthAnchor),
            memory.widthAnchor.constraint(equalTo: readings.widthAnchor),
            heightAnchor.constraint(equalToConstant: 38),
        ])
    }

    required init?(coder: NSCoder) { nil }

    var readingsLeadingAnchor: NSLayoutXAxisAnchor { readings.leadingAnchor }
    var readingsWidthAnchor: NSLayoutDimension { readings.widthAnchor }

    func clearIfProcessChanged(to pid: pid_t?) {
        if self.pid != pid { update([], pid: pid) }
    }

    func update(_ history: [ProcessUsageSample], totalMemory: UInt64? = nil, pid: pid_t? = nil) {
        let latest = history.last
        let sampleTime = latest?.uptimeNanoseconds
        if sampleTime == self.sampleTime && pid == self.pid && totalMemory == self.totalMemory { return }
        self.pid = pid
        self.sampleTime = sampleTime
        self.totalMemory = totalMemory
        let percent = latest?.usage.cpuPercent
        let bytes = latest?.usage.memoryBytes
        let memoryShare = bytes.flatMap { bytes in
            totalMemory.map { Double(bytes) / Double(max(1, $0)) }
        }
        let points = history.map { sample in
            let age = (sampleTime ?? sample.uptimeNanoseconds) - sample.uptimeNanoseconds
            let position = 1 - Double(age) / Double(ProcessUsageSample.historyDurationNanoseconds)
            return (position, sample.usage)
        }
        cpu.update(text: percent.map { String(format: "%.1f%%", $0) }, fraction: percent.map { $0 / 100 },
                   samples: points.compactMap { position, usage in usage.cpuPercent.map { (position, $0) } })
        memory.update(text: bytes.map {
            ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .memory)
        }, fraction: memoryShare, samples: points.map { (position, usage) in (position, Double(usage.memoryBytes)) })
        needsDisplay = true
    }

#if EDIT_AGENT_CHECKS
    var chartSamplesForCheck: (cpu: [Double], memory: [Double]) {
        (cpu.samples.map(\.value), memory.samples.map(\.value))
    }
#endif

    override func draw(_ dirtyRect: NSRect) {
        for metric in [cpu, memory] {
            let row = metric.convert(metric.bounds, to: self)
            metric.drawHistory(in: NSRect(x: bounds.minX, y: row.minY, width: bounds.width, height: row.height))
        }
    }

    private final class Metric: NSView {
        private let color: NSColor
        private let minimumHistorySpan: Double
        private let reading = NSTextField(labelWithString: "—")
        private(set) var samples: [(position: Double, value: Double)] = []
        private var fraction: Double?

        init(id: String, name: String, color: NSColor, minimumHistorySpan: Double, help: String) {
            self.color = color
            self.minimumHistorySpan = minimumHistorySpan
            super.init(frame: .zero)
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 10, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.setAccessibilityElement(false)
            reading.identifier = .init("Edit.LanguageServer.usage.\(id)")
            reading.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            reading.lineBreakMode = .byTruncatingTail
            reading.alignment = .right
            reading.setAccessibilityLabel(name)
            toolTip = help
            reading.setAccessibilityHelp(help)
            for view in [label, reading] {
                view.setContentCompressionResistancePriority(.required, for: .horizontal)
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor),
                label.firstBaselineAnchor.constraint(equalTo: reading.firstBaselineAnchor),
                reading.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 4),
                reading.trailingAnchor.constraint(equalTo: trailingAnchor),
                reading.topAnchor.constraint(equalTo: topAnchor),
            ])
        }

        required init?(coder: NSCoder) { nil }

        func update(text: String?, fraction: Double?, samples: [(position: Double, value: Double)]) {
            reading.stringValue = text ?? "—"
            self.fraction = fraction
            self.samples = samples
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let bar = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: 2.5)
            let track = NSBezierPath(roundedRect: bar, xRadius: 1.25, yRadius: 1.25)
            NSColor.labelColor.withAlphaComponent(0.16).setFill()
            track.fill()
            guard let fraction, fraction > 0 else { return }
            let width = min(fraction, 1) * bar.width
            let fill = NSRect(x: bar.minX, y: bar.minY, width: width, height: bar.height)
            color.setFill()
            NSBezierPath(roundedRect: fill, xRadius: min(width / 2, 1.25), yRadius: 1.25).fill()
        }

        func drawHistory(in row: NSRect) {
            let values = samples.map(\.value)
            guard samples.count > 1, let low = values.min(), let high = values.max(),
                  let context = NSGraphicsContext.current?.cgContext else { return }
            let span = max(high - low, minimumHistorySpan)
            let midpoint = (high + low) / 2
            let points = samples.map { position, value in
                NSPoint(x: row.minX + position * row.width, y: row.midY + (row.height - 3) * (value - midpoint) / span)
            }
            guard let first = points.first, let last = points.last else { return }
            let line = NSBezierPath()
            line.move(to: first)
            for point in points.dropFirst() { line.line(to: point) }
            let fill = NSBezierPath()
            fill.append(line)
            fill.line(to: NSPoint(x: last.x, y: row.minY))
            fill.line(to: NSPoint(x: first.x, y: row.minY))
            fill.close()

            func draw(_ path: CGPath, opacity: CGFloat) {
                // Keep the trace strongest between the title and the current reading.
                guard let gradient = NSGradient(colorsAndLocations:
                    (color.withAlphaComponent(opacity * 0.12), 0),
                    (color.withAlphaComponent(opacity), 0.48),
                    (color.withAlphaComponent(opacity * 0.26), 0.88)) else { return }
                context.saveGState()
                context.addPath(path)
                context.clip()
                gradient.draw(from: NSPoint(x: row.minX, y: row.midY),
                              to: NSPoint(x: row.maxX, y: row.midY), options: [.drawsAfterEndingLocation])
                context.restoreGState()
            }
            draw(fill.cgPath, opacity: 0.11)
            draw(line.cgPath.copy(strokingWithWidth: 1, lineCap: .round, lineJoin: .round, miterLimit: 2), opacity: 0.62)
        }
    }
}
