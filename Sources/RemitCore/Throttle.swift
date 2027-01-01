import Foundation

/// Slows down repeated failures. The first few cost nothing; after that each one is followed by a wait that doubles up to
/// a limit, never longer, so somebody guessing at an account cannot keep its owner out for long.
final class Throttle: @unchecked Sendable {
    struct Rule { var key: String; var free: Int; var longest: Int64 }

    private struct Entry { var count = 0; var until: Int64 = 0; var last: Int64 = 0 }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    /// Places each account has been signed in to from. Strangers failing at an account do not slow its owner down there.
    private var familiar: Set<String> = []
    /// Quiet for this long, and the failures are forgotten.
    static let memory: Int64 = 15 * 60
    private static let most = 20_000

    /// Counts an attempt before it is tried, so many at once cannot slip in ahead of the count.
    /// Returns how many seconds to wait when it is too soon, in which case nothing is counted.
    func begin(_ rules: [Rule], now: Int64) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        if entries.count > Throttle.most { entries = entries.filter { now - $0.value.last < Throttle.memory } }
        for rule in rules {
            if let e = entries[rule.key], now - e.last >= Throttle.memory { entries[rule.key] = nil }
        }
        if let wait = rules.compactMap({ entries[$0.key] }).map({ $0.until - now }).max(), wait > 0 { return wait }
        for rule in rules {
            var e = entries[rule.key] ?? Entry()
            e.count += 1
            e.last = now
            if e.count >= rule.free { e.until = now + min(rule.longest, 5 << Int64(min(e.count - rule.free, 10))) }
            entries[rule.key] = e
        }
        return nil
    }

    /// The attempt was good after all: `cleared` starts afresh, and the others forget this one.
    func succeeded(_ rules: [Rule], clearing cleared: String) {
        lock.lock()
        defer { lock.unlock() }
        for rule in rules {
            guard var e = entries[rule.key] else { continue }
            e.count -= 1
            e.until = 0
            entries[rule.key] = rule.key == cleared || e.count <= 0 ? nil : e
        }
    }

    func isFamiliar(_ place: String) -> Bool { lock.lock(); defer { lock.unlock() }; return familiar.contains(place) }
    func remember(_ place: String) {
        lock.lock()
        defer { lock.unlock() }
        if familiar.count >= Throttle.most { familiar = [] }
        familiar.insert(place)
    }
}
