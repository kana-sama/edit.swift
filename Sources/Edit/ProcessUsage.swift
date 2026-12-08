import Darwin
import Foundation

struct ProcessUsage: Sendable {
    let memoryBytes: UInt64
    let cpuPercent: Double?
}

struct ProcessUsageSnapshot: Sendable {
    private struct ProcessSample: Sendable {
        let startTime: UInt64
        let cpuTime: UInt64
        let memoryBytes: UInt64
    }

    private let processes: [pid_t: ProcessSample]
    private let children: [pid_t: [pid_t]]
    let sampledAt: UInt64

    static func read(root: pid_t) -> Self {
        let sampledAt = mach_absolute_time()
        var processes: [pid_t: ProcessSample] = [:]
        var children: [pid_t: [pid_t]] = [:]
        var pending = [root]
        var visited: Set<pid_t> = []
        while let pid = pending.popLast() {
            guard visited.insert(pid).inserted else { continue }
            var usage = rusage_info_v0()
            let status = withUnsafeMutableBytes(of: &usage) { buffer in
                proc_pid_rusage(pid, RUSAGE_INFO_V0, buffer.baseAddress?.assumingMemoryBound(to: rusage_info_t?.self))
            }
            // The child enumeration can race with process exit. Follow its children even if the usage is unavailable.
            if status == 0 && usage.ri_proc_exit_abstime == 0 {
                processes[pid] = ProcessSample(startTime: usage.ri_proc_start_abstime,
                                               cpuTime: usage.ri_user_time + usage.ri_system_time,
                                               memoryBytes: usage.ri_phys_footprint)
            }
            let descendants = childPIDs(of: pid)
            children[pid] = descendants
            pending.append(contentsOf: descendants)
        }
        return Self(processes: processes, children: children, sampledAt: sampledAt)
    }

    func usage(for root: pid_t, since previous: Self?) -> ProcessUsage? {
        guard let rootSample = processes[root] else { return nil }
        var elapsed: Double?
        // libproc reports CPU time in the same absolute time units as mach_absolute_time.
        if let previous, previous.processes[root]?.startTime == rootSample.startTime, sampledAt > previous.sampledAt {
            elapsed = Double(sampledAt - previous.sampledAt)
        }
        var pending = [root]
        var visited: Set<pid_t> = []
        var memory: UInt64 = 0
        var cpu: UInt64 = 0
        while let pid = pending.popLast() {
            guard visited.insert(pid).inserted else { continue }
            pending.append(contentsOf: children[pid] ?? [])
            guard let sample = processes[pid] else { continue }
            memory += sample.memoryBytes
            if let previous, elapsed != nil {
                if let old = previous.processes[pid], old.startTime == sample.startTime {
                    cpu += sample.cpuTime - min(old.cpuTime, sample.cpuTime)
                } else if sample.startTime >= previous.sampledAt {
                    cpu += sample.cpuTime
                }
            }
        }
        return ProcessUsage(memoryBytes: memory, cpuPercent: elapsed.map { Double(cpu) / $0 * 100 })
    }

    private static func childPIDs(of pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 16)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                Int(proc_listchildpids(pid, bytes.baseAddress, Int32(bytes.count)))
            }
            if count < buffer.count { return Array(buffer.prefix(max(0, count)).filter { $0 > 0 }) }
            buffer = [pid_t](repeating: 0, count: buffer.count * 2)
        }
    }
}

@MainActor
final class ProcessUsageMonitor {
    @MainActor
    final class Observation {
        let update: () -> Void
        init(_ update: @escaping () -> Void) { self.update = update }
    }

    let root = getpid()
    private let interval: Duration
    private let observers = NSHashTable<Observation>.weakObjects()
    private var previous: ProcessUsageSnapshot?
    private var current: ProcessUsageSnapshot?
    private var timer: Task<Void, Never>?
    private var measurement: Task<Void, Never>?

    init(interval: Duration = .seconds(5)) {
        self.interval = interval
    }

    var sampleTime: UInt64? { current?.sampledAt }

    func usage(for pid: pid_t) -> ProcessUsage? {
        current?.usage(for: pid, since: previous)
    }

    func hasReadings(for pids: [pid_t]) -> Bool {
        usage(for: root)?.cpuPercent != nil && pids.allSatisfy { usage(for: $0)?.cpuPercent != nil }
    }

    func observe(_ update: @escaping () -> Void) -> Observation {
        let observation = Observation(update)
        observers.add(observation)
        return observation
    }

    func start() {
        guard timer == nil else { return }
        let interval = interval
        timer = Task { [weak self] in
            while !Task.isCancelled {
                guard let hasSample = self.map({ $0.current != nil }) else { return }
                await self?.measure()
                let delay = hasSample ? interval : min(interval, .milliseconds(250))
                do { try await Task.sleep(for: delay) } catch { return }
            }
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        measurement?.cancel()
        measurement = nil
    }

    func prepareReadings(for pids: [pid_t]) async {
        guard !hasReadings(for: pids), !Task.isCancelled else { return }
        await measure()
        guard !hasReadings(for: pids), !Task.isCancelled else { return }
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        await measure()
    }

    private func measure() async {
        if let measurement { await measurement.value; return }
        let root = root
        let task = Task { [weak self] in
            let sample = await Task.detached(priority: .utility) { ProcessUsageSnapshot.read(root: root) }.value
            guard !Task.isCancelled, let self else { return }
            previous = current
            current = sample
            measurement = nil
            for observer in observers.allObjects { observer.update() }
        }
        measurement = task
        await task.value
    }
}
