import Foundation

/// What the running server knows about itself, for the admin page. None of it is secret:
/// the access key is reported only as set or not set.
public struct ServerInfo: Sendable {
    /// The folder that holds the database, or nil when there is none (an in-memory ledger in a test).
    public var dataDirectory: String?
    public var host: String
    public var port: Int
    public var requestLog: Bool
    public init(dataDirectory: String? = nil, host: String = "127.0.0.1", port: Int = 7900, requestLog: Bool = false) {
        self.dataDirectory = dataDirectory; self.host = host; self.port = port; self.requestLog = requestLog
    }
}

public struct TableCount: Codable, Equatable, Sendable {
    public var name: String
    public var rows: Int64
}

public struct DataStatus: Codable, Equatable, Sendable {
    public var schemaVersion: Int64
    /// The version this build expects. The two differ only if a migration has not run.
    public var expectedSchemaVersion: Int64
    public var sizeBytes: Int64
    public var sqliteVersion: String
    public var counts: [TableCount]
    /// When recurring invoices and reminders last ran; nil before the first run.
    public var lastRun: Int64?
    public var health: Health
    public var now: Int64
}

public struct IntegrityReport: Codable, Equatable, Sendable {
    public var ok: Bool
    public var problems: [String]
    public var checkedAt: Int64
}

public struct BackupFile: Codable, Equatable, Sendable {
    public var name: String
    public var sizeBytes: Int64
    public var createdAt: Int64
}

public struct RuleStatus: Codable, Equatable, Sendable {
    public var rule: ReminderRule
    public var sent: Int64
    public var failed: Int64
    public var lastSentAt: Int64?
}

public struct AutomationStatus: Codable, Equatable, Sendable {
    public var remindersPaused: Bool
    public var pausedAt: Int64?
    public var rules: [RuleStatus]
    /// Issued invoices still owed: the ones reminders exist for.
    public var unpaidInvoices: Int64
    /// Of those, how many have their own reminders on hold until a promised date.
    public var heldInvoices: Int64
    public var activeSchedules: Int64
    public var nextScheduledInvoice: Day?
    public var lastRun: Int64?
    public var health: Health
}

public struct SecurityStatus: Codable, Equatable, Sendable {
    /// Whether the server has an access key that opens these books. The key itself is never reported.
    public var accessKey: Bool
    public var host: String
    public var port: Int
    public var loopbackOnly: Bool
    public var contentPolicy: String
    public var requestLog: Bool
    public var emailSimulated: Bool
}

extension Ledger {
    // MARK: Data

    public func dataStatus() throws -> DataStatus {
        try locked {
            let tables = [("Customers", "customers"), ("Invoices", "invoices"), ("Invoice lines", "invoice_lines"), ("Payments", "payments"),
                          ("Recurring schedules", "schedules"), ("Reminder rules", "reminder_rules"), ("Messages in the outbox", "outbox"),
                          ("Bank deposits", "bank_lines"), ("Learned payers", "payer_aliases"), ("Audit entries", "audit_log")]
            let version = try db.one("SELECT sqlite_version() AS v")?.text("v") ?? ""
            return DataStatus(
                schemaVersion: try db.scalar("PRAGMA user_version"), expectedSchemaVersion: Ledger.schemaVersion,
                sizeBytes: try db.scalar("PRAGMA page_count") * (try db.scalar("PRAGMA page_size")), sqliteVersion: version,
                counts: try tables.map { TableCount(name: $0.0, rows: try db.scalar("SELECT COUNT(*) FROM \($0.1)")) },
                lastRun: lastTick, health: health(), now: now)
        }
    }

    /// Asks SQLite to read every page and index and confirm they agree, then looks for rows that point at
    /// something that no longer exists. Slow on a very large file, harmless on any.
    public func integrityCheck() throws -> IntegrityReport {
        try locked {
            var problems = try db.query("PRAGMA integrity_check(20)").compactMap { $0.values.first }.compactMap { value -> String? in
                if case .text(let line) = value, line != "ok" { return line }
                return nil
            }
            for row in try db.query("PRAGMA foreign_key_check").prefix(20) {
                problems.append("a row in \(row.text("table")) refers to a missing row in \(row.text("parent"))")
            }
            return IntegrityReport(ok: problems.isEmpty, problems: problems, checkedAt: now)
        }
    }

    // MARK: Backups

    /// "remit-20260314-093000.sqlite": the moment the copy was taken, in UTC, so the names sort by age.
    static func backupName(at epoch: Int64) -> String {
        "remit-" + timestamp(epoch).filter { $0.isNumber || $0 == "T" }.replacingOccurrences(of: "T", with: "-") + ".sqlite"
    }

