import Foundation
import Testing
@testable import RemitCore

@Suite struct AdminDataTests {
    @Test func theDataStatusCountsWhatIsThere() throws {
        let w = try World("2026-03-10")
        var status = try w.ledger.dataStatus()
        #expect(status.schemaVersion == Ledger.schemaVersion && status.expectedSchemaVersion == Ledger.schemaVersion)
        #expect(status.sizeBytes > 0 && status.sizeBytes % 512 == 0 && status.sqliteVersion.hasPrefix("3."))
        #expect(status.lastRun == nil && status.health == Health(ok: true, problem: nil) && status.now == w.box.now)
        #expect(status.counts.first { $0.name == "Reminder rules" }?.rows == 4)
        #expect(status.counts.filter { $0.name != "Reminder rules" }.allSatisfy { $0.rows == 0 })

        let c = try w.customer()
        let inv = try w.issued(c, 9_000)
        try w.ledger.recordPayment(inv.id, .init(amount: 4_000))
        _ = try w.draft(c)
        try w.ledger.tick()
        status = try w.ledger.dataStatus()
        let rows = Dictionary(uniqueKeysWithValues: status.counts.map { ($0.name, $0.rows) })
        #expect(rows["Customers"] == 1 && rows["Invoices"] == 2 && rows["Invoice lines"] == 2 && rows["Payments"] == 1)
        #expect(rows["Messages in the outbox"] == 1 && rows["Bank deposits"] == 0 && rows["Learned payers"] == 0)
        #expect(try w.ledger.auditLog().total == 5 && rows["Audit entries"] == 5)
        #expect(status.lastRun == w.box.now)
        // The same stalled-automation warning the health check gives.
        w.go("2026-03-11")
        #expect(try w.ledger.dataStatus().health.problem?.contains("last ran") == true)
    }

    @Test func theIntegrityCheckPassesHealthyBooksAndNamesDamage() throws {
        let w = try World()
        try w.issued(try w.customer())
        let fine = try w.ledger.integrityCheck()
        #expect(fine == IntegrityReport(ok: true, problems: [], checkedAt: w.box.now))
        // A payment pointing at an invoice that does not exist: something only a damaged or hand-edited file can hold.
        try w.ledger.db.exec("PRAGMA foreign_keys = OFF; INSERT INTO payments(invoice_id, amount, day, method, reference, created_at) VALUES(999, 1, 1, 'x', '', 0); PRAGMA foreign_keys = ON")
        let damaged = try w.ledger.integrityCheck()
        #expect(!damaged.ok && damaged.problems == ["a row in payments refers to a missing row in invoices"])
        #expect(try w.ledger.auditLog().entries.allSatisfy { $0.entity != "backup" })       // checking is not a change
    }

    @Test func backUpNowWritesATimestampedCopyAndLogsIt() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let w = try World("2026-03-14", path: dir + "/remit.sqlite")
        let inv = try w.issued(try w.customer(), 12_345)
        let folder = dir + "/backups"
        #expect(Ledger.backups(in: folder).isEmpty)                 // no folder yet is simply no backups

        let first = try w.ledger.acting(as: "console") { try w.ledger.takeBackup(in: folder) }
        #expect(first.name == "remit-20260314-120000.sqlite" && first.createdAt == w.box.now)
        #expect(first.sizeBytes > 4096 && first.sizeBytes == Int64(FileManager.default.contents(atPath: folder + "/" + first.name)?.count ?? 0))
        let entry = try w.ledger.auditLog().entries[0]
        #expect(entry.action == "backup.taken" && entry.label == first.name && entry.actor == "console" && entry.summary.contains("KB"))

        // The copy is the books as they were: it opens, and holds the invoice but not the later payment.
        try w.ledger.recordPayment(inv.id, .init(amount: 12_345))
        let copy = try Ledger(path: folder + "/" + first.name)
        #expect(try copy.invoices().map(\.number) == ["INV-0001"] && copy.invoices()[0].paid == 0)
        #expect(try copy.auditLog().entries.map(\.action) == ["invoice.sent", "invoice.created", "customer.created"])

