import Foundation

/// One line of the audit log: who changed what, when, and what it was before and after.
public struct AuditEntry: Codable, Equatable, Sendable {
    public var id: Int64
    public var at: Int64
    /// console, automation, customer, command line, demo or system.
    public var actor: String
    /// The area and what happened in it: invoice.sent, payment.removed, settings.changed.
    public var action: String
    /// The area alone: invoice, payment, reminder, customer, settings, schedule, bank, payer or backup.
    public var entity: String
    public var entityId: Int64?
    /// What a person would call the thing changed: an invoice number, a customer's name, a file name.
    public var label: String
    public var summary: String
    public var before: String
    public var after: String
}

/// Which audit entries to list. Every part is optional; together they narrow.
public struct AuditFilter: Equatable, Sendable {
    public var entity: String?
    public var action: String?
    public var actor: String?
    /// Matched anywhere in the label, the summary or the before and after text.
    public var search: String?
    /// Calendar days in the business's time zone, both included.
    public var from: Day?
    public var to: Day?
    public init(entity: String? = nil, action: String? = nil, actor: String? = nil, search: String? = nil, from: Day? = nil, to: Day? = nil) {
        self.entity = entity; self.action = action; self.actor = actor; self.search = search; self.from = from; self.to = to
    }
}

public struct AuditPage: Codable, Equatable, Sendable {
    public var entries: [AuditEntry]
    /// How many entries match the filter in all, not only on this page.
    public var total: Int64
    public var offset: Int
    public var limit: Int
    /// Every area and actor the log has seen, for the filter menus.
    public var entities: [String]
    public var actors: [String]
}

struct Change { var field: String; var before: String; var after: String }

extension Ledger {
    /// Adds a line to the audit log. Always called inside the transaction that makes the change, so a change
    /// that fails leaves no line behind, and a line never describes something that did not happen.
    func audit(_ action: String, id: Int64? = nil, label: String, _ summary: String, before: String = "", after: String = "") throws {
        let entity = String(action.prefix { $0 != "." })
        try db.run("INSERT INTO audit_log(at, actor, action, entity, entity_id, label, summary, before, after) VALUES(?,?,?,?,?,?,?,?,?)",
                   [.int(now), .text(actor), .text(action), .text(entity), .of(id), .text(Ledger.clip(label, 200)),
                    .text(Ledger.clip(summary, 500)), .text(Ledger.clip(before, 2000)), .text(Ledger.clip(after, 2000))])
    }

    static func clip(_ s: String, _ limit: Int) -> String { s.count <= limit ? s : String(s.prefix(limit - 1)) + "…" }

    /// Nil when nothing changed, so an unchanged field never appears in the log.
    static func change(_ field: String, _ before: String, _ after: String) -> Change? {
        before == after ? nil : Change(field: field, before: before.isEmpty ? "(empty)" : clip(before, 160), after: after.isEmpty ? "(empty)" : clip(after, 160))
    }

    /// "name", "name and email", "name, email and address".
    static func list(_ words: [String]) -> String {
        guard words.count > 1 else { return words.first ?? "" }
        return words.dropLast().joined(separator: ", ") + " and " + words[words.count - 1]
    }

    static func changes(from a: Settings, to b: Settings) -> [Change] {
        let percent = { (bp: Int64) in InvoicePage.percent(bp) }
        return [
            change("business name", a.businessName, b.businessName), change("address", a.businessAddress, b.businessAddress),
            change("email", a.businessEmail, b.businessEmail), change("tax number", a.taxNumber, b.taxNumber),
            change("currency", a.currency, b.currency), change("time zone", a.timezone, b.timezone),
            change("number prefix", a.numberPrefix, b.numberPrefix), change("next number", String(a.nextNumber), String(b.nextNumber)),
            change("default terms", "\(a.defaultTermsDays) days", "\(b.defaultTermsDays) days"),
            change("default tax", percent(a.defaultTaxBp), percent(b.defaultTaxBp)), change("public address", a.baseUrl, b.baseUrl),
            change("payment instructions", a.paymentInstructions, b.paymentInstructions),
            change("reminders sent from", "\(a.remindFromHour):00", "\(b.remindFromHour):00"),
            change("daily backups kept", String(a.dailyBackupsKept), String(b.dailyBackupsKept)),
            change("receipts", a.sendReceipts ? "emailed" : "not sent", b.sendReceipts ? "emailed" : "not sent"),
        ].compactMap { $0 }
    }