    /// A name for a copy taken at `epoch` that no file in the folder has yet.
    private static func freeBackupName(in folder: String, at epoch: Int64) throws -> String {
        let base = backupName(at: epoch)
        var name = base
        var n = 2
        while FileManager.default.fileExists(atPath: folder + "/" + name) {
            guard n <= 9 else { throw RemitError.conflict("a backup was taken a moment ago; try again in a second") }
            name = String(base.dropLast(7)) + "-\(n).sqlite"
            n += 1
        }
        return name
    }

    /// The moment a backup's name records, or nil for any other file name. Only names of exactly this shape are
    /// ever opened or deleted through the API, so a name cannot reach outside the backups folder.
    static func backupTime(_ name: String) -> Int64? {
        let bytes = Array(name.utf8)
        guard name.hasPrefix("remit-"), name.hasSuffix(".sqlite"), bytes.count >= 28, bytes.count <= 30 else { return nil }
        let stamp = bytes[6..<21]
        guard stamp.enumerated().allSatisfy({ $0.offset == 8 ? $0.element == 45 : ($0.element >= 48 && $0.element <= 57) }) else { return nil }
        // An optional "-2" to "-9" tells apart two copies taken in the same second.
        let extra = bytes[21..<(bytes.count - 7)]
        guard extra.isEmpty || (extra.count == 2 && extra.first == 45 && extra.last! >= 50 && extra.last! <= 57) else { return nil }
        let digits = String(decoding: stamp, as: UTF8.self)
        let part = { (from: Int, length: Int) -> Int in
            let start = digits.index(digits.startIndex, offsetBy: from)
            return Int(digits[start..<digits.index(start, offsetBy: length)]) ?? 0
        }
        guard let day = Day(String(format: "%04d-%02d-%02d", part(0, 4), part(4, 2), part(6, 2))),
              part(9, 2) < 24, part(11, 2) < 60, part(13, 2) < 60 else { return nil }
        return Int64(day.n) * 86_400 + Int64(part(9, 2) * 3600 + part(11, 2) * 60 + part(13, 2))
    }

    private static func fileSize(_ path: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// The backups in a folder, newest first. Other files there are not listed.
    public static func backups(in folder: String) -> [BackupFile] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.compactMap { name in backupTime(name).map { BackupFile(name: name, sizeBytes: fileSize(folder + "/" + name), createdAt: $0) } }
            .sorted { ($0.createdAt, $0.name.count, $0.name) > ($1.createdAt, $1.name.count, $1.name) }     // "-2" is later than none
    }