        // Two in the same second do not collide, and a later one sorts first.
        let second = try w.ledger.takeBackup(in: folder)
        #expect(second.name == "remit-20260314-120000-2.sqlite")
        w.box.now += 3_725
        let third = try w.ledger.takeBackup(in: folder)
        #expect(third.name == "remit-20260314-130205.sqlite")
        try Data("not a backup".utf8).write(to: URL(fileURLWithPath: folder + "/notes.txt"))
        try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/remit-2026.sqlite"))
        let listed = Ledger.backups(in: folder)
        #expect(listed.map(\.name) == [third.name, second.name, first.name] && listed.allSatisfy { $0.sizeBytes > 4096 })
        #expect(listed[0].createdAt == w.box.now && listed[2].createdAt == first.createdAt)

        try w.ledger.deleteBackup(second.name, in: folder)
        #expect(Ledger.backups(in: folder).map(\.name) == [third.name, first.name])
        #expect(try w.ledger.auditLog().entries[0].action == "backup.deleted")
        let count = try w.ledger.auditLog().total
        #expect(failure { try w.ledger.deleteBackup(second.name, in: folder) }?.kind == .notFound)
        #expect(failure { try w.ledger.deleteBackup("notes.txt", in: folder) }?.kind == .notFound)
        #expect(failure { try w.ledger.deleteBackup("../remit.sqlite", in: folder) }?.kind == .notFound)
        #expect(try w.ledger.auditLog().total == count)
        #expect(FileManager.default.fileExists(atPath: folder + "/notes.txt") && FileManager.default.fileExists(atPath: dir + "/remit.sqlite"))
    }

    @Test func theDailyBackupRunsOnceADayAndDeletesOnlyItsOwn() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let w = try World("2026-03-14", path: dir + "/remit.sqlite")
        let folder = dir + "/backups"
        var s = w.ledger.settings
        #expect(s.dailyBackupsKept == 14)
        s.dailyBackupsKept = 2
        s.timezone = "Asia/Tokyo"                                   // noon UTC is nine in the evening there
        try w.ledger.updateSettings(s)

        let first = try #require(try w.ledger.takeDailyBackup(in: folder))
        let byHand = try w.ledger.acting(as: "console") { try w.ledger.takeBackup(in: folder) }
        w.box.now += 2 * 3600
        #expect(try w.ledger.takeDailyBackup(in: folder) == nil)
        w.box.now += 2 * 3600                                       // past midnight in Tokyo, still the 14th in UTC
        let second = try #require(try w.ledger.takeDailyBackup(in: folder))
        w.box.now += 86_400
        let third = try #require(try w.ledger.takeDailyBackup(in: folder))
        #expect(Ledger.backups(in: folder).map(\.name) == [third.name, second.name, byHand.name])
        let last = try w.ledger.auditLog().entries[0]
        #expect(last.action == "backup.deleted" && last.label == first.name && last.actor == "automation")

        s.dailyBackupsKept = 0
        try w.ledger.updateSettings(s)
        w.box.now += 86_400
        #expect(try w.ledger.takeDailyBackup(in: folder) == nil)
        #expect(Ledger.backups(in: folder).count == 3)              // switching it off deletes nothing
        s.dailyBackupsKept = 366
        #expect(failure { try w.ledger.updateSettings(s) }?.kind == .invalid)
    }

    @Test func aBackupThatCannotBeWrittenIsNotLogged() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let w = try World(path: dir + "/remit.sqlite")
        try Data("in the way".utf8).write(to: URL(fileURLWithPath: dir + "/backups"))       // a file where the folder should be
        #expect(failure { try w.ledger.takeBackup(in: dir + "/backups") }?.kind == .conflict)
        #expect(try w.ledger.auditLog().total == 0)
    }

    @Test func anInterruptedBackupIsNotMistakenForAWholeOne() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let w = try World(path: dir + "/remit.sqlite")
        // Left behind by a server that lost power halfway through an earlier copy.
        let path = dir + "/it's a copy.sqlite"
        try Data("half a database".utf8).write(to: URL(fileURLWithPath: path + ".partial"))
        try w.ledger.backup(to: path)
        #expect(try Ledger(path: path).integrityCheck().ok)
        #expect(!FileManager.default.fileExists(atPath: path + ".partial"))
        #expect(throws: (any Error).self) { try w.ledger.backup(to: dir + "/no such folder/copy.sqlite") }
    }

    @Test func aCopyFromTheCommandLineDoesNotUpgradeTheBooks() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let live = dir + "/remit.sqlite"
        let w = try World(path: live)
        try w.issued(try w.customer())
        #expect(try Ledger.backup(from: live, to: dir + "/now.sqlite") == 1)
        let noted = try w.ledger.auditLog(limit: 1).entries[0]
        #expect(noted.action == "backup.taken" && noted.label == "now.sqlite" && noted.actor == "command line")
        try rewind(w.ledger.db, to: 5)
        #expect(try Ledger.backup(from: live, to: dir + "/old.sqlite") == 1)
        #expect(try w.ledger.db.scalar("PRAGMA user_version") == 5)
        #expect(try Database(path: dir + "/old.sqlite").scalar("PRAGMA user_version") == 5)
        #expect(failure { try Ledger.backup(from: live, to: dir + "/old.sqlite") }?.kind == .conflict)
        #expect(failure { try Ledger.backup(from: dir + "/none.sqlite", to: dir + "/x.sqlite") }?.kind == .notFound)
    }

    @Test func restoringPutsABackupInPlaceAndKeepsWhatWasThere() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let live = dir + "/remit.sqlite", copy = dir + "/copy.sqlite", clock = Clock.fixed(1_773_480_600)
        // The old books stay open while they are replaced, so their write-ahead log is still on disk.
        let w = try World(path: live)
        try w.customer("Acme Ltd")
        try w.ledger.backup(to: copy)
        try w.customer("Added Later Ltd")
        let kept = try #require(try Ledger.restore(from: copy, into: dir, clock: clock))
        let restored = try Ledger(path: live)
        #expect(try restored.customers().map(\.customer.name) == ["Acme Ltd"])
        #expect(try restored.integrityCheck().ok)
        let last = try restored.auditLog(limit: 1).entries[0]
        #expect(last.action == "backup.restored" && last.actor == "command line" && last.label == "copy.sqlite")
        #expect(Ledger.backups(in: dir + "/backups").map(\.name) == [kept])
        #expect(try Ledger(path: dir + "/backups/" + kept).customers().count == 2)
        #expect(!FileManager.default.fileExists(atPath: dir + "/remit.restoring.sqlite"))
    }

    @Test func aBadBackupLeavesTheBooksAlone() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try World(path: dir + "/remit.sqlite").customer("Acme Ltd")
        try Data("not a database, whatever its name says".utf8).write(to: URL(fileURLWithPath: dir + "/text.sqlite"))
        try Database(path: dir + "/other.sqlite").exec("CREATE TABLE notes(x); PRAGMA user_version = 3")
        try World(path: dir + "/newer.sqlite").ledger.db.exec("PRAGMA user_version = 99")
        #expect(failure { try Ledger.restore(from: dir + "/missing.sqlite", into: dir) }?.kind == .notFound)
        #expect(failure { try Ledger.restore(from: dir + "/text.sqlite", into: dir) }?.message.contains("is not a database") == true)
        #expect(failure { try Ledger.restore(from: dir + "/other.sqlite", into: dir) }?.message.contains("not one of remit's") == true)
        #expect(failure { try Ledger.restore(from: dir + "/newer.sqlite", into: dir) }?.message.contains("newer remit") == true)
        #expect(try Ledger(path: dir + "/remit.sqlite").customers().map(\.customer.name) == ["Acme Ltd"])
        #expect(Ledger.backups(in: dir + "/backups").isEmpty)
    }

    @Test func anUpgradeLeavesACopyOfTheBooksAsTheyWere() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/remit.sqlite", folder = dir + "/backups", clock = Clock.fixed(1_773_480_600)
        #expect(try Ledger.backUpBeforeUpgrade(path: path, in: folder, clock: clock) == nil)      // no books yet
        do {
            let w = try World(path: path)
            try w.customer("Acme Ltd")
            #expect(try Ledger.backUpBeforeUpgrade(path: path, in: folder, clock: clock) == nil)  // already current
            try rewind(w.ledger.db, to: 4)
        }
        let kept = try #require(try Ledger.backUpBeforeUpgrade(path: path, in: folder, clock: clock))
        let current = try Ledger(path: path)
        #expect(try current.db.scalar("PRAGMA user_version") == Ledger.schemaVersion)
        let before = try Database(path: folder + "/" + kept)
        #expect(try before.scalar("PRAGMA user_version") == 4 && (try before.scalar("SELECT COUNT(*) FROM customers")) == 1)
    }

    @Test func onlyBackupNamesAreBackupNames() {
        #expect(Ledger.backupName(at: 0) == "remit-19700101-000000.sqlite")
        #expect(Ledger.backupTime("remit-20260314-093000.sqlite") == Int64(day("2026-03-14").n) * 86_400 + 9 * 3600 + 30 * 60)
        #expect(Ledger.backupTime("remit-20260314-093000-2.sqlite") == Ledger.backupTime("remit-20260314-093000.sqlite"))
        for bad in ["remit.sqlite", "remit-20260314-093000.sqlite.bak", "remit-20260314-093000-1.sqlite", "remit-20260314-093000-10.sqlite",
                    "remit-20261314-093000.sqlite", "remit-20260314-253000.sqlite", "remit-2026031a-093000.sqlite", "remit-20260314_093000.sqlite",
                    "../remit-20260314-093000.sqlite", "remit-20260314-093000/.sqlite", "remit-20260314-0930/../x.sqlite", ""] {
            #expect(Ledger.backupTime(bad) == nil, "\(bad)")
        }
        #expect(Ledger.size(900) == "900 bytes" && Ledger.size(831_488) == "812 KB" && Ledger.size(3_565_158) == "3.4 MB")
    }
}

