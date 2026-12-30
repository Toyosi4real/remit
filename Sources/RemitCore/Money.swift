import Foundation

/// A failure the caller caused: bad input, a rule that forbids the action, or something missing.
public struct RemitError: Error, Equatable, CustomStringConvertible {
    public enum Kind: String, Sendable { case invalid, notFound, conflict }
    public let kind: Kind
    public let message: String
    public init(_ kind: Kind, _ message: String) { self.kind = kind; self.message = message }
    public var description: String { message }
    public static func invalid(_ m: String) -> RemitError { .init(.invalid, m) }
    public static func notFound(_ m: String) -> RemitError { .init(.notFound, m) }
    public static func conflict(_ m: String) -> RemitError { .init(.conflict, m) }
}

/// Money is always a whole number of minor units (cents, pence, yen). No floating point touches an amount.
public enum Money {
    /// The largest amount accepted anywhere: ten billion major units of a two-decimal currency.
    public static let limit: Int64 = 1_000_000_000_000

    private static let zeroDecimal: Set<String> = [
        "BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF", "UGX", "VND", "VUV", "XAF", "XOF", "XPF",
    ]
    private static let threeDecimal: Set<String> = ["BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"]
    private static let symbols: [String: String] = [
        "USD": "$", "EUR": "€", "GBP": "£", "JPY": "¥", "NGN": "₦", "INR": "₹", "CAD": "CA$", "AUD": "A$",
        "CHF": "CHF ", "ZAR": "R", "KES": "KSh ", "GHS": "GH₵", "BRL": "R$", "MXN": "MX$", "CNY": "CN¥",
    ]

    public static func isCurrency(_ code: String) -> Bool {
        code.utf8.count == 3 && code.utf8.allSatisfy { $0 >= 65 && $0 <= 90 }
    }

    public static func exponent(_ currency: String) -> Int {
        if zeroDecimal.contains(currency) { return 0 }
        if threeDecimal.contains(currency) { return 3 }
        return 2
    }

    public static func symbol(_ currency: String) -> String { symbols[currency] ?? currency + " " }

