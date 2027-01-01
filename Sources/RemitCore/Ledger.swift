import Foundation

/// Delivers email. The default records the message and sends nothing.
public protocol Mailer: Sendable {
    func deliver(to: String, subject: String, body: String) throws
}

public struct SimulatedMailer: Mailer {
    public init() {}
    public func deliver(to: String, subject: String, body: String) throws {}
}

/// The books: every rule about customers, invoices and payments lives here, behind one lock,
/// and every change is one SQLite transaction.
public final class Ledger: @unchecked Sendable {
    let db: Database
    private let lock = NSRecursiveLock()
    private let clock: Clock
    let mailer: Mailer
    /// Lets the demo replay months of history through the same code paths the live system uses.
    var nowOverride: Int64?
    private var cachedSettings: Settings?
    /// When recurring invoices and reminders last ran; nil until the first run.
    var lastTick: Int64?
    /// Who the audit log names for the changes being made right now. Only read or written while the lock is held.
    var actor = "system"

    public init(path: String, clock: Clock = .system, mailer: Mailer = SimulatedMailer()) throws {
        db = try Database(path: path)
        self.clock = clock
        self.mailer = mailer
        try migrate()
    }

    /// Closes the books for good, once whatever is using them has finished. Anything asked of them afterwards fails.
    func close() { locked { db.close() } }

    var now: Int64 { nowOverride ?? clock.now() }
    public var today: Day { Day.at(now, zone: settings.timezone) }

    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Runs `body` with every change in it attributed to `who` in the audit log: "console" for a person at the
    /// console or the API, "automation" for the scheduler, "customer" for someone opening their invoice link.
    /// The lock is held throughout, so no other thread's work is credited to the wrong name.
    public func acting<T>(as who: String, _ body: () throws -> T) rethrows -> T {
        try locked {
            let previous = actor
            actor = who
            defer { actor = previous }
            return try body()
        }
    }

    func write<T>(_ body: () throws -> T) throws -> T {
        try locked {
            do { return try db.tx(body) } catch {
                // The transaction rolled back, so anything cached during it may describe changes that never happened.
                cachedSettings = nil
                throw error
            }
        }
    }

    /// Like `write`, for one step of a larger change: a failure undoes this step alone.
    func step<T>(_ body: () throws -> T) throws -> T {
        do { return try db.savepoint(body) } catch {
            cachedSettings = nil
            throw error
        }
    }

    /// Writes a complete, consistent copy of the books to a new file. Safe while a server is running:
    /// SQLite takes the copy from a single read snapshot.
    public func backup(to path: String) throws {
        guard !FileManager.default.fileExists(atPath: path) else { throw RemitError.conflict("\(path) already exists") }
        try locked { try db.copy(to: path) }
    }

