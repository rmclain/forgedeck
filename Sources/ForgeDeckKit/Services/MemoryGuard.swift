import Darwin
import Foundation

// Watches how much memory each in-app terminal's processes use. macOS charges a child's memory to the app that started
// it, so an agent's test that starts a runaway browser (three headless Chromes at 15 GB each, once) shows up as
// ForgeDeck using 43 GB, swaps the Mac to a halt, and ends in the Force Quit window. The guard measures each terminal's
// whole process tree, warns once it holds a large share of the Mac's memory, and past a hard limit stops the largest
// process in it (never the terminal's own shell), so the agent and the Mac keep going.

public enum MemoryGuard {
    /// A terminal's processes holding this share of physical memory get a warning.
    public static let warnFraction = 0.25
    /// Past this share, the largest process under the terminal is stopped.
    public static let stopFraction = 0.5
    /// How often the app measures.
    public static let interval: TimeInterval = 10

    public struct Usage: Hashable, Sendable {
        public var pid: pid_t
        public var name: String
        public var bytes: UInt64
        public init(pid: pid_t, name: String, bytes: UInt64) {
            self.pid = pid
            self.name = name
            self.bytes = bytes
        }
    }

    public enum Level: Int, Comparable, Sendable {
        case ok, warn, stop
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public static var physicalMemory: UInt64 { ProcessInfo.processInfo.physicalMemory }

    public static func level(total: UInt64, physical: UInt64 = physicalMemory) -> Level {
        guard physical > 0 else { return .ok }
        let share = Double(total) / Double(physical)
        return share >= stopFraction ? .stop : share >= warnFraction ? .warn : .ok
    }

    /// The memory a process holds, as Activity Monitor and the Force Quit window count it (its physical footprint,
    /// swapped and compressed pages included). nil for a process that ended or that this user cannot read.
    public static func footprint(of pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    /// The root and everything started under it, largest first.
    public static func usage(tree root: pid_t) -> [Usage] {
        guard root > 0 else { return [] }
        return ([root] + ProcessInspector.descendants(of: root)).compactMap { pid in
            footprint(of: pid).map { Usage(pid: pid, name: ProcessInspector.name(of: pid) ?? "process \(pid)", bytes: $0) }
        }.sorted { $0.bytes > $1.bytes }
    }

    /// The process to stop when a tree is over the limit: the largest one that is not the terminal's own shell.
    public static func victim(_ usage: [Usage], root: pid_t) -> Usage? {
        usage.filter { $0.pid != root }.max { $0.bytes < $1.bytes }
    }

    public static func describe(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }
}
