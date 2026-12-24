import Foundation
import LoomCore
#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct LoomTickBudget {
    public var budgetMs: Double = 4
    public var lastMs: Double = 0
    public var maxMs: Double = 0
    public var overruns = 0
    public var ticks = 0
    public var frozen = false
    public var diagnostic = ""

    static let overrunsToFreeze = 8
    static let warmupTicks = 30

    static func threadMilliseconds() -> Double? {
        #if os(Windows)
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetThreadTimes(GetCurrentThread(), &created, &exited, &kernel, &user) else { return nil }
        func ticks(_ t: FILETIME) -> UInt64 { UInt64(t.dwHighDateTime) << 32 | UInt64(t.dwLowDateTime) }
        return Double(ticks(kernel) + ticks(user)) / 10_000
        #else
        var now = timespec()
        guard clock_gettime(CLOCK_THREAD_CPUTIME_ID, &now) == 0 else { return nil }
        return Double(now.tv_sec) * 1000 + Double(now.tv_nsec) / 1e6
        #endif
    }

    static func defaultMs(_ trust: LoomTrust) -> Double {
        switch trust {
        case .untrusted: return 2
        case .user: return 4
        case .app: return 8
        }
    }

    var value: Value {
        .record(["budgetMs": .double(budgetMs), "lastMs": .double(lastMs), "maxMs": .double(maxMs),
                 "frozen": .bool(frozen), "diagnostic": .string(diagnostic)])
    }

    mutating func configure(_ fields: LoomRecord?, trust: LoomTrust) {
        let limit = Self.defaultMs(trust)
        let requested = fields?["tickBudget"]?.asDouble ?? limit
        budgetMs = max(0.0001, min(limit, requested.isFinite ? requested : limit))
    }

    mutating func record(_ ms: Double) -> Bool {
        ticks += 1
        guard ticks > LoomTickBudget.warmupTicks else { return false }
        lastMs = ms
        maxMs = max(maxMs, ms)
        if ms > budgetMs { overruns += 1 } else { overruns = max(0, overruns - 1) }
        guard !frozen, overruns >= LoomTickBudget.overrunsToFreeze || ms > max(budgetMs * 8, 100) else { return false }
        frozen = true
        diagnostic = String(format: "on fixedTick took %.2f ms, over its %.2f ms budget; document physics logic is frozen", ms, budgetMs)
        return true
    }
}
