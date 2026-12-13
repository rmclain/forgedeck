import Darwin
import ForgeDeckKit
import Foundation
import Testing

struct MemoryGuardTests {
    @Test func levelsFollowTheShareOfPhysicalMemory() {
        let gb: UInt64 = 1 << 30
        #expect(MemoryGuard.level(total: 4 * gb, physical: 32 * gb) == .ok)
        #expect(MemoryGuard.level(total: 9 * gb, physical: 32 * gb) == .warn)
        // The night three headless Chromes held 42 GB under one terminal.
        #expect(MemoryGuard.level(total: 42 * gb, physical: 32 * gb) == .stop)
        #expect(MemoryGuard.level(total: 42 * gb, physical: 0) == .ok)
    }

    @Test func theLargestProcessIsStoppedButNeverTheShell() {
        let usage = [MemoryGuard.Usage(pid: 10, name: "zsh", bytes: 50_000_000_000),
                     MemoryGuard.Usage(pid: 11, name: "node", bytes: 200_000_000),
                     MemoryGuard.Usage(pid: 12, name: "Google Chrome for Testing", bytes: 15_000_000_000)]
        #expect(MemoryGuard.victim(usage, root: 10)?.name == "Google Chrome for Testing")
        #expect(MemoryGuard.victim([usage[0]], root: 10) == nil)
    }

    @Test func aRealProcessTreeIsMeasured() {
        let usage = MemoryGuard.usage(tree: getpid())
        #expect(usage.first { $0.pid == getpid() }.map { $0.bytes > 0 } == true)
    }
}
