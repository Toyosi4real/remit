import Testing
@testable import RemitCore

@Suite struct MoneyTests {
    @Test func parsesTheFormsPeopleType() throws {
        #expect(try Money.parse("1,234.50", currency: "USD") == 123_450)
        #expect(try Money.parse("1234.5", currency: "USD") == 123_450)
        #expect(try Money.parse("$12", currency: "USD") == 1200)
        #expect(try Money.parse(".5", currency: "USD") == 50)
        #expect(try Money.parse("-3.07", currency: "USD") == -307)
        #expect(try Money.parse("(3.07)", currency: "USD") == -307)
        #expect(try Money.parse("12.500", currency: "USD") == 1250)
    }

    @Test func neverRoundsAnAmountSilently() {
        #expect(failure { _ = try Money.parse("12.345", currency: "USD") }?.message.contains("more decimal places") == true)
        #expect(failure { _ = try Money.parse("12.5", currency: "JPY") } != nil)
        #expect(failure { _ = try Money.parse("twelve", currency: "USD") } != nil)
        #expect(failure { _ = try Money.parse("1.2.3", currency: "USD") } != nil)
        #expect(failure { _ = try Money.parse("", currency: "USD") } != nil)
        #expect(failure { _ = try Money.parse("99999999999999", currency: "USD") } != nil)
    }

    @Test func aCommaIsNeverReadAsADecimalPoint() throws {
        // "12,50" is how half of Europe writes twelve and a half. Reading it as 1,250 would be a hundred times wrong.
        for text in ["12,50", "1250,00", "1,2345", "1,23", ",500", "1,,000", "1234,567", "0,5"] {
            #expect(failure { _ = try Money.parse(text, currency: "USD") }?.message.contains("comma") == true, "\(text)")
        }
        #expect(try Money.parse("1,250", currency: "USD") == 125_000)
        #expect(try Money.parse("12,345,678.90", currency: "USD") == 1_234_567_890)
        #expect(try Money.parse("€1,000", currency: "EUR") == 100_000)
        #expect(try Money.parse("100,000", currency: "JPY") == 100_000)
    }

    @Test func respectsEachCurrencysPrecision() throws {
        #expect(try Money.parse("1500", currency: "JPY") == 1500)
        #expect(try Money.parse("1.234", currency: "KWD") == 1234)
        #expect(Money.plain(1500, currency: "JPY") == "1500")
        #expect(Money.plain(1234, currency: "KWD") == "1.234")
        #expect(Money.plain(5, currency: "USD") == "0.05")
        #expect(Money.plain(-5, currency: "USD") == "-0.05")
        #expect(Money.display(123_456_789, currency: "USD") == "$1,234,567.89")
        #expect(Money.display(-99, currency: "GBP") == "-£0.99")
        #expect(Money.display(100_000, currency: "JPY") == "¥100,000")
    }

    @Test func roundsHalvesAwayFromZero() throws {
        #expect(try Money.mulDiv(1, 5, 10) == 1)       // 0.5 -> 1
        #expect(try Money.mulDiv(1, 4, 10) == 0)       // 0.4 -> 0
        #expect(try Money.mulDiv(-1, 5, 10) == -1)
        #expect(try Money.mulDiv(333, 1000, 3000) == 111)
        #expect(try Money.mulDiv(1500, 1995, 1000) == 2993)  // 1.5 x 19.95 = 29.925
    }

    @Test func multipliesLargeAmountsWithoutOverflow() throws {
        // 900,000 units at 9,999,999.99 each overflows 64 bits before the division; the result does not.
        #expect(try Money.mulDiv(900_000_000, 999_999_999, 1000) == 899_999_999_100_000)
        #expect(failure { _ = try Money.mulDiv(Int64.max, Int64.max, 1) } != nil)
    }

    @Test func allocationAlwaysAddsUp() {
        #expect(Money.allocate(100, weights: [1, 1, 1]) == [34, 33, 33])
        #expect(Money.allocate(5, weights: [3, 7]) == [2, 3])           // 1.5 and 3.5: tie goes to the first
        #expect(Money.allocate(0, weights: [3, 7]) == [0, 0])
        #expect(Money.allocate(10, weights: [0, 0]) == [0, 0])
        #expect(Money.allocate(1, weights: [1, 1000]) == [0, 1])
        for total in [Int64(1), 7, 99, 1001, 123_457] {
            let parts = Money.allocate(total, weights: [13, 0, 29, 7, 101, 3])
            #expect(parts.reduce(0, +) == total)
            #expect(parts[1] == 0)
        }
    }

    @Test func computesAnInvoice() throws {
        let t = try Totals.compute(lines: [
            LineInput(description: "Design", qtyMilli: 1500, unitMinor: 9_995, taxBp: 2000),   // 149.925 -> 149.93
            LineInput(description: "Hosting", qtyMilli: 3000, unitMinor: 1_000, taxBp: 0),
        ], discount: .none)
        #expect(t.lineAmounts == [14_993, 3_000])
        #expect(t.subtotal == 17_993)
        #expect(t.tax == 2_999)        // 20% of 149.93 = 29.986
        #expect(t.total == 20_992)
    }

