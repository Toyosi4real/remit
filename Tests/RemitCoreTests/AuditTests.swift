import Foundation
import Testing
@testable import RemitCore

/// A folder that is removed when the test ends.
func scratchFolder() throws -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remit-test-" + UUID().uuidString).path
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

@Suite struct AuditTests {
    private func actions(_ w: World) throws -> [String] {
        try w.ledger.auditLog(limit: 200).entries.reversed().map(\.action)
    }

    @Test func anOlderDatabaseGainsTheAuditLogInPlace() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/remit.sqlite"
        var invoiceId: Int64 = 0
        do {
            let w = try World(path: path)
            var s = w.ledger.settings
            s.businessName = "Older Books Ltd"
            try w.ledger.updateSettings(s)
            invoiceId = try w.issued(try w.customer(), 12_000).id
            try w.ledger.recordPayment(invoiceId, .init(amount: 2_000))
        }
        // Take the file back to how version 4 left it: no audit table.
        do {
            let raw = try Database(path: path)
            try raw.exec("DROP TABLE audit_log; PRAGMA user_version = 4")
            #expect(try raw.scalar("PRAGMA user_version") == 4)
        }
        let w = try World(path: path)
        #expect(try w.ledger.db.scalar("PRAGMA user_version") == Ledger.schemaVersion)
        #expect(w.ledger.settings.businessName == "Older Books Ltd")
        let inv = try w.ledger.invoice(invoiceId)
        #expect(inv.invoice.number == "INV-0001" && inv.invoice.balance == 10_000 && inv.payments.count == 1)
        #expect(try w.ledger.auditLog().total == 0)                 // history from before the log existed is not invented
        try w.ledger.recordPayment(invoiceId, .init(amount: 10_000))
        #expect(try actions(w) == ["payment.recorded", "invoice.paid"])
        // Opening it again changes nothing: a migration runs once.
        let again = try World(path: path)
        #expect(try again.ledger.auditLog().total == 2 && again.ledger.db.scalar("PRAGMA user_version") == Ledger.schemaVersion)
    }

    @Test func booksFromANewerBuildAreRefusedAndLeftAlone() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remit-test-" + UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/remit.sqlite"
        do {
            let newer = try Ledger(path: path)
            try newer.createCustomer(.init(name: "Acme Ltd"))
            try newer.db.exec("PRAGMA user_version = \(Ledger.schemaVersion + 1)")
        }
        let refusal = failure { _ = try Ledger(path: path) }
        #expect(refusal?.kind == .conflict && refusal?.message.contains("newer remit") == true)
        // Nothing was changed on the way to refusing.
        let raw = try Database(path: path)
        #expect(try raw.scalar("PRAGMA user_version") == Ledger.schemaVersion + 1 && (try raw.scalar("SELECT COUNT(*) FROM customers")) == 1)
    }

    @Test func aNewDatabaseStartsAtTheNewestVersion() throws {
        let w = try World()
        #expect(try w.ledger.db.scalar("PRAGMA user_version") == Ledger.schemaVersion)
        #expect(try w.ledger.db.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'audit_log'") == 1)
        #expect(try w.ledger.auditLog().entries.isEmpty)
    }

    @Test func theLifeOfAnInvoiceIsRecordedStepByStep() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        let draft = try w.draft(c, 10_000, due: "2026-03-24")
        try w.ledger.updateInvoice(draft.id, .init(customerId: c.id, dueDay: day("2026-03-31"), lines: [w.line(12_000)]))
        let inv = try w.ledger.sendInvoice(draft.id).invoice
        try w.ledger.pauseReminders(inv.id, until: day("2026-03-20"))
        try w.ledger.pauseReminders(inv.id, until: nil)
        try w.ledger.recordPayment(inv.id, .init(amount: 5_000, method: "card"))
        let paid = try w.ledger.recordPayment(inv.id, .init(amount: 7_000))
        try w.ledger.deletePayment(paid.payments.first { $0.amount == 7_000 }!.id)
        #expect(try actions(w) == ["customer.created", "invoice.created", "invoice.edited", "invoice.sent", "reminder.paused", "reminder.resumed",
                                   "payment.recorded", "payment.recorded", "invoice.paid", "payment.removed", "invoice.reopened"])
        let log = try w.ledger.auditLog(limit: 200).entries
        let sent = log.first { $0.action == "invoice.sent" }!
        #expect(sent.label == "INV-0001" && sent.entity == "invoice" && sent.entityId == inv.id && sent.before == "draft" && sent.after == "sent")
        #expect(sent.summary == "Issued to Acme Ltd for $120.00, due 31 March 2026, emailed to ap@acme.example")
        #expect(sent.at == w.box.now && sent.actor == "system")
        let edited = log.first { $0.action == "invoice.edited" }!
        #expect(edited.before == "Acme Ltd, $100.00, due 2026-03-24" && edited.after == "Acme Ltd, $120.00, due 2026-03-31")
        let first = log.last { $0.action == "payment.recorded" }!
        #expect(first.summary == "$50.00 from Acme Ltd by card" && first.before == "$120.00 owed" && first.after == "$70.00 owed")
        let removed = log.first { $0.action == "payment.removed" }!
        #expect(removed.before == "$0.00 owed" && removed.after == "$70.00 owed")
        #expect(log.first { $0.action == "reminder.paused" }?.summary == "Reminders for Acme Ltd paused until 20 March 2026")

        let other = try w.issued(c, 3_000)
        _ = try w.ledger.voidInvoice(other.id)
        let voided = try w.ledger.auditLog().entries[0]
        #expect(voided.action == "invoice.voided" && voided.label == "INV-0002" && voided.before == "sent" && voided.after == "void")
        try w.ledger.deleteInvoice(try w.draft(c).id)
        #expect(try w.ledger.auditLog().entries[0].action == "invoice.deleted")
    }

    @Test func customersSettingsSchedulesAndRulesAreRecordedWithWhatChanged() throws {
        let w = try World()
        let c = try w.customer()
        try w.ledger.updateCustomer(c.id, .init(name: "Acme Ltd", email: "pay@acme.example", currency: "USD", termsDays: 30))
        var e = try w.ledger.auditLog().entries[0]
        #expect(e.action == "customer.edited" && e.label == "Acme Ltd" && e.summary == "Changed email and payment terms")
        #expect(e.before == "email: ap@acme.example\npayment terms: 14 days" && e.after == "email: pay@acme.example\npayment terms: 30 days")
        // Saving without changing anything is not a change.
        try w.ledger.updateCustomer(c.id, .init(name: "Acme Ltd", email: "pay@acme.example", currency: "USD", termsDays: 30))
        #expect(try w.ledger.auditLog().total == 2)

        var s = w.ledger.settings
        s.businessName = "Northwind"; s.defaultTaxBp = 2000
        try w.ledger.updateSettings(s)
        e = try w.ledger.auditLog().entries[0]
        #expect(e.action == "settings.changed" && e.summary == "Changed business name and default tax")
        #expect(e.before == "business name: Your business\ndefault tax: 0%" && e.after == "business name: Northwind\ndefault tax: 20%")
        try w.ledger.updateSettings(s)
        #expect(try w.ledger.auditLog().total == 3)

        let schedule = try w.ledger.createSchedule(.init(customerId: c.id, name: "Retainer", interval: "monthly", nextDay: day("2026-04-01"), lines: [w.line(50_000)]))
        try w.ledger.deleteSchedule(schedule.id)
        let rule = try w.ledger.createReminderRule(.init(offsetDays: 14, subject: "Two weeks late", body: "Please pay {{amount_due}}."))
        try w.ledger.updateReminderRule(rule.id, .init(offsetDays: 14, subject: "Two weeks late", body: "Please pay {{amount_due}}.", active: false))
        try w.ledger.deleteReminderRule(rule.id)
        #expect(try actions(w).suffix(5) == ["schedule.created", "schedule.deleted", "reminder.rule_added", "reminder.rule_edited", "reminder.rule_deleted"])
        e = try w.ledger.auditLog().entries[1]
        #expect(e.label == "14 days after due" && e.before == "state: on" && e.after == "state: off")

        #expect(try w.ledger.removeCustomer(c.id) == "deleted")
        let kept = try w.customer("Kept Ltd")
        _ = try w.ledger.voidInvoice(try w.issued(kept).id)
        #expect(try w.ledger.removeCustomer(kept.id) == "archived")
        _ = try w.ledger.restoreCustomer(kept.id)
        #expect(try actions(w).filter { $0.hasPrefix("customer.") } == ["customer.created", "customer.edited", "customer.deleted", "customer.created", "customer.archived", "customer.restored"])
    }

    @Test func whoDidItIsRecorded() throws {
        let w = try World("2026-03-10")
        let api = API(ledger: w.ledger)
        let made = api.handle(HTTPRequest(method: "POST", path: "/api/customers", body: Data(#"{"name":"Acme Ltd","email":"ap@acme.example"}"#.utf8)))
        #expect(made?.status == 201)
        let c = try w.ledger.customers()[0].customer
        let inv = try w.ledger.acting(as: "console") { try w.issued(c, 10_000, issue: "2026-03-01", due: "2026-03-08") }
        #expect(api.handle(HTTPRequest(method: "GET", path: "/i/" + inv.token))?.status == 200)
        w.go("2026-03-16")
        #expect(try w.ledger.tick().remindersSent == 1)
        let log = try w.ledger.auditLog().entries
        #expect(log.map(\.action) == ["reminder.sent", "invoice.viewed", "invoice.sent", "invoice.created", "customer.created"])
        #expect(log.map(\.actor) == ["automation", "customer", "console", "console", "console"])
        #expect(log[0].summary.hasPrefix("Sent to ap@acme.example, 7 days after due: "))
        // The name is put back when the work is done, even when it fails.
        #expect(failure { try w.ledger.acting(as: "console") { _ = try w.ledger.voidInvoice(999) } }?.kind == .notFound)
        #expect(w.ledger.actor == "system")
    }

    @Test func aChangeThatFailsLeavesNoTrace() throws {
        let w = try World("2026-03-20")
        let c = try w.customer()
        let a = try w.issued(c, 5_000), b = try w.issued(c, 3_000)
        try w.ledger.importStatement(name: "s.csv", csv: "date,description,amount\n2026-03-12,SOMEONE ELSE,80.00\n", autoMatch: false)
        let line = try w.ledger.bankLines()[0]
        let before = try w.ledger.auditLog().total
        // The first invoice is paid and logged, then the second is refused: both the payment and its log line must go.
        let error = failure {
            try w.ledger.applyBankLine(line.id, [AllocationInput(invoiceId: a.id, amount: 5_000), AllocationInput(invoiceId: b.id, amount: 3_001)])
        }
        #expect(error?.kind == .invalid)
        #expect(try w.ledger.auditLog().total == before)
        #expect(try w.reload(a).paid == 0 && w.ledger.recentPayments().isEmpty && w.ledger.learnedPayers().isEmpty)

        // The same deposit placed properly writes every line at once.
        try w.ledger.applyBankLine(line.id, [AllocationInput(invoiceId: a.id, amount: 5_000), AllocationInput(invoiceId: b.id, amount: 3_000)])
        #expect(try actions(w).suffix(5) == ["payment.recorded", "invoice.paid", "payment.recorded", "invoice.paid", "payer.learned"])
        let learned = try w.ledger.auditLog().entries[0]
        #expect(learned.label == "SOMEONE ELSE" && learned.before == "unknown payer" && learned.after == "Acme Ltd")
        #expect(try w.ledger.auditLog().entries[1...].prefix(4).allSatisfy { $0.action != "payment.recorded" || $0.summary.hasSuffix("matched from a bank statement") })

        // Refused settings, a refused void and a refused payment write nothing either.
        let count = try w.ledger.auditLog().total
        var s = w.ledger.settings
        s.businessName = "Changed"; s.nextNumber = 1                // INV-0001 is taken
        #expect(failure { _ = try w.ledger.updateSettings(s) }?.kind == .conflict)
        #expect(failure { _ = try w.ledger.voidInvoice(a.id) }?.kind == .conflict)
        #expect(failure { _ = try w.ledger.recordPayment(b.id, .init(amount: 1)) }?.kind == .conflict)
        #expect(failure { _ = try w.ledger.updateCustomer(c.id, .init(name: "Acme Ltd", currency: "EUR")) }?.kind == .conflict)
        #expect(try w.ledger.auditLog().total == count && w.ledger.settings.businessName == "Your business")

        try w.ledger.forgetPayer(try w.ledger.learnedPayers()[0].id)
        #expect(try w.ledger.auditLog().entries[0].action == "payer.forgotten")
        #expect(failure { try w.ledger.forgetPayer(999) }?.kind == .notFound)
        #expect(try w.ledger.auditLog().total == count + 1)
    }

    @Test func theLogIsAsDurableAsTheChange() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        do {
            let w = try World(path: dir + "/remit.sqlite")
            try w.issued(try w.customer())
        }
        let again = try World(path: dir + "/remit.sqlite")
        #expect(try again.ledger.auditLog().entries.map(\.action) == ["invoice.sent", "invoice.created", "customer.created"])
    }

    @Test func theLogCanBeFilteredAndPaged() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        for _ in 0..<5 { try w.issued(c, 1_000) }
        w.go("2026-03-12")
        try w.acme50(c)
        w.go("2026-03-14")
        try w.ledger.recordPayment(try w.ledger.invoices(state: "unpaid")[0].id, .init(amount: 2_000))

        let all = try w.ledger.auditLog()
        #expect(all.total == 16 && all.entities == ["customer", "invoice", "payment"] && all.actors == ["system"])
        let page = try w.ledger.auditLog(offset: 4, limit: 4)
        #expect(page.entries.count == 4 && page.total == 16 && page.entries.map(\.id) == Array(all.entries.map(\.id)[4..<8]))
        #expect(try w.ledger.auditLog(offset: 12, limit: 10).entries.count == 4)
        #expect(try w.ledger.auditLog(offset: 40).entries.isEmpty)
        #expect(try w.ledger.auditLog(limit: 100_000).limit == 200)

        #expect(try w.ledger.auditLog(.init(entity: "payment")).total == 1)
        #expect(try w.ledger.auditLog(.init(action: "invoice.sent")).total == 6)
        #expect(try w.ledger.auditLog(.init(actor: "console")).total == 0)
        #expect(try w.ledger.auditLog(.init(search: "INV-0003")).entries.map(\.action) == ["invoice.sent"])
        #expect(try w.ledger.auditLog(.init(search: "50%")).total == 1)             // a percent sign is text, not a wildcard
        #expect(try w.ledger.auditLog(.init(search: "inv_0003")).total == 0)
        #expect(try w.ledger.auditLog(.init(from: day("2026-03-12"))).total == 5)
        #expect(try w.ledger.auditLog(.init(to: day("2026-03-12"))).total == 14)
        #expect(try w.ledger.auditLog(.init(from: day("2026-03-12"), to: day("2026-03-12"))).total == 3)
        #expect(try w.ledger.auditLog(.init(entity: "invoice", from: day("2026-03-14"))).entries.map(\.action) == ["invoice.paid"])
        #expect(failure { _ = try w.ledger.auditLog(.init(from: day("2026-03-12"), to: day("2026-03-11"))) }?.kind == .invalid)

        // A day is the business's day, not Greenwich's: 23:30 UTC on the 14th is already the 15th in Tokyo.
        var s = w.ledger.settings
        s.timezone = "Asia/Tokyo"
        w.box.now = Int64(day("2026-03-14").n) * 86_400 + 23 * 3600 + 1800
        try w.ledger.updateSettings(s)
        #expect(try w.ledger.auditLog(.init(from: day("2026-03-15"))).entries.map(\.action) == ["settings.changed"])
        #expect(try w.ledger.auditLog(.init(to: day("2026-03-14"))).total == 16)
    }

    @Test func theLogExportsAsCSV() throws {
        let w = try World("2026-03-10")
        let c = try w.ledger.createCustomer(.init(name: "=HYPERLINK(\"x\")", email: "a@b.example"))
        try w.issued(c, 2_500)
        let csv = try w.ledger.exportAuditCSV()
        let rows = CSV.parse(csv)
        #expect(rows[0] == ["time", "who", "action", "reference", "summary", "before", "after"])
        #expect(rows.count == 4 && rows[1][0] == "2026-03-10T12:00:00Z" && rows[1][2] == "customer.created")
        #expect(rows[1][3] == "'=HYPERLINK(\"x\")")                 // a spreadsheet must not run a customer's name as a formula
        #expect(rows[3][2] == "invoice.sent" && rows[3][3] == "INV-0001" && rows[3][5] == "draft" && rows[3][6] == "sent")
        #expect(try CSV.parse(w.ledger.exportAuditCSV(.init(entity: "customer"))).count == 2)
        #expect(Ledger.timestamp(0) == "1970-01-01T00:00:00Z" && Ledger.timestamp(1_773_532_799) == "2026-03-14T23:59:59Z")
    }

    @Test func theLogIsServedOverHTTP() throws {
        let w = try World("2026-03-10")
        let api = API(ledger: w.ledger, key: "s3cret-key-s3cret")
        func get(_ path: String, _ query: [String: String] = [:], key: String? = "s3cret-key-s3cret") -> HTTPResponse? {
            api.handle(HTTPRequest(method: "GET", path: path, query: query, headers: key.map { ["authorization": "Bearer " + $0] } ?? [:]))
        }
        func object(_ r: HTTPResponse?) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r?.body ?? Data())) as? [String: Any] ?? [:] }
        try w.issued(try w.customer())
        #expect(get("/api/admin/audit", key: nil)?.status == 401)
        #expect(get("/api/export/audit.csv", key: nil)?.status == 401)
        let page = object(get("/api/admin/audit"))
        #expect(page["total"] as? Int == 3 && (page["entries"] as? [[String: Any]])?.first?["action"] as? String == "invoice.sent")
        let one = object(get("/api/admin/audit", ["area": "customer", "limit": "1", "offset": "0", "who": "system", "q": "Acme"]))
        #expect(one["total"] as? Int == 1 && one["limit"] as? Int == 1)
        #expect(object(get("/api/admin/audit", ["from": "2026-03-11"]))["total"] as? Int == 0)
        #expect(get("/api/admin/audit", ["from": "yesterday"])?.status == 400)
        #expect(get("/api/admin/audit", ["limit": "lots"])?.status == 400)
        let csv = get("/api/export/audit.csv", ["area": "invoice"])
        #expect(csv?.status == 200 && csv?.contentType.hasPrefix("text/csv") == true && csv?.headers["Content-Disposition"] == "attachment; filename=\"audit.csv\"")
        #expect(csv?.text.components(separatedBy: "\n").count == 4 && csv?.text.contains("invoice.sent,INV-0001") == true)
    }
}

extension World {
    /// A customer whose name carries a percent sign, to prove searching treats it as text.
    func acme50(_ c: Customer) throws {
        _ = try ledger.createCustomer(.init(name: "Fifty 50% Ltd", email: "x@fifty.example"))
        _ = try ledger.sendInvoice(try draft(c, 2_000).id, deliver: true)
    }
}
