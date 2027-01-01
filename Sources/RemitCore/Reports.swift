import Foundation

public struct Summary: Codable, Sendable {
    public var currency: String
    public var currencies: [String]
    public var outstanding: Int64 = 0
    public var overdue: Int64 = 0
    public var openCount: Int64 = 0
    public var overdueCount: Int64 = 0
    public var draftCount: Int64 = 0
    public var collected30: Int64 = 0
    public var collectedPrev30: Int64 = 0
    public var invoiced30: Int64 = 0
    /// Days sales outstanding: what is owed, expressed as days of recent billing. Nil with no billing in 90 days.
    public var dso: Int64?
    public var averageDaysToPay: Int64?
    public var bankToReview: Int64 = 0
    public var activeSchedules: Int64 = 0
    public var today: Day
}

public struct AgingRow: Codable, Equatable, Sendable {
    public var customerId: Int64
    public var customerName: String
    public var current: Int64 = 0
    public var d30: Int64 = 0
    public var d60: Int64 = 0
    public var d90: Int64 = 0
    public var older: Int64 = 0
    public var total: Int64 = 0
}

public struct Aging: Codable, Sendable {
    public var currency: String
    public var rows: [AgingRow]
    public var totals: AgingRow
}

public struct CashMonth: Codable, Equatable, Sendable {
    public var month: String
    public var invoiced: Int64
    public var collected: Int64
}

public struct ForecastWeek: Codable, Equatable, Sendable {
    public var start: Day
    public var expected: Int64
    public var count: Int64
    /// The part of `expected` that is already past the day it was expected.
    public var late: Int64
}

public struct Forecast: Codable, Sendable {
    public var currency: String
    public var weeks: [ForecastWeek]
    public var later: Int64
    public var total: Int64
}

public struct TaxRow: Codable, Equatable, Sendable {
    public var taxBp: Int64
    /// What was billed at this rate, after discounts and before tax.
    public var base: Int64
    public var tax: Int64
    public var invoices: Int64
}

/// Tax charged on the invoices dated in a period, by rate. Void invoices and drafts are not in it.
public struct TaxReport: Codable, Equatable, Sendable {
    public var currency: String
    public var from: Day?
    public var to: Day?
    public var rows: [TaxRow]
    public var base: Int64
    public var tax: Int64
}

public struct AccountEntry: Codable, Equatable, Sendable {
    public var day: Day
    public var kind: String
    public var invoiceId: Int64
    public var number: String
    /// How a payment was made, or when an invoice falls due.
    public var detail: String
    public var charge: Int64
    public var payment: Int64
    /// What the customer owes once this entry is counted.
    public var balance: Int64
}

public struct AccountStatement: Codable, Equatable, Sendable {
    public var customer: Customer
    public var business: String
    public var businessAddress: String
    public var businessEmail: String
    public var from: Day?
    public var to: Day
    public var opening: Int64
    public var entries: [AccountEntry]
    public var billed: Int64
    public var received: Int64
    public var closing: Int64
}

extension Ledger {
    public func currencies() throws -> [String] {
        try locked {
            var all = try db.query("SELECT DISTINCT currency FROM invoices ORDER BY currency").map { $0.text("currency") }
            let base = settings.currency
            if !all.contains(base) { all.insert(base, at: 0) }
            return all
        }
    }

    public func summary(currency: String? = nil) throws -> Summary {
        try locked {
            let cur = currency ?? settings.currency
            let today = self.today
            var s = Summary(currency: cur, currencies: try currencies(), today: today)
            var billed90: Int64 = 0
            for r in try db.query("SELECT status, total, paid, due_day, issue_day FROM invoices WHERE currency = ?", [.text(cur)]) {
                let status = r.text("status")
                if status == "draft" { s.draftCount += 1; continue }
                if status == "void" { continue }
                let issued = r.day("issue_day")
                if issued.n > today.n - 30 { s.invoiced30 += r.int("total") }
                if issued.n > today.n - 90 { billed90 += r.int("total") }
                guard status == "open" else { continue }
                let balance = r.int("total") - r.int("paid")
                s.outstanding += balance
                s.openCount += 1
                if r.day("due_day") < today { s.overdue += balance; s.overdueCount += 1 }
            }
            for r in try db.query("SELECT p.amount, p.day FROM payments p JOIN invoices i ON i.id = p.invoice_id WHERE i.currency = ? AND p.day > ?", [.text(cur), .of(today.n - 60)]) {
                if r.day("day").n > today.n - 30 { s.collected30 += r.int("amount") } else { s.collectedPrev30 += r.int("amount") }
            }
            if billed90 > 0 { s.dso = try? Money.mulDiv(s.outstanding, 90, billed90) }
            let paid = try db.one("SELECT COUNT(*) AS n, COALESCE(SUM(paid_day - issue_day), 0) AS days FROM invoices WHERE currency = ? AND status = 'paid' AND paid_day > ?", [.text(cur), .of(today.n - 180)])!
            if paid.int("n") > 0 { s.averageDaysToPay = Ledger.roundedMean(paid.int("days"), paid.int("n")) }
            s.activeSchedules = try db.scalar("SELECT COUNT(*) FROM schedules WHERE active = 1")
            s.bankToReview = try bankLinesToReview()
            return s
        }
    }