@Suite struct AdminAutomationTests {
    @Test func pausingEverythingStopsRemindersUntilTheyAreResumed() throws {
        let w = try World("2026-03-01")
        let c = try w.customer()
        let inv = try w.issued(c, 10_000, issue: "2026-03-01", due: "2026-03-08")
        let draft = try w.draft(c)
        #expect(try w.ledger.invoice(inv.id).nextReminder?.day == day("2026-03-05"))
        var status = try w.ledger.setRemindersPaused(true)
        #expect(status.remindersPaused && status.pausedAt == w.box.now && status.unpaidInvoices == 1 && status.heldInvoices == 0)
        #expect(w.ledger.remindersPausedAt == w.box.now)
        #expect(try w.ledger.invoice(inv.id).nextReminder == nil)
        try w.ledger.setRemindersPaused(true)                       // already paused: nothing more to record
        #expect(try w.ledger.auditLog(.init(action: "reminder.paused_all")).total == 1)

        // Three rules come due while paused, and none is sent. Recurring invoices and issuing carry on.
        try w.ledger.createSchedule(.init(customerId: c.id, name: "Retainer", interval: "monthly", nextDay: day("2026-03-10"), lines: [w.line(5_000)]))
        for d in ["2026-03-05", "2026-03-09", "2026-03-15"] {
            w.go(d)
            #expect(try w.ledger.tick().remindersSent == 0)
        }
        #expect(w.mailer.delivered.filter { $0.subject.contains("overdue") || $0.subject.contains("is due") }.isEmpty)
        #expect(try w.ledger.invoices().count == 3 && w.ledger.sendInvoice(draft.id).invoice.number == "INV-0003")
        #expect(try w.reload(inv).state == "overdue")               // still owed and still late in every report

        // Resuming sends the one reminder that matters now, not the three that were missed.
        status = try w.ledger.setRemindersPaused(false)
        #expect(!status.remindersPaused && status.pausedAt == nil && w.ledger.remindersPausedAt == nil)
        let tick = try w.ledger.tick()
        #expect(tick.remindersSent == 1 && tick.remindersSkipped == 1)
        #expect(try w.ledger.outbox().filter { $0.kind == "reminder" }.map(\.subject) == ["Reminder: invoice INV-0001 is 7 days overdue"])
        try w.ledger.setRemindersPaused(false)
        let log = try w.ledger.auditLog(.init(search: "All reminders")).entries
        #expect(log.map(\.action) == ["reminder.resumed_all", "reminder.paused_all"])
        #expect(log[0].before == "paused since 2026-03-01T12:00:00Z" && log[0].after == "sending" && log[1].after == "paused")
    }