    @Test func spreadsADiscountBeforeTax() throws {
        // 10% off 300.00 is 30.00, shared 20.00 / 10.00, so tax falls on 180.00 and 90.00.
        let t = try Totals.compute(lines: [
            LineInput(description: "A", qtyMilli: 1000, unitMinor: 20_000, taxBp: 2000),
            LineInput(description: "B", qtyMilli: 1000, unitMinor: 10_000, taxBp: 500),
        ], discount: .percent(1000))
        #expect(t.discount == 3_000)
        #expect(t.taxGroups == [TaxGroup(taxBp: 500, base: 9_000, tax: 450), TaxGroup(taxBp: 2000, base: 18_000, tax: 3_600)])
        #expect(t.total == 30_000 - 3_000 + 4_050)
    }

    @Test func roundsTaxOncePerRateNotOncePerLine() throws {
        // Three lines of 0.33 at 20%: per line that is 0.07 x 3 = 0.21; on the group it is 20% of 0.99 = 0.20.
        let lines = (0..<3).map { _ in LineInput(description: "x", qtyMilli: 1000, unitMinor: 33, taxBp: 2000) }
        #expect(try Totals.compute(lines: lines, discount: .none).tax == 20)
    }

    @Test func aDiscountThatDoesNotDivideEvenlyStillAddsUp() throws {
        let lines = (0..<3).map { _ in LineInput(description: "x", qtyMilli: 1000, unitMinor: 1_000, taxBp: 1000) }
        let t = try Totals.compute(lines: lines, discount: .fixed(100))
        #expect(t.taxGroups == [TaxGroup(taxBp: 1000, base: 2_900, tax: 290)])
        #expect(t.total == 3_000 - 100 + 290)
    }

    @Test func refusesNonsenseLines() {
        let ok = LineInput(description: "x", qtyMilli: 1000, unitMinor: 100)
        #expect(failure { _ = try Totals.compute(lines: [LineInput(description: "x", qtyMilli: 0, unitMinor: 100)], discount: .none) } != nil)
        #expect(failure { _ = try Totals.compute(lines: [LineInput(description: "x", qtyMilli: 1000, unitMinor: -1)], discount: .none) } != nil)
        #expect(failure { _ = try Totals.compute(lines: [LineInput(description: "x", qtyMilli: 1000, unitMinor: 1, taxBp: 10_001)], discount: .none) } != nil)
        #expect(failure { _ = try Totals.compute(lines: [ok], discount: .fixed(101)) }?.message == "discount is larger than the subtotal")
        #expect(failure { _ = try Totals.compute(lines: [ok], discount: .percent(10_001)) } != nil)
        #expect(failure { _ = try Totals.compute(lines: Array(repeating: ok, count: 201), discount: .none) } != nil)
    }
}

@Suite struct DayTests {
    @Test func roundTripsEveryDayForACentury() {
        var previous = Day(year: 1999, month: 12, day: 31)
        for n in Day(year: 2000, month: 1, day: 1).n...Day(year: 2100, month: 12, day: 31).n {
            let d = Day(n), c = d.civil
            #expect(Day(year: c.year, month: c.month, day: c.day) == d)
            #expect(d.n == previous.n + 1)
            #expect(Day(d.description) == d)
            previous = d
        }
    }

    @Test func knowsTheCalendar() {
        #expect(Day(0).description == "1970-01-01")
        #expect(day("2026-03-10").n - day("2026-02-10").n == 28)
        #expect(day("2024-03-01").n - day("2024-02-01").n == 29)
        #expect(day("2026-12-27").weekday == 7)   // a Sunday
        #expect(day("2026-12-28").weekday == 1)
        #expect(day("2026-03-14").long == "14 March 2026")
    }

    @Test func refusesDatesThatDoNotExist() {
        for bad in ["2026-02-30", "2025-02-29", "2026-13-01", "2026-00-10", "2026-3-1", "26-03-01", "2026/03/01", "", "2026-03-01T00:00"] {
            #expect(Day(bad) == nil, "\(bad)")
        }
        #expect(Day("2024-02-29") != nil)
    }

    @Test func monthlyStepsKeepTheirAnchor() {
        let jan = day("2026-01-31")
        #expect(jan.adding(months: 1, anchor: 31) == day("2026-02-28"))
        #expect(day("2026-02-28").adding(months: 1, anchor: 31) == day("2026-03-31"))
        #expect(day("2024-01-31").adding(months: 1, anchor: 31) == day("2024-02-29"))
        #expect(day("2026-11-15").adding(months: 3, anchor: 15) == day("2027-02-15"))
        #expect(day("2026-01-15").adding(months: -2, anchor: 15) == day("2025-11-15"))
        #expect(day("2024-02-29").adding(months: 12, anchor: 29) == day("2025-02-28"))
    }

    @Test func todayDependsOnTheTimeZone() {
        let lateEveningUTC = Int64(day("2026-03-10").n) * 86_400 + 23 * 3600 + 30 * 60
        #expect(Day.at(lateEveningUTC, zone: "UTC") == day("2026-03-10"))
        #expect(Day.at(lateEveningUTC, zone: "Asia/Tokyo") == day("2026-03-11"))
        #expect(Day.at(lateEveningUTC, zone: "America/Los_Angeles") == day("2026-03-10"))
        #expect(Day.at(Int64(day("2026-03-10").n) * 86_400 + 3600, zone: "America/New_York") == day("2026-03-09"))
        #expect(Day.at(lateEveningUTC, zone: "Not/AZone") == day("2026-03-10"))
    }
}