    /// Writes a complete copy of the books into `folder` under a name made from the time, and notes it in the audit log.
    /// The copy holds everything up to the moment it was taken; the note about it is therefore in the live books only.
    @discardableResult
    public func takeBackup(in folder: String) throws -> BackupFile {
        try locked {
            do { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) } catch {
                throw RemitError.conflict("the backups folder cannot be created: \(error.localizedDescription)")
            }
            let name = try Ledger.freeBackupName(in: folder, at: now)
            let path = folder + "/" + name
            do { try backup(to: path) } catch let e as RemitError { throw e } catch {
                throw RemitError.conflict("the backup could not be written: \(error)")
            }
            let file = BackupFile(name: name, sizeBytes: Ledger.fileSize(path), createdAt: now)
            do { try noteBackup(name: name, sizeBytes: file.sizeBytes) } catch {
                try? FileManager.default.removeItem(atPath: path)      // a copy nobody can account for is not kept
                throw error
            }
            return file
        }
    }

    /// Puts a backup in place of the books in `dataDirectory`. The server must be stopped.
    ///
    /// Everything that can go wrong is tried on a copy first: the file must be readable, undamaged, hold remit's
    /// books and be of a version this build knows. Only then do the present books move to the backups folder and
    /// the copy take their place, without the write-ahead log of the old file, which SQLite would otherwise
    /// replay into the new one. Returns the name the present books were kept under, or nil if there were none.
    @discardableResult
    public static func restore(from source: String, into dataDirectory: String, clock: Clock = .system) throws -> String? {
        let files = FileManager.default
        guard files.fileExists(atPath: source) else { throw RemitError.notFound("there is no file at \(source)") }
        guard fileSize(source + "-wal") == 0 else {
            throw RemitError.conflict("\(source) is in use, or was not closed properly; copy it with “remit backup” first")
        }
        let live = dataDirectory + "/remit.sqlite", incoming = dataDirectory + "/remit.restoring.sqlite"
        let discard = { (path: String) in for suffix in ["", "-wal", "-shm"] { try? files.removeItem(atPath: path + suffix) } }
        discard(incoming)
        defer { discard(incoming) }
        do { try files.copyItem(atPath: source, toPath: incoming) } catch {
            throw RemitError.conflict("\(source) could not be copied: \(error.localizedDescription)")
        }
        do {
            let raw: Database, version: Int64, tables: Int64
            do {
                raw = try Database(path: incoming)
                version = try raw.scalar("PRAGMA user_version")
                tables = try raw.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN ('settings', 'customers', 'invoices', 'payments')")
            } catch { throw RemitError.invalid("\(source) is not a database: \(error)") }
            guard version >= 1, tables == 4 else { throw RemitError.invalid("\(source) is a database, but not one of remit's") }
        }
        do {
            let ledger = try Ledger(path: incoming, clock: clock)
            let report = try ledger.integrityCheck()
            guard report.ok else { throw RemitError.conflict("\(source) is damaged: \(report.problems.prefix(3).joined(separator: "; "))") }
            try ledger.acting(as: "command line") {
                try ledger.write { try ledger.audit("backup.restored", label: String(source.split(separator: "/").last ?? "backup"), "The books were replaced with this backup") }
            }
        }
        var kept: String?
        if files.fileExists(atPath: live) {
            let folder = dataDirectory + "/backups"
            try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let name = try freeBackupName(in: folder, at: clock.now())
            do { try Database(path: live).copy(to: folder + "/" + name) } catch {
                // Too damaged to copy cleanly, which may be why this is being run: keep the file as it is.
                try files.copyItem(atPath: live, toPath: folder + "/" + name)
            }
            kept = name
            discard(live)
        }
        try files.moveItem(atPath: incoming, toPath: live)
        return kept
    }

    /// Copies the books in the file `source` to a new file, whether or not a server is running on them.
    ///
    /// Opening them as a `Ledger` would upgrade them, and the moment before an upgrade is exactly when people make a copy:
    /// perhaps with an older server still running on the file. So they are only read, and the copy is noted in their audit
    /// log only when they are already of this build's version. Returns how many invoices were copied.
    @discardableResult
    public static func backup(from source: String, to path: String, clock: Clock = .system) throws -> Int64 {
        let files = FileManager.default
        guard files.fileExists(atPath: source) else { throw RemitError.notFound("there is no database at \(source)") }
        guard !files.fileExists(atPath: path) else { throw RemitError.conflict("\(path) already exists") }
        let db = try Database(path: source)
        let version = try db.scalar("PRAGMA user_version")
        guard version >= 1 else { throw RemitError.invalid("\(source) does not hold remit's books") }
        try db.copy(to: path)
        if version == schemaVersion {
            let ledger = try Ledger(path: source, clock: clock)
            try ledger.acting(as: "command line") { try ledger.noteBackup(name: URL(fileURLWithPath: path).lastPathComponent, sizeBytes: fileSize(path)) }
        }
        return try Database(path: path).scalar("SELECT COUNT(*) FROM invoices")
    }

    /// Before a newer build changes the shape of the books, keeps a copy as the older build left them, so an upgrade
    /// can be undone. Returns the copy's name, or nil when there is nothing to upgrade.
    @discardableResult
    public static func backUpBeforeUpgrade(path: String, in folder: String, clock: Clock = .system) throws -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let db = try Database(path: path)
        let version = try db.scalar("PRAGMA user_version")
        guard version >= 1, version < schemaVersion else { return nil }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let name = try freeBackupName(in: folder, at: clock.now())
        try db.copy(to: folder + "/" + name)
        return name
    }

    /// Takes the day's backup if it is still due, then deletes the oldest daily ones past the number to keep.
    /// Returns nil when there was nothing to do.
    ///
    /// Only copies the audit log says were written here are ever deleted. One taken by hand, left by an upgrade or put
    /// in the folder by someone else stays until a person removes it.
    @discardableResult
    public func takeDailyBackup(in folder: String) throws -> BackupFile? {
        try locked { try acting(as: "automation") {
            let keep = Int(settings.dailyBackupsKept)
            guard keep > 0 else { return nil }
            let mine = "action = 'backup.taken' AND actor = 'automation'"
            if let last = try db.one("SELECT at FROM audit_log WHERE \(mine) ORDER BY id DESC LIMIT 1"),
               Day.at(last.int("at"), zone: settings.timezone) >= today { return nil }
            let taken = try takeBackup(in: folder)
            let daily = Set(try db.query("SELECT label FROM audit_log WHERE \(mine)").map { $0.text("label") })
            for old in Ledger.backups(in: folder).filter({ daily.contains($0.name) }).dropFirst(keep) { try deleteBackup(old.name, in: folder) }
            return taken
        } }
    }

    /// Records in the audit log that a copy of the books was written.
    public func noteBackup(name: String, sizeBytes: Int64) throws {
        try write { try audit("backup.taken", label: name, "A complete copy of the books was written (\(Ledger.size(sizeBytes)))") }
    }

    public func deleteBackup(_ name: String, in folder: String) throws {
        try locked {
            let path = folder + "/" + name
            guard Ledger.backupTime(name) != nil, FileManager.default.fileExists(atPath: path) else { throw RemitError.notFound("no backup named \(name)") }
            let size = Ledger.fileSize(path)
            try write {
                try audit("backup.deleted", label: name, "Backup deleted (\(Ledger.size(size)))")
                // Last, inside the transaction: if the file cannot be removed, the note about it is not kept either.
                do { try FileManager.default.removeItem(atPath: path) } catch {
                    throw RemitError.conflict("\(name) could not be deleted: \(error.localizedDescription)")
                }
            }
        }
    }

    /// "812 KB", "3.4 MB".
    static func size(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) bytes" }
        if bytes < 1024 * 1024 { return "\((bytes + 512) / 1024) KB" }
        return String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    // MARK: Automation

    /// When every reminder was put on hold, or nil while they are being sent.
    public var remindersPausedAt: Int64? {
        locked { (try? db.one("SELECT value FROM settings WHERE key = 'reminders_paused'")).flatMap { Int64($0.text("value")) } }
    }

    /// Stops or restarts every reminder at once. Invoices stay overdue in every report and recurring invoices
    /// are still created: only the chasing stops. When reminders resume, each invoice gets its latest one, not the backlog.
    @discardableResult
    public func setRemindersPaused(_ paused: Bool) throws -> AutomationStatus {
        try write {
            let since = remindersPausedAt
            if paused, since == nil {
                try db.run("INSERT INTO settings(key, value) VALUES('reminders_paused', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [.text(String(now))])
                try audit("reminder.paused_all", label: "All reminders", "Every reminder put on hold", before: "sending", after: "paused")
            } else if !paused, let since {
                try db.run("DELETE FROM settings WHERE key = 'reminders_paused'")
                try audit("reminder.resumed_all", label: "All reminders", "Reminders are being sent again", before: "paused since \(Ledger.timestamp(since))", after: "sending")
            }
            return try automationStatus()
        }
    }

    public func automationStatus() throws -> AutomationStatus {
        try locked {
            let today = self.today
            var tallies: [Int64: (sent: Int64, failed: Int64, last: Int64?)] = [:]
            for r in try db.query("SELECT rule_id, outcome, COUNT(*) AS n, MAX(at) AS last FROM reminders_sent GROUP BY rule_id, outcome") {
                var t = tallies[r.int("rule_id")] ?? (0, 0, nil)
                switch r.text("outcome") {
                case "sent": t.sent += r.int("n"); t.last = max(t.last ?? 0, r.int("last"))
                case "failed": t.failed += r.int("n")
                default: break
                }
                tallies[r.int("rule_id")] = t
            }
            let paused = remindersPausedAt
            return AutomationStatus(
                remindersPaused: paused != nil, pausedAt: paused,
                rules: try reminderRules().map { RuleStatus(rule: $0, sent: tallies[$0.id]?.sent ?? 0, failed: tallies[$0.id]?.failed ?? 0, lastSentAt: tallies[$0.id]?.last) },
                unpaidInvoices: try db.scalar("SELECT COUNT(*) FROM invoices WHERE status = 'open' AND sent_at IS NOT NULL"),
                heldInvoices: try db.scalar("SELECT COUNT(*) FROM invoices WHERE status = 'open' AND remind_after > ?", [.of(today)]),
                activeSchedules: try db.scalar("SELECT COUNT(*) FROM schedules s JOIN customers c ON c.id = s.customer_id WHERE s.active = 1 AND c.archived = 0"),
                nextScheduledInvoice: try db.one("SELECT MIN(s.next_day) AS d FROM schedules s JOIN customers c ON c.id = s.customer_id WHERE s.active = 1 AND c.archived = 0")?.optDay("d"),
                lastRun: lastTick, health: health())
        }
    }

    var emailIsSimulated: Bool { mailer is SimulatedMailer }
}