    /// Reads "1,234.50", "1234.5", "-12" or "$1,234.50" into minor units, exactly.
    /// More decimal places than the currency has is an error, never a silent rounding.
    public static func parse(_ text: String, currency: String) throws -> Int64 {
        var s = text.trimmingCharacters(in: .whitespaces)
        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") { negative = true; s = String(s.dropFirst().dropLast()) }
        if s.hasPrefix("-") { negative = !negative; s.removeFirst() } else if s.hasPrefix("+") { s.removeFirst() }
        s = s.trimmingCharacters(in: .whitespaces)
        for sym in [symbol(currency).trimmingCharacters(in: .whitespaces), currency] where !sym.isEmpty && s.hasPrefix(sym) {
            s = String(s.dropFirst(sym.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        if s.hasPrefix("-") { negative = !negative; s.removeFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, !s.isEmpty else { throw RemitError.invalid("“\(text)” is not an amount") }
        // A comma only ever separates thousands. "12,50" is somebody's twelve and a half, not 1,250, so it is
        // refused outright: guessing either way would put a wrong amount in the books.
        let groups = parts[0].split(separator: ",", omittingEmptySubsequences: false)
        if groups.count > 1 {
            guard (1...3).contains(groups[0].count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else {
                throw RemitError.invalid("“\(text)” has a comma that does not separate thousands; write decimals with a point, like 12.50")
            }
        }
        let whole = groups.joined()
        let frac = parts.count == 2 ? String(parts[1]) : ""
        guard whole.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), frac.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              !(whole.isEmpty && frac.isEmpty), whole.count <= 13
        else { throw RemitError.invalid("“\(text)” is not an amount") }
        let exp = exponent(currency)
        // Trailing zeros beyond the currency's precision are harmless ("12.500" in USD); other digits are not.
        var digits = frac
        while digits.count > exp, digits.hasSuffix("0") { digits.removeLast() }
        guard digits.count <= exp else {
            throw RemitError.invalid("“\(text)” has more decimal places than \(currency) allows")
        }
        digits += String(repeating: "0", count: exp - digits.count)
        guard let value = Int64((whole.isEmpty ? "0" : whole) + digits), value <= limit else {
            throw RemitError.invalid("“\(text)” is too large")
        }
        return negative ? -value : value
    }

    /// "1234.50": plain digits, the form used in CSV exports and form fields.
    public static func plain(_ minor: Int64, currency: String) -> String {
        let exp = exponent(currency)
        let magnitude = minor.magnitude
        var digits = String(magnitude)
        if exp > 0 {
            if digits.count <= exp { digits = String(repeating: "0", count: exp - digits.count + 1) + digits }
            digits.insert(".", at: digits.index(digits.endIndex, offsetBy: -exp))
        }
        return (minor < 0 ? "-" : "") + digits
    }

    /// "$1,234.50": the form shown to people.
    public static func display(_ minor: Int64, currency: String) -> String {
        let p = plain(minor.magnitude > UInt64(Int64.max) ? Int64.max : Int64(minor.magnitude), currency: currency)
        let pieces = p.split(separator: ".", omittingEmptySubsequences: false)
        var whole = String(pieces[0])
        var i = whole.count - 3
        while i > 0 {
            whole.insert(",", at: whole.index(whole.startIndex, offsetBy: i))
            i -= 3
        }
        let body = pieces.count == 2 ? whole + "." + pieces[1] : whole
        return (minor < 0 ? "-" : "") + symbol(currency) + body
    }

    /// a × b ÷ d, rounded half away from zero, computed in 128 bits so the product cannot overflow.
    public static func mulDiv(_ a: Int64, _ b: Int64, _ d: Int64) throws -> Int64 {
        precondition(d > 0)
        let negative = (a < 0) != (b < 0)
        let (high, low) = a.magnitude.multipliedFullWidth(by: b.magnitude)
        let divisor = UInt64(d)
        guard high < divisor else { throw RemitError.invalid("amount is too large") }
        var (q, r) = divisor.dividingFullWidth((high, low))
        if r >= divisor - r { q += 1 }
        guard q <= UInt64(limit) * 1000 else { throw RemitError.invalid("amount is too large") }
        return negative ? -Int64(q) : Int64(q)
    }

    /// Splits `total` across `weights` so the parts add up to exactly `total`.
    /// Each part is its proportional share rounded down; the leftover units go to the largest remainders.
    public static func allocate(_ total: Int64, weights: [Int64]) -> [Int64] {
        precondition(total >= 0 && weights.allSatisfy { $0 >= 0 })
        let sum = weights.reduce(Int64(0), +)
        guard sum > 0, total > 0 else { return weights.map { _ in 0 } }
        var parts = [Int64](repeating: 0, count: weights.count)
        var remainders: [(index: Int, remainder: UInt64)] = []
        var given: Int64 = 0
        for (i, w) in weights.enumerated() {
            let (high, low) = UInt64(total).multipliedFullWidth(by: UInt64(w))
            let (q, r) = UInt64(sum).dividingFullWidth((high, low))
            parts[i] = Int64(q)
            given += Int64(q)
            remainders.append((i, r))
        }
        remainders.sort { $0.remainder != $1.remainder ? $0.remainder > $1.remainder : $0.index < $1.index }
        var left = total - given
        var k = 0
        while left > 0 {
            parts[remainders[k % remainders.count].index] += 1
            left -= 1
            k += 1
        }
        return parts
    }
}

public enum Discount: Codable, Equatable, Sendable {
    case none
    /// Basis points of the subtotal: 1250 is 12.5%.
    case percent(Int64)
    /// A fixed amount in minor units.
    case fixed(Int64)

    private enum CodingKeys: String, CodingKey { case kind, value }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "none"
        let value = try c.decodeIfPresent(Int64.self, forKey: .value) ?? 0
        switch kind {
        case "percent": self = .percent(value)
        case "fixed": self = .fixed(value)
        case "none": self = .none
        default: throw RemitError.invalid("discount kind must be none, percent or fixed")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none: try c.encode("none", forKey: .kind); try c.encode(Int64(0), forKey: .value)
        case .percent(let v): try c.encode("percent", forKey: .kind); try c.encode(v, forKey: .value)
        case .fixed(let v): try c.encode("fixed", forKey: .kind); try c.encode(v, forKey: .value)
        }
    }
    public var kind: String {
        switch self { case .none: "none"; case .percent: "percent"; case .fixed: "fixed" }
    }
    public var value: Int64 {
        switch self { case .none: 0; case .percent(let v), .fixed(let v): v }
    }
    public static func make(kind: String, value: Int64) -> Discount {
        switch kind { case "percent": .percent(value); case "fixed": .fixed(value); default: .none }
    }
}

public struct LineInput: Codable, Equatable, Sendable {
    public var description: String
    /// Quantity in thousandths, so 1.5 hours is 1500.
    public var qtyMilli: Int64
    public var unitMinor: Int64
    /// Tax rate in basis points: 750 is 7.5%.
    public var taxBp: Int64
    public init(description: String, qtyMilli: Int64, unitMinor: Int64, taxBp: Int64 = 0) {
        self.description = description; self.qtyMilli = qtyMilli; self.unitMinor = unitMinor; self.taxBp = taxBp
    }
}

public struct TaxGroup: Codable, Equatable, Sendable {
    public var taxBp: Int64
    public var base: Int64
    public var tax: Int64
}

public struct Totals: Codable, Equatable, Sendable {
    public var lineAmounts: [Int64]
    public var subtotal: Int64
    public var discount: Int64
    public var taxGroups: [TaxGroup]
    public var tax: Int64
    public var total: Int64

    /// The arithmetic of an invoice.
    ///
    /// Each line is quantity × unit price rounded to the minor unit. The discount comes off the subtotal and is
    /// spread across the lines in proportion, so each tax rate is charged on what was really paid for its lines.
    /// Tax is rounded once per rate, on that rate's total, not once per line.
    public static func compute(lines: [LineInput], discount: Discount) throws -> Totals {
        guard lines.count <= 200 else { throw RemitError.invalid("an invoice can have at most 200 lines") }
        var amounts: [Int64] = []
        var subtotal: Int64 = 0
        for (i, line) in lines.enumerated() {
            let n = i + 1
            guard line.qtyMilli > 0, line.qtyMilli <= 1_000_000_000 else {
                throw RemitError.invalid("line \(n): quantity must be more than 0 and at most 1,000,000")
            }
            guard line.unitMinor >= 0, line.unitMinor <= Money.limit else {
                throw RemitError.invalid("line \(n): unit price must be 0 or more")
            }
            guard line.taxBp >= 0, line.taxBp <= 10_000 else {
                throw RemitError.invalid("line \(n): tax rate must be between 0% and 100%")
            }
            let amount = try Money.mulDiv(line.qtyMilli, line.unitMinor, 1000)
            amounts.append(amount)
            subtotal += amount
            guard subtotal <= Money.limit else { throw RemitError.invalid("the invoice total is too large") }
        }
        var off: Int64 = 0
        switch discount {
        case .none: break
        case .percent(let bp):
            guard bp >= 0, bp <= 10_000 else { throw RemitError.invalid("discount must be between 0% and 100%") }
            off = try Money.mulDiv(subtotal, bp, 10_000)
        case .fixed(let minor):
            guard minor >= 0 else { throw RemitError.invalid("discount cannot be negative") }
            guard minor <= subtotal else { throw RemitError.invalid("discount is larger than the subtotal") }
            off = minor
        }
        let shares = Money.allocate(off, weights: amounts)
        var bases: [Int64: Int64] = [:]
        for (i, line) in lines.enumerated() { bases[line.taxBp, default: 0] += amounts[i] - shares[i] }
        var groups: [TaxGroup] = []
        var tax: Int64 = 0
        for bp in bases.keys.sorted() where bp > 0 {
            let t = try Money.mulDiv(bases[bp]!, bp, 10_000)
            groups.append(TaxGroup(taxBp: bp, base: bases[bp]!, tax: t))
            tax += t
        }
        return Totals(lineAmounts: amounts, subtotal: subtotal, discount: off, taxGroups: groups, tax: tax,
                      total: subtotal - off + tax)
    }
}
