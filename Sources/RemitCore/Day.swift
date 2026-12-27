import Foundation

/// A calendar date with no time and no zone: the number of days since 1970-01-01.
/// Due dates are days, not instants, so they never shift when a server or a customer changes time zone.
public struct Day: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public var n: Int

    public init(_ n: Int) { self.n = n }

    public init(year: Int, month: Int, day: Int) {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        n = era * 146_097 + doe - 719_468
    }

    public var civil: (year: Int, month: Int, day: Int) {
        let z = n + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }

    /// Strict "YYYY-MM-DD". 2026-02-30 is refused, not rolled over into March.
    public init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              text.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || $0 == 45 }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              y >= 1970, y <= 2200, m >= 1, m <= 12, d >= 1, d <= Day.daysIn(year: y, month: m)
        else { return nil }
        self.init(year: y, month: m, day: d)
    }

    public static func daysIn(year: Int, month: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    public var description: String {
        let c = civil
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    /// Monday is 1, Sunday is 7.
    public var weekday: Int { ((n % 7) + 7 + 3) % 7 + 1 }

    public func adding(days: Int) -> Day { Day(n + days) }

    /// Moves by whole months and lands on `anchor` (the schedule's intended day of the month) where the month
    /// has it, or on the month's last day where it does not: an anchor of 31 gives Jan 31, Feb 28, Mar 31.
    public func adding(months: Int, anchor: Int) -> Day {
        let c = civil
        let index = c.year * 12 + (c.month - 1) + months
        let y = index >= 0 ? index / 12 : (index - 11) / 12
        let m = index - y * 12 + 1
        return Day(year: y, month: m, day: min(max(anchor, 1), Day.daysIn(year: y, month: m)))
    }

    public var firstOfMonth: Day { let c = civil; return Day(year: c.year, month: c.month, day: 1) }

    /// "2026-03".
    public var monthKey: String { String(description.prefix(7)) }

    public static func < (a: Day, b: Day) -> Bool { a.n < b.n }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let d = Day(s) else { throw RemitError.invalid("“\(s)” is not a date (use YYYY-MM-DD)") }
        self = d
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }

    /// The calendar day it is at `epoch` seconds in the named time zone.
    public static func at(_ epoch: Int64, zone: String) -> Day {
        let tz = TimeZone(identifier: zone) ?? TimeZone(identifier: "UTC")!
        let offset = tz.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(epoch)))
        let local = epoch + Int64(offset)
        return Day(Int(local >= 0 ? local / 86_400 : (local - 86_399) / 86_400))
    }
}

/// Where the engine gets the time from. Tests and the demo data use a fixed clock.
public struct Clock: Sendable {
    public var now: @Sendable () -> Int64
    public init(now: @escaping @Sendable () -> Int64) { self.now = now }
    public static let system = Clock { Int64(Date().timeIntervalSince1970) }
    public static func fixed(_ epoch: Int64) -> Clock { Clock { epoch } }
}