    /// What is owed, by customer, split by how late it is. An invoice sits in one column: the one for its due date.
    public func aging(currency: String? = nil) throws -> Aging {
        try locked {
            let cur = currency ?? settings.currency
            let today = self.today
            var rows: [Int64: AgingRow] = [:]
            var totals = AgingRow(customerId: 0, customerName: "Total")
            for r in try db.query(Ledger.invoiceSelect + " WHERE i.status = 'open' AND i.currency = ?", [.text(cur)]) {
                let balance = r.int("total") - r.int("paid")
                let late = today.n - r.day("due_day").n
                var row = rows[r.int("customer_id")] ?? AgingRow(customerId: r.int("customer_id"), customerName: r.text("customer_name"))
                func put(_ path: WritableKeyPath<AgingRow, Int64>) { row[keyPath: path] += balance; totals[keyPath: path] += balance }
                switch late {
                case ...0: put(\.current)
                case 1...30: put(\.d30)
                case 31...60: put(\.d60)
                case 61...90: put(\.d90)
                default: put(\.older)
                }
                put(\.total)
                rows[row.customerId] = row
            }
            return Aging(currency: cur, rows: rows.values.sorted { $0.total != $1.total ? $0.total > $1.total : $0.customerName < $1.customerName }, totals: totals)
        }
    }

    /// Billed and collected for each of the last `months` calendar months, oldest first.
    public func cash(currency: String? = nil, months: Int = 12) throws -> [CashMonth] {
        try locked {
            let cur = currency ?? settings.currency
            let count = min(max(months, 1), 36)
            let first = today.firstOfMonth.adding(months: -(count - 1), anchor: 1)
            var out: [String: CashMonth] = [:]
            var keys: [String] = []
            for i in 0..<count {
                let key = first.adding(months: i, anchor: 1).monthKey
                keys.append(key)
                out[key] = CashMonth(month: key, invoiced: 0, collected: 0)
            }
            for r in try db.query("SELECT issue_day, total FROM invoices WHERE currency = ? AND status IN ('open','paid') AND issue_day >= ?", [.text(cur), .of(first)]) {
                out[r.day("issue_day").monthKey]?.invoiced += r.int("total")
            }
            for r in try db.query("SELECT p.day, p.amount FROM payments p JOIN invoices i ON i.id = p.invoice_id WHERE i.currency = ? AND p.day >= ?", [.text(cur), .of(first)]) {
                out[r.day("day").monthKey]?.collected += r.int("amount")
            }
            return keys.map { out[$0]! }
        }
    }

    /// When the money owed is likely to arrive.
    ///
    /// Each unpaid invoice is expected on its due date plus however late that customer usually pays. A customer
    /// with no history gets the average across everyone. An invoice already past its expected date counts in
    /// the first week and is flagged late, because a forecast that silently drops overdue money is wrong.
    public func forecast(currency: String? = nil, weeks: Int = 8) throws -> Forecast {
        try locked {
            let cur = currency ?? settings.currency
            let today = self.today
            let count = min(max(weeks, 1), 26)
            let summaries = try customers(includeArchived: true)
            var lateness: [Int64: Int64] = [:]
            var sum: Int64 = 0, n: Int64 = 0
            for s in summaries { if let d = s.averageDaysLate { lateness[s.customer.id] = max(d, 0); sum += max(d, 0); n += 1 } }
            let typical = n > 0 ? Ledger.roundedMean(sum, n) : 0
            var out = (0..<count).map { ForecastWeek(start: today.adding(days: 7 * $0), expected: 0, count: 0, late: 0) }
            var later: Int64 = 0, total: Int64 = 0
            for r in try db.query("SELECT customer_id, total, paid, due_day FROM invoices WHERE status = 'open' AND currency = ?", [.text(cur)]) {
                let balance = r.int("total") - r.int("paid")
                let expected = r.day("due_day").adding(days: Int(lateness[r.int("customer_id")] ?? typical))
                total += balance
                let week = max(expected.n - today.n, 0) / 7
                guard week < count else { later += balance; continue }
                out[week].expected += balance
                out[week].count += 1
                if expected < today { out[week].late += balance }
            }
            return Forecast(currency: cur, weeks: out, later: later, total: total)
        }
    }

