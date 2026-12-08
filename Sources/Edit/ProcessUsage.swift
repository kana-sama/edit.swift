import Darwin
import Foundation

struct ProcessUsage: Sendable {
    let memoryBytes: UInt64
    let cpuPercent: Double?
}

struct ProcessUsageSample: Sendable {
    static let historyDurationNanoseconds: UInt64 = 120_000_000_000
    let uptimeNanoseconds: UInt64
    let usage: ProcessUsage
}

enum ProcessUsageGroup: Hashable, Sendable {
    case edit
    case terminals
    case languageServer(pid_t)
}

struct ProcessUsageSnapshot: Sendable {
    private struct ProcessSample: Sendable {
        let startTime: UInt64
        let cpuTime: UInt64
        let memoryBytes: UInt64
    }

    private struct Totals {
        var memory: UInt64 = 0
        var cpu: UInt64 = 0

        func usage(elapsed: Double?) -> ProcessUsage {
            ProcessUsage(memoryBytes: memory, cpuPercent: elapsed.map { Double(cpu) / $0 * 100 })
        }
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

    func survivingGroups(_ groups: [pid_t: ProcessUsageGroup], since previous: Self?) -> [pid_t: ProcessUsageGroup] {
        groups.filter { pid, _ in
            guard let sample = processes[pid] else { return false }
            return sample.startTime == previous?.processes[pid]?.startTime
        }
    }

    func usage(for root: pid_t, since previous: Self?, grouping roots: [pid_t: ProcessUsageGroup] = [:])
        -> [ProcessUsageGroup: ProcessUsage] {
        guard let rootSample = processes[root] else { return [:] }
        var elapsed: Double?
        // libproc reports CPU time in the same absolute time units as mach_absolute_time.
        if let previous, previous.processes[root]?.startTime == rootSample.startTime, sampledAt > previous.sampledAt {
            elapsed = Double(sampledAt - previous.sampledAt)
        }
        var pending = [(pid: root, group: ProcessUsageGroup.edit)]
        var visited: Set<pid_t> = []
        var totals: [ProcessUsageGroup: Totals] = [.edit: Totals(), .terminals: Totals()]
        while let (pid, parentGroup) = pending.popLast() {
            guard visited.insert(pid).inserted else { continue }
            let group = parentGroup == .edit ? roots[pid] ?? .edit : parentGroup
            for child in children[pid] ?? [] { pending.append((child, group)) }
            guard let sample = processes[pid] else { continue }
            var cpu: UInt64 = 0
            if let previous, elapsed != nil {
                if let old = previous.processes[pid], old.startTime == sample.startTime {
                    cpu = sample.cpuTime - min(old.cpuTime, sample.cpuTime)
                } else if sample.startTime >= previous.sampledAt {
                    cpu = sample.cpuTime
                }
            }
            totals[group, default: Totals()].memory += sample.memoryBytes
            totals[group, default: Totals()].cpu += cpu
        }
        return totals.mapValues { $0.usage(elapsed: elapsed) }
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

    private let root = getpid()
    private let interval: Duration
    private let processGroups: () -> [pid_t: ProcessUsageGroup]
    private let observers = NSHashTable<Observation>.weakObjects()
    private var current: ProcessUsageSnapshot?
    private var sampledGroups: [pid_t: ProcessUsageGroup] = [:]
    private var trackedGroups: [pid_t: ProcessUsageGroup] = [:]
    private(set) var readings: [ProcessUsageGroup: ProcessUsage] = [:]
    private(set) var history: [ProcessUsageGroup: [ProcessUsageSample]] = [:]
    private var timer: Task<Void, Never>?
    private var measurement: Task<Void, Never>?

    init(interval: Duration = .seconds(5), processGroups: @escaping () -> [pid_t: ProcessUsageGroup] = { [:] }) {
        self.interval = interval
        self.processGroups = processGroups
    }

    func hasReadings(for pids: [pid_t]) -> Bool {
        sampledGroups == processGroups() && readings[.edit]?.cpuPercent != nil &&
            pids.allSatisfy { readings[.languageServer($0)]?.cpuPercent != nil }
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
        let (root, previous, previousGroups) = (root, current, trackedGroups)
        let task = Task { [weak self] in
            guard let groups = self?.processGroups() else { return }
            let (sample, time, surviving, tracked, readings) = await Task.detached(priority: .utility) {
                let time = DispatchTime.now().uptimeNanoseconds
                let sample = ProcessUsageSnapshot.read(root: root)
                // Keep already sampled processes in their group while they shut down.
                let surviving = sample.survivingGroups(previousGroups, since: previous)
                let tracked = surviving.merging(groups) { _, live in live }
                return (sample, time, surviving, tracked, sample.usage(for: root, since: previous, grouping: tracked))
            }.value
            guard !Task.isCancelled, let self else { return }
            current = sample
            sampledGroups = groups
            trackedGroups = tracked
            self.readings = readings
            record(readings, at: time, surviving: surviving)
            measurement = nil
            for observer in observers.allObjects { observer.update() }
        }
        measurement = task
        await task.value
    }

    private func record(_ readings: [ProcessUsageGroup: ProcessUsage], at time: UInt64,
                        surviving: [pid_t: ProcessUsageGroup]) {
        let limit = 32
        var nextHistory: [ProcessUsageGroup: [ProcessUsageSample]] = [:]
        for (group, usage) in readings {
            var samples = history[group] ?? []
            if case let .languageServer(pid) = group, surviving[pid] != group { samples.removeAll() }
            samples.removeAll { time - $0.uptimeNanoseconds > ProcessUsageSample.historyDurationNanoseconds }
            samples.append(ProcessUsageSample(uptimeNanoseconds: time, usage: usage))
            if samples.count > limit { samples.removeFirst(samples.count - limit) }
            nextHistory[group] = samples
        }
        history = nextHistory
    }
}