    /// The first second of a calendar day in the business's time zone.
    func startOfDay(_ day: Day) -> Int64 {
        let zone = TimeZone(identifier: settings.timezone) ?? TimeZone(identifier: "UTC")!
        let midnight = Int64(day.n) * 86_400
        // The offset at UTC midnight is right except within hours of a clock change; asking again at the answer settles it.
        let guess = midnight - Int64(zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(midnight))))
        return midnight - Int64(zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(guess))))
    }

    private func auditClause(_ f: AuditFilter) -> (sql: String, binds: [SQLValue]) {
        var sql = " WHERE 1 = 1"
        var binds: [SQLValue] = []
        if let v = f.entity, !v.isEmpty { sql += " AND entity = ?"; binds.append(.text(v)) }
        if let v = f.action, !v.isEmpty { sql += " AND action = ?"; binds.append(.text(v)) }
        if let v = f.actor, !v.isEmpty { sql += " AND actor = ?"; binds.append(.text(v)) }
        if let from = f.from { sql += " AND at >= ?"; binds.append(.int(startOfDay(from))) }
        if let to = f.to { sql += " AND at < ?"; binds.append(.int(startOfDay(to.adding(days: 1)))) }
        if let q = f.search?.trimmingCharacters(in: .whitespaces), !q.isEmpty {
            // % and _ are what the person typed, not wildcards.
            let escaped = q.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
            let pattern = SQLValue.text("%" + escaped + "%")
            sql += " AND (label LIKE ? ESCAPE '\\' OR summary LIKE ? ESCAPE '\\' OR before LIKE ? ESCAPE '\\' OR after LIKE ? ESCAPE '\\' OR action LIKE ? ESCAPE '\\')"
            binds += [pattern, pattern, pattern, pattern, pattern]
        }
        return (sql, binds)
    }

    private func auditEntry(from r: Row) -> AuditEntry {
        AuditEntry(id: r.int("id"), at: r.int("at"), actor: r.text("actor"), action: r.text("action"), entity: r.text("entity"),
                   entityId: r.optInt("entity_id"), label: r.text("label"), summary: r.text("summary"),
                   before: r.text("before"), after: r.text("after"))
    }

    /// The audit log, newest first, one page at a time.
    public func auditLog(_ filter: AuditFilter = AuditFilter(), offset: Int = 0, limit: Int = 50) throws -> AuditPage {
        if let from = filter.from, let to = filter.to, from > to { throw RemitError.invalid("the first day is after the last") }
        guard offset >= 0 else { throw RemitError.invalid("offset cannot be negative") }
        let size = min(max(limit, 1), 200)
        return try locked {
            let clause = auditClause(filter)
            let rows = try db.query("SELECT * FROM audit_log" + clause.sql + " ORDER BY id DESC LIMIT ? OFFSET ?", clause.binds + [.of(size), .of(offset)])
            return AuditPage(entries: rows.map(auditEntry), total: try db.scalar("SELECT COUNT(*) FROM audit_log" + clause.sql, clause.binds),
                             offset: offset, limit: size,
                             entities: try db.query("SELECT DISTINCT entity FROM audit_log ORDER BY entity").map { $0.text("entity") },
                             actors: try db.query("SELECT DISTINCT actor FROM audit_log ORDER BY actor").map { $0.text("actor") })
        }
    }

    /// "2026-03-14T09:30:00Z".
    static func timestamp(_ epoch: Int64) -> String {
        let day = Day(Int(epoch >= 0 ? epoch / 86_400 : (epoch - 86_399) / 86_400))
        let seconds = Int(epoch - Int64(day.n) * 86_400)
        return day.description + String(format: "T%02d:%02d:%02dZ", seconds / 3600, seconds % 3600 / 60, seconds % 60)
    }

    /// Every entry that matches, oldest first, for a spreadsheet or an auditor. Times are UTC.
    public func exportAuditCSV(_ filter: AuditFilter = AuditFilter()) throws -> String {
        if let from = filter.from, let to = filter.to, from > to { throw RemitError.invalid("the first day is after the last") }
        let rows = try locked {
            let clause = auditClause(filter)
            return try db.query("SELECT * FROM audit_log" + clause.sql + " ORDER BY id LIMIT 1000000", clause.binds).map(auditEntry)
        }
        var out = "time,who,action,reference,summary,before,after\n"
        for e in rows {
            out += [Ledger.timestamp(e.at), e.actor, e.action, e.label, e.summary, e.before, e.after].map(CSV.field).joined(separator: ",") + "\n"
        }
        return out
    }
}