    @Test func theAutomationStatusShowsEachRule() throws {
        let w = try World("2026-03-01")
        let c = try w.customer()
        let quiet = try w.customer("No Email Ltd", email: "")
        let inv = try w.issued(c, 10_000, issue: "2026-03-01", due: "2026-03-08")
        try w.issued(quiet, 2_000, issue: "2026-03-01", due: "2026-03-08")
        let rules = try w.ledger.reminderRules()
        _ = try w.ledger.updateReminderRule(rules[3].id, .init(offsetDays: 21, subject: rules[3].subject, body: rules[3].body, active: false))
        try w.ledger.createSchedule(.init(customerId: c.id, name: "Retainer", interval: "monthly", nextDay: day("2026-04-01"), lines: [w.line(5_000)]))
        w.go("2026-03-05"); try w.ledger.tick()
        w.go("2026-03-09"); try w.ledger.tick()
        try w.ledger.pauseReminders(inv.id, until: day("2026-03-20"))
        let s = try w.ledger.automationStatus()
        #expect(s.rules.map(\.rule.offsetDays) == [-3, 1, 7, 21] && s.rules.map(\.rule.active) == [true, true, true, false])
        #expect(s.rules.map(\.sent) == [1, 1, 0, 0] && s.rules.map(\.failed) == [1, 1, 0, 0])
        #expect(s.rules[1].lastSentAt == w.box.now && s.rules[2].lastSentAt == nil)
        #expect(s.unpaidInvoices == 2 && s.heldInvoices == 1 && s.activeSchedules == 1 && s.nextScheduledInvoice == day("2026-04-01"))
        #expect(!s.remindersPaused && s.lastRun == w.box.now && s.health.ok)
    }
}

