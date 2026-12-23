import CoreGraphics
import Darwin
import Foundation

/// What the Mac's processors and display do. Tests replace it.
public protocol SystemMeter: Sendable {
    func sample() -> ProcessorSample
    /// Too hot to run as fast as it can.
    var isHot: Bool { get }
    /// Of the main display, in hertz.
    var refreshRate: Double? { get }
}

/// Processor time used so far, by every process and by the whole Mac.
public struct ProcessorSample: Sendable, Hashable {
    public struct Process: Sendable, Hashable {
        /// Of the executable.
        public var path: String
        public var seconds: Double

        public init(path: String, seconds: Double) {
            self.path = path
            self.seconds = seconds
        }
    }

    public var taken: Date
    public var processes: [Int32: Process]
    /// Of all cores together, also of processes that have ended.
    public var busySeconds: Double

    public init(taken: Date, processes: [Int32: Process], busySeconds: Double) {
        self.taken = taken
        self.processes = processes
        self.busySeconds = busySeconds
    }
}

public struct MacMeter: SystemMeter {
    public init() {}

    public var isHot: Bool { [.serious, .critical].contains(ProcessInfo.processInfo.thermalState) }

    public var refreshRate: Double? {
        let rate = CGDisplayCopyDisplayMode(CGMainDisplayID())?.refreshRate ?? 0
        return rate > 0 ? rate : nil
    }

    public func sample() -> ProcessorSample {
        // `ps` also sees other users' processes, such as WindowServer. libproc doesn't.
        let ps = Foundation.Process(), pipe = Pipe()
        ps.executableURL = URL(filePath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,cputime=,comm="]
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        var processes: [Int32: ProcessorSample.Process] = [:]
        if (try? ps.run()) != nil {
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            ps.waitUntilExit()
            processes = Self.parse(String(decoding: data, as: UTF8.self))
        }
        return ProcessorSample(taken: .now, processes: processes, busySeconds: Self.busySeconds())
    }

    /// Lines such as "  412   1:02.50 /usr/libexec/x". The time is minutes and
    /// seconds, with hours before them on some Macs.
    static func parse(_ output: String) -> [Int32: ProcessorSample.Process] {
        var processes: [Int32: ProcessorSample.Process] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]) else { continue }
            let time = parts[1].split(separator: ":").reduce(Optional(0.0)) { total, part in
                total.flatMap { total in Double(part).map { total * 60 + $0 } }
            }
            guard let time else { continue }
            processes[pid] = .init(path: String(parts[2]), seconds: time)
        }
        return processes
    }

    private static func busySeconds() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let (user, system, _, nice) = info.cpu_ticks
        return (Double(user) + Double(system) + Double(nice)) / Double(sysconf(_SC_CLK_TCK))
    }
}