    /// The tax charged between two invoice dates, both included, whether or not it has been paid.
    ///
    /// Worked out again from each invoice's own lines and discount, by the same arithmetic that made its total, so the
    /// report adds up to the invoices to the last penny. What was billed without tax has a row of its own.
    public func taxReport(from: Day? = nil, to: Day? = nil, currency: String? = nil) throws -> TaxReport {
        if let from, let to, from > to { throw RemitError.invalid("the first day is after the last") }
        return try locked {
            let cur = currency ?? settings.currency
            var lines: [Int64: [LineInput]] = [:], discounts: [Int64: Discount] = [:], order: [Int64] = []
            for r in try db.query("""
                SELECT i.id, i.discount_kind, i.discount_value, l.qty_milli, l.unit_minor, l.tax_bp FROM invoices i
                JOIN invoice_lines l ON l.invoice_id = i.id
                WHERE i.status IN ('open','paid') AND i.currency = ? AND i.issue_day BETWEEN ? AND ? ORDER BY i.id, l.position
                """, [.text(cur), .of(from?.n ?? Int(Int32.min)), .of(to?.n ?? Int(Int32.max))]) {
                let id = r.int("id")
                if discounts[id] == nil {
                    discounts[id] = Discount.make(kind: r.text("discount_kind"), value: r.int("discount_value"))
                    order.append(id)
                }
                lines[id, default: []].append(LineInput(description: "", qtyMilli: r.int("qty_milli"), unitMinor: r.int("unit_minor"), taxBp: r.int("tax_bp")))
            }
            var rows: [Int64: TaxRow] = [:]
            func add(_ bp: Int64, _ base: Int64, _ tax: Int64) {
                var row = rows[bp] ?? TaxRow(taxBp: bp, base: 0, tax: 0, invoices: 0)
                row.base += base; row.tax += tax; row.invoices += 1
                rows[bp] = row
            }
            for id in order {
                let t = try Totals.compute(lines: lines[id]!, discount: discounts[id]!)
                for g in t.taxGroups { add(g.taxBp, g.base, g.tax) }
                let untaxed = t.subtotal - t.discount - t.taxGroups.reduce(Int64(0)) { $0 + $1.base }
                if untaxed > 0 { add(0, untaxed, 0) }
            }
            let sorted = rows.values.sorted { $0.taxBp > $1.taxBp }
            return TaxReport(currency: cur, from: from, to: to, rows: sorted, base: sorted.reduce(0) { $0 + $1.base }, tax: sorted.reduce(0) { $0 + $1.tax })
        }
    }

    public func exportTaxCSV(from: Day? = nil, to: Day? = nil, currency: String? = nil) throws -> String {
        let report = try taxReport(from: from, to: to, currency: currency)
        let m = { (v: Int64) in Money.plain(v, currency: report.currency) }
        var out = "rate,currency,billed before tax,tax,invoices\n"
        for r in report.rows { out += [InvoicePage.percent(r.taxBp), report.currency, m(r.base), m(r.tax), String(r.invoices)].map(CSV.field).joined(separator: ",") + "\n" }
        return out + ["Total", report.currency, m(report.base), m(report.tax), ""].map(CSV.field).joined(separator: ",") + "\n"
    }

    /// A customer's account between two days, both included: what they were billed and what they paid, in order. What came
    /// before `from` is the opening balance. Drafts and void invoices were never owed, so they are not in it.
    public func accountStatement(customerId: Int64, from: Day? = nil, to: Day? = nil) throws -> AccountStatement {
        try locked {
            let customer = try customer(customerId)
            let last = to ?? today
            if let from, from > last { throw RemitError.invalid("the first day is after the last") }
            var entries: [AccountEntry] = []
            for r in try db.query("SELECT id, number, issue_day, due_day, total FROM invoices WHERE customer_id = ? AND status IN ('open','paid') AND issue_day <= ? ORDER BY issue_day, id", [.int(customerId), .of(last)]) {
                entries.append(AccountEntry(day: r.day("issue_day"), kind: "invoice", invoiceId: r.int("id"), number: r.text("number"),
                                            detail: "Due \(r.day("due_day").long)", charge: r.int("total"), payment: 0, balance: 0))
            }
            for r in try db.query("SELECT p.day, p.amount, p.method, i.id, i.number FROM payments p JOIN invoices i ON i.id = p.invoice_id WHERE i.customer_id = ? AND p.day <= ? ORDER BY p.day, p.id", [.int(customerId), .of(last)]) {
                entries.append(AccountEntry(day: r.day("day"), kind: "payment", invoiceId: r.int("id"), number: r.text("number"),
                                            detail: r.text("method"), charge: 0, payment: r.int("amount"), balance: 0))
            }
            // On one day an invoice comes before the money that paid it. Each list is already in order, and that order is kept.
            let ordered = entries.enumerated().sorted { a, b in a.element.day != b.element.day ? a.element.day < b.element.day : a.offset < b.offset }.map(\.element)
            var out = AccountStatement(customer: customer, business: settings.businessName, businessAddress: settings.businessAddress, businessEmail: settings.businessEmail,
                                       from: from, to: last, opening: 0, entries: [], billed: 0, received: 0, closing: 0)
            for var entry in ordered {
                out.closing += entry.charge - entry.payment
                if let from, entry.day < from { out.opening = out.closing; continue }
                entry.balance = out.closing
                out.billed += entry.charge
                out.received += entry.payment
                out.entries.append(entry)
            }
            return out
        }
    }