@Suite struct AdminAPITests {
    private let key = "s3cret-key-s3cret"
    private func call(_ api: some Answers, _ method: String, _ path: String, key: String? = "s3cret-key-s3cret") -> HTTPResponse? {
        api.handle(HTTPRequest(method: method, path: path, headers: key.map { ["authorization": "Bearer " + $0] } ?? [:]))
    }
    private func object(_ r: HTTPResponse?) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r?.body ?? Data())) as? [String: Any] ?? [:] }

    @Test func theAdminPageIsOneRequestAndNeverShowsTheKey() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let w = try World("2026-03-14", path: dir + "/remit.sqlite")
        try w.issued(try w.customer())
        let api = try site(w.ledger, key: key, folder: dir, server: ServerInfo(host: "10.0.0.5", port: 8443, requestLog: true))
        for (method, path) in [("GET", "/api/admin"), ("POST", "/api/admin/backups"), ("GET", "/api/admin/backups"), ("POST", "/api/admin/integrity"),
                               ("POST", "/api/admin/reminders/pause"), ("DELETE", "/api/admin/backups/remit-20260314-120000.sqlite")] {
            #expect(call(api, method, path, key: nil)?.status == 401, "\(method) \(path)")
        }
        let page = call(api, "GET", "/api/admin")
        #expect(page?.status == 200 && page?.text.contains(key) == false)
        let admin = object(page)
        let security = admin["security"] as! [String: Any]
        #expect(security["accessKey"] as? Bool == true && security["host"] as? String == "10.0.0.5" && security["port"] as? Int == 8443)
        #expect(security["loopbackOnly"] as? Bool == false && security["requestLog"] as? Bool == true && security["emailSimulated"] as? Bool == false)
        #expect(security["contentPolicy"] as? String == API.contentPolicy && security.count == 7)
        let data = admin["data"] as! [String: Any]
        #expect(data["schemaVersion"] as? Int == Int(Ledger.schemaVersion) && (data["sizeBytes"] as? Int ?? 0) > 0 && (data["counts"] as? [[String: Any]])?.count == 10)
        #expect((data["health"] as? [String: Any])?["ok"] as? Bool == true)
        #expect((admin["backups"] as? [Any])?.isEmpty == true && admin["backupFolder"] as? String == "backups")          // not where on the disk, to someone elsewhere
        #expect(((admin["automation"] as? [String: Any])?["rules"] as? [Any])?.count == 4)

        // An open local server reports exactly that.
        let open = object(call(API(ledger: w.ledger), "GET", "/api/admin", key: nil))["security"] as! [String: Any]
        #expect(open["accessKey"] as? Bool == false && open["loopbackOnly"] as? Bool == true && open["host"] as? String == "127.0.0.1")
        #expect((object(call(API(ledger: try World().ledger), "GET", "/api/admin", key: nil))["security"] as? [String: Any])?["emailSimulated"] as? Bool == false)
        #expect((object(call(API(ledger: try Ledger(path: ":memory:")), "GET", "/api/admin", key: nil))["security"] as? [String: Any])?["emailSimulated"] as? Bool == true)
    }

    @Test func backupsCanBeTakenListedDownloadedAndDeletedOverHTTP() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let w = try World("2026-03-14", path: dir + "/remit.sqlite")
        try w.issued(try w.customer())
        let api = try site(w.ledger, key: key, folder: dir)
        let made = call(api, "POST", "/api/admin/backups")
        #expect(made?.status == 201 && object(made)["name"] as? String == "remit-20260314-120000.sqlite" && (object(made)["sizeBytes"] as? Int ?? 0) > 4096)
        let list = (try? JSONSerialization.jsonObject(with: call(api, "GET", "/api/admin/backups")?.body ?? Data())) as? [[String: Any]]
        #expect(list?.count == 1 && list?.first?["createdAt"] as? Int == Int(w.box.now))
        #expect((object(call(api, "GET", "/api/admin"))["backups"] as? [Any])?.count == 1)
        #expect(try w.ledger.auditLog().entries[0].action == "backup.taken" && w.ledger.auditLog().entries[0].actor == "console")

        let file = call(api, "GET", "/api/admin/backups/remit-20260314-120000.sqlite")
        #expect(file?.status == 200 && file?.contentType == "application/octet-stream")
        #expect(file?.headers["Content-Disposition"] == "attachment; filename=\"remit-20260314-120000.sqlite\"")
        #expect(file?.body.prefix(15) == Data("SQLite format 3".utf8) && file?.body.count == object(made)["sizeBytes"] as? Int)
        // Nothing but a backup can be fetched or deleted this way, whatever the name is dressed up as.
        for name in ["remit.sqlite", "..", "notes.txt", "remit-20260314-120000.sqlite.bak", "remit-20260315-120000.sqlite"] {
            #expect(call(api, "GET", "/api/admin/backups/" + name)?.status == 404, "\(name)")
            #expect(call(api, "DELETE", "/api/admin/backups/" + name)?.status == 404, "\(name)")
        }
        #expect(call(api, "DELETE", "/api/admin/backups/remit-20260314-120000.sqlite")?.status == 200)
        #expect(call(api, "GET", "/api/admin/backups/remit-20260314-120000.sqlite")?.status == 404)
        #expect(call(api, "GET", "/api/admin/backups")?.text == "[]")
        #expect(FileManager.default.fileExists(atPath: dir + "/remit.sqlite"))

        // A ledger with no folder of its own says so and takes nothing.
        let floating = try site(try World().ledger, key: key)
        let refused = call(floating, "POST", "/api/admin/backups")
        #expect(refused?.status == 409 && (object(refused)["error"] as? String)?.contains("no data folder") == true)
        #expect(object(call(floating, "GET", "/api/admin"))["backupFolder"] == nil)
    }

    @Test func integrityAndTheReminderSwitchOverHTTP() throws {
        let w = try World("2026-03-01")
        let api = try site(w.ledger, key: key)
        try w.issued(try w.customer(), 10_000, issue: "2026-03-01", due: "2026-03-08")
        let check = object(call(api, "POST", "/api/admin/integrity"))
        #expect(check["ok"] as? Bool == true && (check["problems"] as? [Any])?.isEmpty == true && check["checkedAt"] as? Int == Int(w.box.now))
        #expect(call(api, "GET", "/api/admin/integrity")?.status == 404)

        let paused = object(call(api, "POST", "/api/admin/reminders/pause"))
        #expect(paused["remindersPaused"] as? Bool == true && paused["pausedAt"] as? Int == Int(w.box.now))
        w.go("2026-03-09")
        #expect(object(call(api, "POST", "/api/tick"))["remindersSent"] as? Int == 0)
        #expect((object(call(api, "GET", "/api/admin"))["automation"] as? [String: Any])?["remindersPaused"] as? Bool == true)
        let resumed = object(call(api, "POST", "/api/admin/reminders/resume"))
        #expect(resumed["remindersPaused"] as? Bool == false && resumed["pausedAt"] == nil)
        #expect(object(call(api, "POST", "/api/tick"))["remindersSent"] as? Int == 1)
        #expect(call(api, "POST", "/api/admin/reminders/stop")?.status == 404)
        let log = try w.ledger.auditLog(.init(entity: "reminder")).entries
        #expect(log.map(\.action) == ["reminder.sent", "reminder.resumed_all", "reminder.paused_all"])
        #expect(log.map(\.actor) == ["automation", "console", "console"])
    }
}