    /// Saves settings that are already known to be valid.
    func storeSettings(_ s: Settings) throws {
        let json = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        try db.run("INSERT INTO settings(key, value) VALUES('settings', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [.text(json)])
        cachedSettings = s
    }

    private func migrate() throws {
        let version = try db.scalar("PRAGMA user_version")
        // Books written by a newer build may hold things this one would misread or quietly drop.
        guard version <= Ledger.schemaVersion else {
            throw RemitError.conflict("these books were last opened by a newer remit (schema \(version); this build reads up to \(Ledger.schemaVersion)). Upgrade remit to open them.")
        }
        if version < 1 { try createSchema() }
        if version < 2 {
            // A promise to pay: reminders for this invoice wait until this day.
            try db.tx {
                try db.exec("ALTER TABLE invoices ADD COLUMN remind_after INTEGER")
                try db.exec("PRAGMA user_version = 2")
            }
        }
        if version < 3 {
            // The customer's purchase order number: many accounts departments will not pay an invoice without it.
            try db.tx {
                try db.exec("ALTER TABLE invoices ADD COLUMN po_number TEXT NOT NULL DEFAULT ''")
                try db.exec("PRAGMA user_version = 3")
            }
        }
        if version < 4 {
            // Who a bank calls a payer, learned each time a person matches a deposit the name alone could not place.
            try db.tx {
                try db.exec("""
                CREATE TABLE payer_aliases(
                  id INTEGER PRIMARY KEY, key TEXT NOT NULL UNIQUE,
                  customer_id INTEGER NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
                  uses INTEGER NOT NULL DEFAULT 0, learned_at INTEGER NOT NULL);
                PRAGMA user_version = 4;
                """)
            }
        }
        if version < 5 {
            // Who changed what, and when. Rows are written in the same transaction as the change they describe,
            // so the log can never disagree with the books.
            try db.tx {
                try db.exec("""
                CREATE TABLE audit_log(
                  id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER NOT NULL, actor TEXT NOT NULL, action TEXT NOT NULL,
                  entity TEXT NOT NULL, entity_id INTEGER, label TEXT NOT NULL, summary TEXT NOT NULL,
                  before TEXT NOT NULL DEFAULT '', after TEXT NOT NULL DEFAULT '');
                CREATE INDEX audit_entity ON audit_log(entity, id);
                CREATE INDEX audit_at ON audit_log(at);
                PRAGMA user_version = 5;
                """)
            }
        }
        if version < 6 {
            // The business profile gains a tax number. Settings are one stored record, so it is written out again
            // in full: every database at this version holds the complete profile, whichever build last saved it.
            try db.tx {
                if let row = try db.one("SELECT value FROM settings WHERE key = 'settings'"),
                   let stored = try? JSONDecoder().decode(Settings.self, from: Data(row.text("value").utf8)) {
                    try storeSettings(stored)
                }
                try db.exec("PRAGMA user_version = 6")
            }
        }
        if version < 7 {
            // An issued invoice keeps the names and addresses it went out with. For those already issued, today's
            // are the best record there is, and what their customers would have seen until now.
            try db.tx {
                try db.exec("ALTER TABLE invoices ADD COLUMN parties TEXT")
                let s = settings
                for row in try db.query("SELECT id, customer_id FROM invoices WHERE status != 'draft'") {
                    try storeParties(row.int("id"), Parties(try customer(row.int("customer_id")), s))
                }
                try db.exec("PRAGMA user_version = 7")
            }
        }
        if version < 8 {
            // A retainer is often covered by one standing purchase order, quoted on every invoice.
            try db.tx {
                try db.exec("ALTER TABLE schedules ADD COLUMN po_number TEXT NOT NULL DEFAULT ''")
                try db.exec("PRAGMA user_version = 8")
            }
        }
        if version < 9 {
            // Every deposit still to be placed is held against the payments of the same amount around the same day.
            try db.tx {
                try db.exec("CREATE INDEX IF NOT EXISTS payments_amount ON payments(amount, day)")
                try db.exec("PRAGMA user_version = 9")
            }
        }
    }

    /// The newest schema this build knows. A database is brought up to it when it is opened.
    public static let schemaVersion: Int64 = 9

    private func createSchema() throws {
        try db.tx {
            try db.exec("""
            CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE customers(
              id INTEGER PRIMARY KEY, name TEXT NOT NULL, email TEXT NOT NULL, address TEXT NOT NULL,
              currency TEXT NOT NULL, terms_days INTEGER NOT NULL, notes TEXT NOT NULL,
              archived INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL);
            CREATE TABLE invoices(
              id INTEGER PRIMARY KEY, number TEXT UNIQUE, customer_id INTEGER NOT NULL REFERENCES customers(id),
              status TEXT NOT NULL, currency TEXT NOT NULL, issue_day INTEGER NOT NULL, due_day INTEGER NOT NULL,
              discount_kind TEXT NOT NULL, discount_value INTEGER NOT NULL, notes TEXT NOT NULL,
              token TEXT NOT NULL UNIQUE, sent_at INTEGER, viewed_at INTEGER, paid_at INTEGER, paid_day INTEGER,
              voided_at INTEGER, created_at INTEGER NOT NULL, schedule_id INTEGER,
              subtotal INTEGER NOT NULL, discount INTEGER NOT NULL, tax INTEGER NOT NULL, total INTEGER NOT NULL,
              paid INTEGER NOT NULL DEFAULT 0);
            CREATE INDEX invoices_customer ON invoices(customer_id);
            CREATE INDEX invoices_status ON invoices(status, due_day);
            CREATE TABLE invoice_lines(
              id INTEGER PRIMARY KEY, invoice_id INTEGER NOT NULL REFERENCES invoices(id) ON DELETE CASCADE,
              position INTEGER NOT NULL, description TEXT NOT NULL, qty_milli INTEGER NOT NULL,
              unit_minor INTEGER NOT NULL, tax_bp INTEGER NOT NULL, amount INTEGER NOT NULL);
            CREATE INDEX lines_invoice ON invoice_lines(invoice_id, position);
            CREATE TABLE payments(
              id INTEGER PRIMARY KEY, invoice_id INTEGER NOT NULL REFERENCES invoices(id), amount INTEGER NOT NULL,
              day INTEGER NOT NULL, method TEXT NOT NULL, reference TEXT NOT NULL, bank_line_id INTEGER,
              created_at INTEGER NOT NULL);
            CREATE INDEX payments_invoice ON payments(invoice_id);
            CREATE INDEX payments_bank ON payments(bank_line_id);
            CREATE TABLE events(
              id INTEGER PRIMARY KEY, invoice_id INTEGER NOT NULL, at INTEGER NOT NULL, kind TEXT NOT NULL,
              detail TEXT NOT NULL);
            CREATE INDEX events_invoice ON events(invoice_id);
            CREATE TABLE schedules(
              id INTEGER PRIMARY KEY, customer_id INTEGER NOT NULL REFERENCES customers(id), name TEXT NOT NULL,
              interval TEXT NOT NULL, anchor INTEGER NOT NULL, next_day INTEGER NOT NULL, end_day INTEGER,
              terms_days INTEGER NOT NULL, auto_send INTEGER NOT NULL, lines TEXT NOT NULL,
              discount_kind TEXT NOT NULL, discount_value INTEGER NOT NULL, notes TEXT NOT NULL,
              active INTEGER NOT NULL, generated INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL);
            CREATE TABLE reminder_rules(
              id INTEGER PRIMARY KEY, offset_days INTEGER NOT NULL, subject TEXT NOT NULL, body TEXT NOT NULL,
              active INTEGER NOT NULL);
            CREATE TABLE reminders_sent(
              invoice_id INTEGER NOT NULL, rule_id INTEGER NOT NULL, at INTEGER NOT NULL, outcome TEXT NOT NULL,
              attempts INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(invoice_id, rule_id));
            CREATE TABLE outbox(
              id INTEGER PRIMARY KEY, at INTEGER NOT NULL, recipient TEXT NOT NULL, subject TEXT NOT NULL,
              body TEXT NOT NULL, kind TEXT NOT NULL, invoice_id INTEGER NOT NULL, status TEXT NOT NULL,
              error TEXT NOT NULL);
            CREATE TABLE bank_imports(
              id INTEGER PRIMARY KEY, name TEXT NOT NULL, at INTEGER NOT NULL, added INTEGER NOT NULL,
              duplicates INTEGER NOT NULL);
            CREATE TABLE bank_lines(
              id INTEGER PRIMARY KEY, import_id INTEGER NOT NULL, day INTEGER NOT NULL, amount INTEGER NOT NULL,
              currency TEXT NOT NULL, description TEXT NOT NULL, fingerprint TEXT NOT NULL UNIQUE,
              ignored INTEGER NOT NULL DEFAULT 0);
            """)
            for rule in Ledger.defaultRules {
                try db.run("INSERT INTO reminder_rules(offset_days, subject, body, active) VALUES(?,?,?,1)",
                           [.int(rule.offsetDays), .text(rule.subject), .text(rule.body)])
            }
            try db.exec("PRAGMA user_version = 1")
        }
    }

    static let defaultRules: [ReminderRuleInput] = [
        .init(offsetDays: -3, subject: "Invoice {{invoice.number}} is due on {{due_date}}",
              body: "Hi {{customer.name}},\n\nA quick note that invoice {{invoice.number}} for {{amount_due}} is due on {{due_date}}.\n\nView it here: {{link}}\n\nThank you,\n{{business.name}}"),
        .init(offsetDays: 1, subject: "Invoice {{invoice.number}} is now overdue",
              body: "Hi {{customer.name}},\n\nInvoice {{invoice.number}} for {{amount_due}} was due on {{due_date}} and has not been paid yet.\n\nView it here: {{link}}\n\nIf you have already paid, thank you, and please ignore this note.\n\n{{business.name}}"),
        .init(offsetDays: 7, subject: "Reminder: invoice {{invoice.number}} is {{days_overdue}} days overdue",
              body: "Hi {{customer.name}},\n\nInvoice {{invoice.number}} is now {{days_overdue}} days overdue. The amount outstanding is {{amount_due}}.\n\nView it here: {{link}}\n\nPlease let us know if there is a problem with this invoice.\n\n{{business.name}}"),
        .init(offsetDays: 21, subject: "Final reminder: invoice {{invoice.number}}",
              body: "Hi {{customer.name}},\n\nThis is a final reminder that invoice {{invoice.number}} for {{amount_due}} is {{days_overdue}} days overdue.\n\nView it here: {{link}}\n\nPlease arrange payment or reply to this email today.\n\n{{business.name}}"),
    ]

    // MARK: Settings

    public var settings: Settings {
        locked {
            if let s = cachedSettings { return s }
            var s = Settings()
            if let row = try? db.one("SELECT value FROM settings WHERE key = 'settings'"),
               let decoded = try? JSONDecoder().decode(Settings.self, from: Data(row.text("value").utf8)) {
                s = decoded
            }
            cachedSettings = s
            return s
        }
    }

    @discardableResult
    public func updateSettings(_ new: Settings) throws -> Settings {
        var s = new
        s.businessName = s.businessName.trimmingCharacters(in: .whitespacesAndNewlines)
        s.businessAddress = s.businessAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        s.businessEmail = s.businessEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        s.taxNumber = s.taxNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        s.paymentInstructions = s.paymentInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        s.numberPrefix = s.numberPrefix.trimmingCharacters(in: .whitespaces)
        s.baseUrl = s.baseUrl.trimmingCharacters(in: .whitespaces)
        while s.baseUrl.hasSuffix("/") { s.baseUrl.removeLast() }
        guard !s.businessName.isEmpty, s.businessName.count <= 120 else {
            throw RemitError.invalid("business name is required (120 characters at most)")
        }
        guard !s.businessName.contains(where: \.isNewline) else { throw RemitError.invalid("business name must be one line") }
        guard s.businessAddress.count <= 500 else { throw RemitError.invalid("business address can be 500 characters at most") }
        guard s.taxNumber.count <= 40, !s.taxNumber.contains(where: \.isNewline) else {
            throw RemitError.invalid("tax number is one line of 40 characters at most")
        }
        guard s.paymentInstructions.count <= 1000 else { throw RemitError.invalid("payment instructions can be 1,000 characters at most") }
        guard Money.isCurrency(s.currency) else { throw RemitError.invalid("currency must be a three-letter code like USD") }
        guard TimeZone(identifier: s.timezone) != nil else { throw RemitError.invalid("“\(s.timezone)” is not a time zone") }
        guard s.numberPrefix.count <= 12, !s.numberPrefix.contains(where: { $0.isWhitespace }) else {
            throw RemitError.invalid("number prefix must be at most 12 characters with no spaces")
        }
        guard s.defaultTermsDays >= 0, s.defaultTermsDays <= 365 else { throw RemitError.invalid("payment terms must be 0 to 365 days") }
        guard s.remindFromHour >= 0, s.remindFromHour <= 23 else { throw RemitError.invalid("reminders can start at any hour from 0 to 23") }
        guard s.dailyBackupsKept >= 0, s.dailyBackupsKept <= 365 else { throw RemitError.invalid("between 0 and 365 daily backups can be kept") }
        guard s.defaultTaxBp >= 0, s.defaultTaxBp <= 10_000 else { throw RemitError.invalid("tax rate must be between 0% and 100%") }
        guard s.businessEmail.isEmpty || Ledger.isEmail(s.businessEmail) else { throw RemitError.invalid("business email is not an email address") }
        guard s.baseUrl.hasPrefix("http://") || s.baseUrl.hasPrefix("https://") else {
            throw RemitError.invalid("public address must start with http:// or https://")
        }
        // Every emailed link is this with "/i/…" added, so anything that would swallow the rest of the address is refused.
        guard s.baseUrl.count <= 200, !s.baseUrl.contains(where: { $0.isWhitespace || "?#@<>\"\\".contains($0) }),
              let host = URLComponents(string: s.baseUrl)?.host, !host.isEmpty else {
            throw RemitError.invalid("public address must be a plain address like https://billing.example.com, with nothing after a ? or #")
        }
        return try write {
            let current = settings
            // The counter only moves forward past numbers already given out, or two invoices would collide.
            if s.nextNumber != current.nextNumber || s.numberPrefix != current.numberPrefix {
                guard s.nextNumber >= 1, s.nextNumber <= 9_999_999_999 else { throw RemitError.invalid("next number must be 1 or more") }
                let candidate = Ledger.formatNumber(prefix: s.numberPrefix, n: s.nextNumber)
                if try db.scalar("SELECT COUNT(*) FROM invoices WHERE number = ?", [.text(candidate)]) > 0 {
                    throw RemitError.conflict("\(candidate) has already been used")
                }
            }
            try storeSettings(s)
            let changes = Ledger.changes(from: current, to: s)
            if !changes.isEmpty {
                try audit("settings.changed", label: "Settings", "Changed " + Ledger.list(changes.map(\.field)),
                          before: changes.map { "\($0.field): \($0.before)" }.joined(separator: "\n"),
                          after: changes.map { "\($0.field): \($0.after)" }.joined(separator: "\n"))
            }
            return s
        }
    }

    public var profile: BusinessProfile { BusinessProfile(settings) }

    /// Saves the business profile through the same checks as every other setting, in one transaction.
    @discardableResult
    public func updateProfile(_ profile: BusinessProfile) throws -> BusinessProfile {
        try write { BusinessProfile(try updateSettings(profile.applied(to: settings))) }
    }

    static func formatNumber(prefix: String, n: Int64) -> String {
        let digits = String(n)
        return prefix + String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }

    static func isEmail(_ s: String) -> Bool {
        guard s.count <= 254, !s.contains(where: { $0.isWhitespace || $0.unicodeScalars.contains { $0.value < 32 || $0.value == 127 } || $0 == "," || $0 == ";" || $0 == "<" || $0 == ">" }) else { return false }
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { !$0.isEmpty }
    }

    static func token() -> String {
        let alphabet = Array("abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<24).map { _ in alphabet[Int(rng.next(upperBound: UInt64(alphabet.count)))] })
    }

    // MARK: Customers

    private func customer(from r: Row) -> Customer {
        Customer(id: r.int("id"), name: r.text("name"), email: r.text("email"), address: r.text("address"),
                 currency: r.text("currency"), termsDays: r.int("terms_days"), notes: r.text("notes"),
                 archived: r.bool("archived"), createdAt: r.int("created_at"))
    }

    private struct CleanCustomer { var name, email, address, currency, notes: String; var terms: Int64 }

    private func clean(_ input: CustomerInput, existing: Customer? = nil) throws -> CleanCustomer {
        let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200 else { throw RemitError.invalid("customer name is required (200 characters at most)") }
        // The name goes into email subjects, where a line break would end the header.
        guard !name.contains(where: \.isNewline) else { throw RemitError.invalid("customer name must be one line") }
        let email = (input.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.isEmpty || Ledger.isEmail(email) else { throw RemitError.invalid("“\(email)” is not an email address") }
        let currency = (input.currency ?? existing?.currency ?? settings.currency).uppercased()
        guard Money.isCurrency(currency) else { throw RemitError.invalid("currency must be a three-letter code like USD") }
        let terms = input.termsDays ?? existing?.termsDays ?? settings.defaultTermsDays
        guard terms >= 0, terms <= 365 else { throw RemitError.invalid("payment terms must be 0 to 365 days") }
        let address = (input.address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = (input.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.count <= 500 else { throw RemitError.invalid("address can be 500 characters at most") }
        guard notes.count <= 2000 else { throw RemitError.invalid("notes can be 2,000 characters at most") }
        return CleanCustomer(name: name, email: email, address: address, currency: currency, notes: notes, terms: terms)
    }

    @discardableResult
    public func createCustomer(_ input: CustomerInput) throws -> Customer {
        let c = try clean(input)
        return try write {
            let id = try db.run(
                "INSERT INTO customers(name, email, address, currency, terms_days, notes, created_at) VALUES(?,?,?,?,?,?,?)",
                [.text(c.name), .text(c.email), .text(c.address), .text(c.currency), .int(c.terms), .text(c.notes), .int(now)])
            try audit("customer.created", id: id, label: c.name, "Customer added, billed in \(c.currency) on \(c.terms)-day terms")
            return try customer(id)
        }
    }

    /// Adds a customer for each row of a spreadsheet saved as CSV. Only a name column is needed. A name already in the books
    /// is left as it is, so the same file can be imported again once the rows it complained about are put right.
    @discardableResult
    public func importCustomers(csv: String) throws -> CustomerImport {
        let rows = CSV.parse(csv)
        guard let header = rows.first?.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }), rows.count > 1 else {
            throw RemitError.invalid("the file needs a row of column names and at least one customer")
        }
        guard rows.count <= 5001 else { throw RemitError.invalid("a file can hold 5,000 customers at most") }
        guard let nameAt = Ledger.column(header, ["name", "customer", "company", "client"], not: "mail") else {
            throw RemitError.invalid("no column is called “name”; the columns are: " + header.prefix(12).joined(separator: ", "))
        }
        let at = ["email": Ledger.column(header, ["email", "e-mail", "mail"]), "address": Ledger.column(header, ["address"], not: "mail"),
                  "currency": Ledger.column(header, ["currency"]), "terms": Ledger.column(header, ["terms"]), "notes": Ledger.column(header, ["notes", "note"])]
        return try write {
            var result = CustomerImport()
            var known = Set(try db.query("SELECT name FROM customers").map { $0.text("name").lowercased() })
            for (n, row) in rows.enumerated().dropFirst() {
                let cell = { (i: Int?) -> String? in
                    guard let i, i < row.count else { return nil }
                    var value = row[i].trimmingCharacters(in: .whitespacesAndNewlines)
                    // The quote an export puts before =, +, - or @ is for the spreadsheet, not part of the text.
                    if value.hasPrefix("'"), let next = value.dropFirst().first, "=+-@".contains(next) { value.removeFirst() }
                    return value.isEmpty ? nil : value
                }
                if row.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { continue }
                do {
                    guard let name = cell(nameAt) else { throw RemitError.invalid("the name is empty") }
                    guard !known.contains(name.lowercased()) else { result.existing += 1; continue }
                    var terms: Int64?
                    if let raw = cell(at["terms"]!) {
                        // "30", "30 days" and "Net 30" all mean thirty days.
                        let words = raw.split(whereSeparator: { !$0.isNumber })
                        guard words.count == 1, let days = Int64(words[0]), !raw.contains("-") else { throw RemitError.invalid("“\(raw)” is not a number of days") }
                        terms = days
                    }
                    try createCustomer(.init(name: name, email: cell(at["email"]!), address: cell(at["address"]!), currency: cell(at["currency"]!), termsDays: terms, notes: cell(at["notes"]!)))
                    known.insert(name.lowercased())
                    result.added += 1
                } catch let e as RemitError {
                    result.errors.append("Row \(n + 1): \(e.message)")
                }
            }
            if result.added == 0, result.existing == 0 { throw RemitError.invalid("no customer could be read. " + result.errors.prefix(3).joined(separator: "; ")) }
            return result
        }
    }

    @discardableResult
    public func updateCustomer(_ id: Int64, _ input: CustomerInput) throws -> Customer {
        try write {
            let existing = try customer(id)
            let c = try clean(input, existing: existing)
            if existing.currency != c.currency,
               try db.scalar("SELECT COUNT(*) FROM invoices WHERE customer_id = ?", [.int(id)]) > 0 {
                throw RemitError.conflict("\(existing.name) already has invoices in \(existing.currency); the currency cannot change")
            }
            // A schedule's prices are whole minor units of this currency: 125000 is $1,250.00 but ¥125,000.
            if existing.currency != c.currency,
               try db.scalar("SELECT COUNT(*) FROM schedules WHERE customer_id = ?", [.int(id)]) > 0 {
                throw RemitError.conflict("\(existing.name) has a recurring schedule priced in \(existing.currency); delete it before changing the currency")
            }
            try db.run("UPDATE customers SET name=?, email=?, address=?, currency=?, terms_days=?, notes=? WHERE id=?",
                       [.text(c.name), .text(c.email), .text(c.address), .text(c.currency), .int(c.terms), .text(c.notes), .int(id)])
            // What could not reach the old address is due again at the new one: the latest message, not each that failed.
            if existing.email != c.email, !c.email.isEmpty {
                try db.run("DELETE FROM reminders_sent WHERE outcome = 'failed' AND invoice_id IN (SELECT id FROM invoices WHERE customer_id = ? AND status = 'open')", [.int(id)])
            }
            let changes: [Change] = [
                Ledger.change("name", existing.name, c.name), Ledger.change("email", existing.email, c.email),
                Ledger.change("address", existing.address, c.address), Ledger.change("currency", existing.currency, c.currency),
                Ledger.change("payment terms", "\(existing.termsDays) days", "\(c.terms) days"), Ledger.change("notes", existing.notes, c.notes),
            ].compactMap { $0 }
            if !changes.isEmpty {
                try audit("customer.edited", id: id, label: c.name, "Changed " + Ledger.list(changes.map(\.field)),
                          before: changes.map { "\($0.field): \($0.before)" }.joined(separator: "\n"),
                          after: changes.map { "\($0.field): \($0.after)" }.joined(separator: "\n"))
            }
            return try customer(id)
        }
    }

    public func customer(_ id: Int64) throws -> Customer {
        try locked {
            guard let row = try db.one("SELECT * FROM customers WHERE id = ?", [.int(id)]) else {
                throw RemitError.notFound("no customer with id \(id)")
            }
            return customer(from: row)
        }
    }

    /// Removes a customer who has no history, or archives one who does. Returns "deleted" or "archived".
    @discardableResult
    public func removeCustomer(_ id: Int64) throws -> String {
        try write {
            let c = try customer(id)
            let open = try db.scalar("SELECT COUNT(*) FROM invoices WHERE customer_id = ? AND status = 'open'", [.int(id)])
            guard open == 0 else { throw RemitError.conflict("\(c.name) has \(open) unpaid invoice\(open == 1 ? "" : "s"); settle or void them first") }
            let invoices = try db.scalar("SELECT COUNT(*) FROM invoices WHERE customer_id = ?", [.int(id)])
            let schedules = try db.scalar("SELECT COUNT(*) FROM schedules WHERE customer_id = ?", [.int(id)])
            if invoices == 0 && schedules == 0 {
                try db.run("DELETE FROM customers WHERE id = ?", [.int(id)])
                try audit("customer.deleted", id: id, label: c.name, "Customer deleted: they had no invoices")
                return "deleted"
            }
            try db.run("UPDATE customers SET archived = 1 WHERE id = ?", [.int(id)])
            try db.run("UPDATE schedules SET active = 0 WHERE customer_id = ?", [.int(id)])
            if !c.archived {
                try audit("customer.archived", id: id, label: c.name, "Customer archived and their recurring schedules stopped",
                          before: "active", after: "archived")
            }
            return "archived"
        }
    }

    public func restoreCustomer(_ id: Int64) throws -> Customer {
        try write {
            let c = try customer(id)
            try db.run("UPDATE customers SET archived = 0 WHERE id = ?", [.int(id)])
            if c.archived { try audit("customer.restored", id: id, label: c.name, "Customer restored", before: "archived", after: "active") }
            return try customer(id)
        }
    }

    public func customers(includeArchived: Bool = false) throws -> [CustomerSummary] {
        try locked {
            let today = self.today
            let rows = try db.query("SELECT * FROM customers \(includeArchived ? "" : "WHERE archived = 0") ORDER BY name COLLATE NOCASE")
            var stats: [Int64: (out: Int64, over: Int64, paid: Int64, open: Int64, count: Int64, late: Int64, lateN: Int64)] = [:]
            for r in try db.query("SELECT customer_id, status, total, paid, due_day, paid_day FROM invoices WHERE status IN ('open','paid')") {
                var s = stats[r.int("customer_id")] ?? (0, 0, 0, 0, 0, 0, 0)
                s.count += 1
                s.paid += r.int("paid")
                if r.text("status") == "open" {
                    let balance = r.int("total") - r.int("paid")
                    s.out += balance
                    s.open += 1
                    if r.day("due_day") < today { s.over += balance }
                } else if let paidDay = r.optDay("paid_day") {
                    s.late += Int64(paidDay.n - r.day("due_day").n)
                    s.lateN += 1
                }
                stats[r.int("customer_id")] = s
            }
            return rows.map { r in
                let s = stats[r.int("id")] ?? (0, 0, 0, 0, 0, 0, 0)
                return CustomerSummary(customer: customer(from: r), outstanding: s.out, overdue: s.over, paid: s.paid,
                                       openCount: s.open, invoiceCount: s.count,
                                       averageDaysLate: s.lateN > 0 ? Ledger.roundedMean(s.late, s.lateN) : nil)
            }
        }
    }

    static func roundedMean(_ sum: Int64, _ n: Int64) -> Int64 {
        let q = (2 * sum.magnitude + UInt64(n)) / (2 * UInt64(n))
        return sum < 0 ? -Int64(q) : Int64(q)
    }

    // MARK: Events and mail

    func log(_ invoiceId: Int64, _ kind: String, _ detail: String) throws {
        try db.run("INSERT INTO events(invoice_id, at, kind, detail) VALUES(?,?,?,?)", [.int(invoiceId), .int(now), .text(kind), .text(detail)])
    }

    /// Sends one message and records it. A delivery failure is recorded, never thrown: the books stay as they are.
    @discardableResult
    func mail(to recipient: String, subject: String, body: String, kind: String, invoiceId: Int64) throws -> Bool {
        var error = ""
        if recipient.isEmpty {
            error = "the customer has no email address"
        } else {
            do { try mailer.deliver(to: recipient, subject: subject, body: body) } catch let e { error = "\(e)" }
        }
        try db.run("INSERT INTO outbox(at, recipient, subject, body, kind, invoice_id, status, error) VALUES(?,?,?,?,?,?,?,?)",
                   [.int(now), .text(recipient), .text(subject), .text(body), .text(kind), .int(invoiceId),
                    .text(error.isEmpty ? "sent" : "failed"), .text(error)])
        return error.isEmpty
    }

    public func outbox(limit: Int = 200) throws -> [OutboxMessage] {
        try locked {
            try db.query("SELECT o.*, i.number FROM outbox o LEFT JOIN invoices i ON i.id = o.invoice_id ORDER BY o.id DESC LIMIT ?", [.of(limit)]).map { r in
                OutboxMessage(id: r.int("id"), at: r.int("at"), recipient: r.text("recipient"), subject: r.text("subject"),
                              body: r.text("body"), kind: r.text("kind"), invoiceId: r.int("invoice_id"),
                              invoiceNumber: r.optText("number"), status: r.text("status"), error: r.text("error"))
            }
        }
    }

    public func activity(limit: Int = 30) throws -> [Event] {
        try locked {
            try db.query("""
                SELECT e.*, i.number, c.name AS customer_name FROM events e
                JOIN invoices i ON i.id = e.invoice_id JOIN customers c ON c.id = i.customer_id
                ORDER BY e.id DESC LIMIT ?
                """, [.of(limit)]).map(event)
        }
    }

    func event(from r: Row) -> Event {
        Event(id: r.int("id"), invoiceId: r.int("invoice_id"), invoiceNumber: r.optText("number"),
              customerName: r.text("customer_name"), at: r.int("at"), kind: r.text("kind"), detail: r.text("detail"))
    }
}

public enum Template {
    public static let fields = ["customer.name", "invoice.number", "invoice.total", "amount_due", "due_date",
                                "days_overdue", "link", "business.name", "po_number"]

    /// The names inside {{ }} that are not merge fields. A rule with one of these is refused when it is saved,
    /// so a typo never reaches a customer as literal braces.
    public static func unknownFields(in text: String) -> [String] {
        var unknown: [String] = []
        scan(text) { name in if !fields.contains(name), !unknown.contains(name) { unknown.append(name) } }
        return unknown
    }

    public static func render(_ text: String, _ values: [String: String]) -> String {
        var out = ""
        var rest = Substring(text)
        while let open = rest.range(of: "{{") {
            out += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].range(of: "}}") else { rest = rest[open.lowerBound...]; break }
            let name = rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            out += values[name] ?? String(rest[open.lowerBound..<close.upperBound])
            rest = rest[close.upperBound...]
        }
        return out + rest
    }

    private static func scan(_ text: String, _ visit: (String) -> Void) {
        var rest = Substring(text)
        while let open = rest.range(of: "{{") {
            guard let close = rest[open.upperBound...].range(of: "}}") else { visit("{{"); return }
            visit(rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces))
            rest = rest[close.upperBound...]
        }
    }
}

extension Day {
    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August",
                                 "September", "October", "November", "December"]
    /// "14 March 2026".
    public var long: String { let c = civil; return "\(c.day) \(Day.months[c.month - 1]) \(c.year)" }
}