    public func exportCustomersCSV() throws -> String {
        var out = "name,email,address,currency,terms (days),outstanding,overdue,paid to date,invoices,usually pays (days late),archived,notes\n"
        for s in try customers(includeArchived: true) {
            let c = s.customer, m = { (v: Int64) in Money.plain(v, currency: c.currency) }
            out += [c.name, c.email, c.address, c.currency, String(c.termsDays), m(s.outstanding), m(s.overdue), m(s.paid), String(s.invoiceCount),
                    s.averageDaysLate.map(String.init) ?? "", c.archived ? "yes" : "no", c.notes].map(CSV.field).joined(separator: ",") + "\n"
        }
        return out
    }

    public func exportStatementCSV(customerId: Int64, from: Day? = nil, to: Day? = nil) throws -> String {
        let s = try accountStatement(customerId: customerId, from: from, to: to)
        let m = { (v: Int64) in Money.plain(v, currency: s.customer.currency) }
        var out = "date,entry,invoice,detail,currency,billed,paid,balance\n"
        let line = { (cells: [String]) in cells.map(CSV.field).joined(separator: ",") + "\n" }
        if let from = s.from { out += line([from.description, "opening balance", "", "", s.customer.currency, "", "", m(s.opening)]) }
        for e in s.entries {
            out += line([e.day.description, e.kind, e.number, e.detail, s.customer.currency, e.charge > 0 ? m(e.charge) : "", e.payment > 0 ? m(e.payment) : "", m(e.balance)])
        }
        return out + line([s.to.description, "closing balance", "", "", s.customer.currency, m(s.billed), m(s.received), m(s.closing)])
    }

    /// Every payment received between two days (both included), oldest first: what a bookkeeper reconciles against the bank.
    public func exportPaymentsCSV(from: Day? = nil, to: Day? = nil) throws -> String {
        if let from, let to, from > to { throw RemitError.invalid("the first day is after the last") }
        let rows = try locked {
            try payments(where: "p.day >= ? AND p.day <= ?", [.int(Int64(from?.n ?? Int(Int32.min))), .int(Int64(to?.n ?? Int(Int32.max)))], limit: 1_000_000)
        }
        var out = "date,invoice,customer,currency,amount,method,reference,source\n"
        for p in rows.reversed() {
            out += [p.day.description, p.invoiceNumber, p.customerName, p.currency, Money.plain(p.amount, currency: p.currency),
                    p.method, p.reference, p.bankLineId == nil ? "entered" : "bank statement"]
                .map(CSV.field).joined(separator: ",") + "\n"
        }
        return out
    }

    /// The aged receivables table, one row per customer and a total, for the accountant's spreadsheet.
    public func exportAgingCSV(currency: String? = nil) throws -> String {
        let report = try aging(currency: currency)
        let m = { (v: Int64) in Money.plain(v, currency: report.currency) }
        var out = "customer,currency,not due,1-30 days,31-60 days,61-90 days,over 90 days,total\n"
        for r in report.rows + [report.totals] {
            out += ([r.customerName, report.currency]
                    + [r.current, r.d30, r.d60, r.d90, r.older, r.total].map(m)).map(CSV.field).joined(separator: ",") + "\n"
        }
        return out
    }

    /// Every issued invoice dated between two days, both included, newest first.
    public func exportInvoicesCSV(from: Day? = nil, to: Day? = nil) throws -> String {
        if let from, let to, from > to { throw RemitError.invalid("the first day is after the last") }
        let all = try invoices().filter { (from ?? $0.issueDay) <= $0.issueDay && $0.issueDay <= (to ?? $0.issueDay) }
        var out = "number,customer,status,currency,issued,due,subtotal,discount,tax,total,paid,balance,po number\n"
        for i in all where i.status != "draft" {
            let m = { (v: Int64) in Money.plain(v, currency: i.currency) }
            out += [i.number ?? "", i.customerName, i.state, i.currency, i.issueDay.description, i.dueDay.description,
                    m(i.subtotal), m(i.discountAmount), m(i.tax), m(i.total), m(i.paid), m(i.balance), i.poNumber]
                .map(CSV.field).joined(separator: ",") + "\n"
        }
        return out
    }
}
