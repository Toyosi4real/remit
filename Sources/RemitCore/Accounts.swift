import Foundation

/// Someone who signs in: one business, with books of its own.
public struct Account: Equatable, Sendable {
    /// Random, so it says nothing about how many accounts there are or what the next one will be.
    public var id: String
    public var name: String
    public var email: String
    /// The sample business anyone may open. It has no password and cannot be changed or deleted.
    public var demo: Bool
    /// Whether its books are the ones at the top of the data folder: those from before there were accounts, or the first
    /// account's. The access key opens these and no others.
    public var first: Bool
    public var createdAt: Int64
}

/// Why a request about an account was turned down, and which field of the form it is about.
struct Refusal: Error, Equatable {
    var status: Int
    var message: String
    var field: String?
    var retryAfter: Int64?
    init(_ status: Int, _ message: String, field: String? = nil, retryAfter: Int64? = nil) {
        self.status = status; self.message = message; self.field = field; self.retryAfter = retryAfter
    }
}

/// Who can sign in, who is signed in, and whose books are whose.
///
/// Every account has a database file of its own, opened as its own `Ledger`. No query anywhere has to remember to ask for
/// one account's rows, because the rows of two accounts are never in the same file: a request is given the ledger of the
/// account that made it and has no way to name another. What is kept here, in `accounts.sqlite`, is only names, emails,
/// hashed passwords and the fingerprints of sessions.
public final class Accounts: @unchecked Sendable {
    public static let sessionSeconds: Int64 = 30 * 86_400
    private static let schemaVersion: Int64 = 1

    private let db: Database
    private let lock = NSRecursiveLock()
    private let directory: String?
    private let clock: Clock
    private let mailer: Mailer
    private let hasher: PasswordHasher
    private let throttle = Throttle()
    private let capacity: Int
    /// Where the server listens, so the links in new books point at it.
    private let address: (host: String, port: Int)?

    /// The books in use, by account. Read and written only while the lock is held.
    private var books: [String: Ledger] = [:]
    /// The books at the top of the data folder while no account has them.
    private var unclaimed: Ledger?
    private var unreadable: Set<String> = []

    /// Opens the list of accounts, in memory when there is no data folder. `open` then opens their books.
    public init(dataDirectory: String?, capacity: Int = .max, address: (host: String, port: Int)? = nil, clock: Clock = .system,
                mailer: Mailer = SimulatedMailer(), hasher: PasswordHasher = PasswordHasher()) throws {
        directory = dataDirectory
        self.capacity = capacity; self.address = address; self.clock = clock; self.mailer = mailer; self.hasher = hasher
        db = try Database(path: dataDirectory.map { $0 + "/accounts.sqlite" } ?? ":memory:")
        let version = try db.scalar("PRAGMA user_version")
        guard version <= Accounts.schemaVersion else {
            throw RemitError.conflict("the accounts here were last opened by a newer remit. Upgrade remit to open them.")
        }
        if version < 1 {
            try db.tx {
                try db.exec("""
                CREATE TABLE accounts(
                  id TEXT PRIMARY KEY, name TEXT NOT NULL, email TEXT, email_key TEXT UNIQUE, password TEXT,
                  first INTEGER NOT NULL DEFAULT 0, demo INTEGER NOT NULL DEFAULT 0, deleting INTEGER NOT NULL DEFAULT 0,
                  created_at INTEGER NOT NULL);
                CREATE UNIQUE INDEX accounts_first ON accounts(first) WHERE first = 1;
                CREATE UNIQUE INDEX accounts_demo ON accounts(demo) WHERE demo = 1;
                CREATE TABLE sessions(
                  token_hash TEXT PRIMARY KEY, account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
                  created_at INTEGER NOT NULL, renewed_at INTEGER NOT NULL, expires_at INTEGER NOT NULL);
                CREATE INDEX sessions_account ON sessions(account_id);
                PRAGMA user_version = 1;
                """)
            }
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private var now: Int64 { clock.now() }

    private func account(from r: Row) -> Account {
        Account(id: r.text("id"), name: r.text("name"), email: r.text("email"), demo: r.bool("demo"), first: r.bool("first"), createdAt: r.int("created_at"))
    }

    // MARK: Books

    /// The folder that holds one account's books and their backups.
    private func folder(_ account: Account) -> String? { directory.map { Accounts.folder(in: $0, account) } }
    private static func folder(in directory: String, _ a: Account) -> String { a.first ? directory : directory + "/accounts/" + a.id }

    /// Opens every account's books, which the automation needs whether or not anyone is signed in, and finishes any
    /// deletion that was cut short. Books that cannot be opened are reported and keep only their own account out.
    ///
    /// With `keyed`, the books the access key opens are made if they are not there yet. `report` is told what happened.
    public func open(keyed: Bool, demo: Bool, report: (String) -> Void = { _ in }) throws {
        try locked {
            for row in try db.query("SELECT * FROM accounts WHERE deleting = 1") { try finishDeleting(account(from: row)) }
            // A demo that is switched off is closed to those still in it.
            if !demo { try db.run("DELETE FROM sessions WHERE account_id IN (SELECT id FROM accounts WHERE demo = 1)") }
            let all = try db.query("SELECT * FROM accounts ORDER BY created_at, id").map(account).filter { demo || !$0.demo }
            var problem: Error?
            for a in all {
                do { books[a.id] = try openLedger(in: folder(a), report) } catch {
                    unreadable.insert(a.id)
                    problem = error
                    report("the books of one account cannot be opened (\(folder(a) ?? a.id)): \(error)")
                }
            }
            if let problem, books.isEmpty { throw problem }
            if try !firstIsTaken(), keyed || directory.map({ FileManager.default.fileExists(atPath: $0 + "/remit.sqlite") }) == true {
                unclaimed = try openLedger(in: directory, report)
            }
            if demo { try openDemo(report) }
        }
    }

    private func openLedger(in folder: String?, _ report: (String) -> Void = { _ in }) throws -> Ledger {
        var path = ":memory:"
        if let folder {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            path = folder + "/remit.sqlite"
            if let kept = try Ledger.backUpBeforeUpgrade(path: path, in: folder + "/backups", clock: clock) {
                report("these books were made by an older version; a copy from before the upgrade is in \(folder)/backups/\(kept)")
            }
        }
        let ledger = try Ledger(path: path, clock: clock, mailer: mailer)
        var s = ledger.settings
        if let address, let follow = s.addressToFollow(host: address.host, port: address.port) {
            s.baseUrl = follow
            try ledger.updateSettings(s)
        }
        return ledger
    }

    /// Uses books that are already open as the ones at the top of the data folder, for tests.
    func adopt(_ ledger: Ledger) { locked { unclaimed = ledger } }

    private func firstIsTaken() throws -> Bool { try db.scalar("SELECT COUNT(*) FROM accounts WHERE first = 1") > 0 }

    /// Whether there are books here that belong to no account yet.
    public var hasUnclaimedBooks: Bool { locked { unclaimed != nil } }
    public var isEmpty: Bool { locked { (try? db.scalar("SELECT COUNT(*) FROM accounts WHERE demo = 0")) == 0 } }

    /// The books of an account. They are missing only when their file could not be opened.
    func ledger(of account: Account) throws -> Ledger {
        guard let ledger = locked({ books[account.id] }) else {
            throw Refusal(503, "your books cannot be opened right now; ask whoever runs this server to look at its log")
        }
        return ledger
    }

    /// The books the server's access key opens: the first account's, or those no account has claimed.
    func ledgerForKey() throws -> Ledger {
        try locked {
            if let unclaimed { return unclaimed }
            if let row = try db.one("SELECT * FROM accounts WHERE first = 1") {
                guard !row.bool("deleting") else { throw Refusal(503, "these books are being deleted") }
                return try ledger(of: account(from: row))
            }
            let made = try openLedger(in: directory)
            unclaimed = made
            return made
        }
    }

    /// All the books that are open, each with the folder its backups go to. The automation takes them one at a time, so
    /// what goes wrong in one is not felt in the next.
    public func allBooks() -> [(ledger: Ledger, backups: String?)] {
        locked {
            var all = [(ledger: Ledger, backups: String?)]()
            if let unclaimed { all.append((unclaimed, directory.map { $0 + "/backups" })) }
            for a in (try? db.query("SELECT * FROM accounts WHERE deleting = 0 ORDER BY created_at, id").map(account)) ?? [] {
                if let ledger = books[a.id] { all.append((ledger, folder(a).map { $0 + "/backups" })) }
            }
            return all
        }
    }

    func backupFolder(of account: Account?) -> String? { account.map { folder($0) } ?? directory }

    /// Finds the one set of books an invoice link belongs to. The link is the only thing that decides: nobody has to be signed
    /// in, and being signed in makes no difference.
    func publicInvoice(token: String, opened: Bool) throws -> (detail: InvoiceDetail, settings: Settings) {
        for (ledger, _) in allBooks() where (try? ledger.answers(to: token)) == true {
            return (try ledger.publicInvoice(token: token, opened: opened), ledger.settings)
        }
        throw RemitError.notFound("this invoice link is not valid")
    }

    func health() -> Health {
        for (ledger, _) in allBooks() {
            let one = ledger.health()
            if !one.ok { return one }
        }
        if locked({ !unreadable.isEmpty }) { return Health(ok: false, problem: "some books could not be opened") }
        guard locked({ (try? db.scalar("SELECT COUNT(*) FROM accounts")) != nil }) else { return Health(ok: false, problem: "the database cannot be read") }
        return Health(ok: true, problem: nil)
    }

    // MARK: Signing up

    static func emailKey(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func cleanName(_ name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Refusal(400, "enter your name or the name of your business", field: "name") }
        guard name.count <= 120, !name.contains(where: \.isNewline) else { throw Refusal(400, "a name is one line of 120 characters at most", field: "name") }
        return name
    }

    private static func check(newPassword password: String, field: String = "password") throws {
        guard password.count >= PasswordHasher.minimumLength else {
            throw Refusal(400, "use at least \(PasswordHasher.minimumLength) characters", field: field)
        }
        guard password.count <= PasswordHasher.maximumLength else { throw Refusal(400, "use 1,000 characters at most", field: field) }
    }

    private func wait(_ rules: [Throttle.Rule]) throws {
        if let seconds = throttle.begin(rules, now: now) {
            throw Refusal(429, "too many attempts; try again in \(seconds) second\(seconds == 1 ? "" : "s")", retryAfter: seconds)
        }
    }

    /// Makes an account with books of its own, or hands it the books at the top of the data folder when `mayClaim` and nobody
    /// has them. `origin` is the address the person reached the server at; links in their emails start with it.
    func signUp(name: String, email: String, password: String, mayClaim: Bool, origin: String? = nil, from place: String = "") throws -> Account {
        let name = try Accounts.cleanName(name)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Ledger.isEmail(email) else { throw Refusal(400, "enter an email address, like you@example.com", field: "email") }
        try Accounts.check(newPassword: password)
        try wait([.init(key: "signup " + place, free: 10, longest: 60)])
        let key = Accounts.emailKey(email)
        let taken = Refusal(409, "there is already an account with this email; sign in instead", field: "email")
        guard try locked({ try db.scalar("SELECT COUNT(*) FROM accounts WHERE email_key = ?", [.text(key)]) }) == 0 else { throw taken }
        let hash = try hasher.hash(password)          // slow on purpose, so not while holding the lock

        return try locked {
            guard try db.scalar("SELECT COUNT(*) FROM accounts WHERE email_key = ?", [.text(key)]) == 0 else { throw taken }
            guard try db.scalar("SELECT COUNT(*) FROM accounts") < capacity else {
                throw Refusal(503, "this server has no room for another account; ask whoever runs it")
            }
            let made = Account(id: Secret.hex(16), name: name, email: email, demo: false, first: try mayClaim && !firstIsTaken(), createdAt: now)
            return try add(made, emailKey: key, password: hash) { ledger in
                // Books that already have an owner's name on them, or customers in them, are left exactly as they are.
                var s = ledger.settings
                guard s.businessName == Settings().businessName, try ledger.customers(includeArchived: true).isEmpty else { return }
                s.businessName = name
                _ = try ledger.acting(as: "console") { try ledger.updateSettings(s) }
                if let origin, origin != s.baseUrl {
                    s.baseUrl = origin
                    _ = try? ledger.updateSettings(s)
                }
            }
        }
    }

    /// Opens or makes the books, prepares them, and only then records the account, so no account is ever without books.
    private func add(_ a: Account, emailKey: String?, password: String?, prepare: (Ledger) throws -> Void) throws -> Account {
        let mine = a.first ? unclaimed : nil
        let ledger = try mine ?? openLedger(in: folder(a))
        do {
            try prepare(ledger)
            try db.run("INSERT INTO accounts(id, name, email, email_key, password, first, demo, created_at) VALUES(?,?,?,?,?,?,?,?)",
                       [.text(a.id), .text(a.name), .of(emailKey == nil ? nil : a.email), .of(emailKey), .of(password), .of(a.first), .of(a.demo), .int(a.createdAt)])
        } catch {
            if mine == nil {
                ledger.close()
                if !a.first, let folder = folder(a) { try? FileManager.default.removeItem(atPath: folder) }
            }
            throw error
        }
        if a.first { unclaimed = nil }
        books[a.id] = ledger
        return a
    }

    /// The sample business: made on the first start with `--demo` and kept, like any other account, after that.
    private func openDemo(_ report: (String) -> Void) throws {
        guard try db.scalar("SELECT COUNT(*) FROM accounts WHERE demo = 1") == 0 else { return }
        let a = Account(id: Secret.hex(16), name: "Demo", email: "", demo: true, first: false, createdAt: now)
        _ = try add(a, emailKey: nil, password: nil) { try Demo.seed($0) }
        report("demo account created")
    }

    // MARK: Signing in

    private func find(emailKey: String) throws -> Row? {
        try locked { try db.one("SELECT * FROM accounts WHERE email_key = ? AND deleting = 0", [.text(emailKey)]) }
    }

    /// Starts a session for the account with this email and password. An unknown email and a wrong password get the same
    /// answer after the same work.
    func signIn(email: String, password: String, from place: String = "", replacing old: String? = nil) throws -> (account: Account, token: String) {
        let key = String(Accounts.emailKey(email).prefix(254))
        guard !key.isEmpty else { throw Refusal(400, "enter your email address", field: "email") }
        guard !password.isEmpty else { throw Refusal(400, "enter your password", field: "password") }
        let here = key + " " + place
        var rules = [Throttle.Rule(key: "here " + here, free: 5, longest: 60), .init(key: "place " + place, free: 30, longest: 60)]
        // Guesses at one account from many places. Somewhere its owner has signed in before is not held up by them.
        if !throttle.isFamiliar(here) { rules.append(.init(key: "email " + key, free: 20, longest: 30)) }
        try wait(rules)
        let row = try find(emailKey: key)
        let stored = row?.optText("password")
        let right = password.count <= PasswordHasher.maximumLength && hasher.matches(password, stored: stored)
        let wrong = Refusal(401, "that email and password do not match an account", field: "password")
        guard right, let row, let stored else { throw wrong }
        throttle.succeeded(rules, clearing: "here " + here)
        throttle.remember(here)
        let keep = hasher.isOutdated(stored) ? (try? hasher.hash(password)) ?? stored : stored
        return try locked {
            // Only if it is still the password just checked: one changed in the meantime has ended every older session, and
            // must not be followed by another.
            try db.run("UPDATE accounts SET password = ? WHERE id = ? AND password = ?", [.text(keep), .text(row.text("id")), .text(stored)])
            guard db.changes == 1 else { throw wrong }
            return (account(from: row), try startSession(account(from: row), replacing: old))
        }
    }

    /// Opening the demo takes no password, so the only thing to slow down is a program that does it all day.
    func openDemo(from place: String) throws -> Account {
        let account = try demoAccount()
        try wait([.init(key: "demo " + place, free: 30, longest: 60)])
        return account
    }

    func demoAccount() throws -> Account {
        guard let row = try locked({ try db.one("SELECT * FROM accounts WHERE demo = 1") }), locked({ books[row.text("id")] }) != nil else {
            throw RemitError.notFound("this server has no demo")
        }
        return account(from: row)
    }

    // MARK: Sessions

    /// Starts a session and returns its token, which is given to the browser and kept nowhere else. `replacing` is the
    /// token the browser had before, which stops working.
    func startSession(_ account: Account, replacing old: String? = nil) throws -> String {
        let token = Secret.hex(32)
        try locked {
            try db.tx {
                try db.run("DELETE FROM sessions WHERE expires_at <= ?", [.int(now)])
                if let old { try db.run("DELETE FROM sessions WHERE token_hash = ?", [.text(Secret.fingerprint(old))]) }
                try db.run("INSERT INTO sessions(token_hash, account_id, created_at, renewed_at, expires_at) SELECT ?, id, ?, ?, ? FROM accounts WHERE id = ? AND deleting = 0",
                           [.text(Secret.fingerprint(token)), .int(now), .int(now), .int(now + Accounts.sessionSeconds), .text(account.id)])
            }
        }
        return token
    }

    /// Who a token belongs to, or nil when it is unknown, ended or expired. A session in use is extended once a day, and
    /// `renewed` says that the browser's copy should be too.
    func session(_ token: String) throws -> (account: Account, renewed: Bool)? {
        guard token.utf8.count == 64 else { return nil }
        let mark = SQLValue.text(Secret.fingerprint(token))
        return try locked {
            guard let row = try db.one("""
                SELECT a.*, s.renewed_at FROM sessions s JOIN accounts a ON a.id = s.account_id
                WHERE s.token_hash = ? AND s.expires_at > ? AND a.deleting = 0
                """, [mark, .int(now)]) else { return nil }
            let due = now - row.int("renewed_at") >= 86_400
            if due { try db.run("UPDATE sessions SET renewed_at = ?, expires_at = ? WHERE token_hash = ?", [.int(now), .int(now + Accounts.sessionSeconds), mark]) }
            return (account(from: row), due)
        }
    }

    func endSession(_ token: String) throws {
        try locked { _ = try db.run("DELETE FROM sessions WHERE token_hash = ?", [.text(Secret.fingerprint(token))]) }
    }

    func endAllSessions(_ account: Account) throws {
        try own(account)
        try locked { _ = try db.run("DELETE FROM sessions WHERE account_id = ?", [.text(account.id)]) }
    }

    func sessionCount(_ account: Account) throws -> Int64 {
        try locked { try db.scalar("SELECT COUNT(*) FROM sessions WHERE account_id = ? AND expires_at > ?", [.text(account.id), .int(now)]) }
    }

    // MARK: Changing and deleting an account

    private func own(_ account: Account) throws {
        guard !account.demo else { throw Refusal(403, "the demo account is shared, so it cannot be changed") }
    }

    func rename(_ account: Account, to name: String) throws -> Account {
        try own(account)
        var renamed = account
        renamed.name = try Accounts.cleanName(name)
        try locked { _ = try db.run("UPDATE accounts SET name = ? WHERE id = ?", [.text(renamed.name), .text(account.id)]) }
        return renamed
    }

    /// Asks for the password again before something that someone at a borrowed computer should not be able to do.
    private func confirm(_ account: Account, password: String, field: String) throws -> String {
        try own(account)
        guard !password.isEmpty else { throw Refusal(400, "enter your password", field: field) }
        let rules = [Throttle.Rule(key: "confirm " + account.id, free: 5, longest: 60)]
        try wait(rules)
        let stored = try locked { try db.one("SELECT password FROM accounts WHERE id = ? AND deleting = 0", [.text(account.id)]) }?.optText("password")
        guard password.count <= PasswordHasher.maximumLength, hasher.matches(password, stored: stored), let stored else {
            throw Refusal(400, "that is not your password", field: field)
        }
        throttle.succeeded(rules, clearing: rules[0].key)
        return stored
    }

    /// Changes the password and ends every session, this one included; the caller starts a new one for whoever asked.
    func changePassword(_ account: Account, current: String, new: String) throws {
        try own(account)
        try Accounts.check(newPassword: new, field: "new")
        let stored = try confirm(account, password: current, field: "current")
        let hash = try hasher.hash(new)
        try locked {
            try db.tx {
                try db.run("UPDATE accounts SET password = ? WHERE id = ? AND password = ?", [.text(hash), .text(account.id), .text(stored)])
                guard db.changes == 1 else { throw Refusal(409, "the password was changed somewhere else a moment ago; sign in again") }
                try db.run("DELETE FROM sessions WHERE account_id = ?", [.text(account.id)])
            }
        }
    }

    /// Deletes the account, its books and their backups. It is marked first, so it is gone at once for everyone, and a
    /// deletion cut short by a crash is finished at the next start.
    func delete(_ account: Account, password: String) throws {
        _ = try confirm(account, password: password, field: "password")
        let ledger = try locked {
            try db.tx {
                try db.run("UPDATE accounts SET deleting = 1, name = '', email = NULL, email_key = NULL, password = NULL WHERE id = ?", [.text(account.id)])
                try db.run("DELETE FROM sessions WHERE account_id = ?", [.text(account.id)])
            }
            return books.removeValue(forKey: account.id)
        }
        ledger?.close()          // waits for whatever is still using them
        do { try locked { try finishDeleting(account) } } catch {
            FileHandle.standardError.write(Data("remit: a deleted account's files could not all be removed; the next start tries again: \(error)\n".utf8))
        }
    }

    private func finishDeleting(_ account: Account) throws {
        let files = FileManager.default
        if let folder = folder(account) {
            if account.first {
                // This folder is the whole server's, so only what belongs to these books goes.
                for copy in Ledger.backups(in: folder + "/backups") { try files.removeItem(atPath: folder + "/backups/" + copy.name) }
                for suffix in ["", "-wal", "-shm"] where files.fileExists(atPath: folder + "/remit.sqlite" + suffix) {
                    try files.removeItem(atPath: folder + "/remit.sqlite" + suffix)
                }
            } else if files.fileExists(atPath: folder) {
                try files.removeItem(atPath: folder)
            }
        }
        try db.run("DELETE FROM accounts WHERE id = ?", [.text(account.id)])
    }

    // MARK: For the operator

    private func named(_ email: String) throws -> Account {
        guard let row = try find(emailKey: Accounts.emailKey(email)) else { throw RemitError.notFound("no account has the email \(email)") }
        return account(from: row)
    }

    /// Sets a new password from the command line and signs the account out everywhere. Safe while a server is running, which
    /// looks sessions and passwords up each time.
    public func resetPassword(email: String, to password: String) throws {
        let account = try named(email)
        do { try Accounts.check(newPassword: password) } catch let e as Refusal { throw RemitError.invalid(e.message) }
        let hash = try hasher.hash(password)
        try locked {
            try db.tx {
                try db.run("UPDATE accounts SET password = ? WHERE id = ?", [.text(hash), .text(account.id)])
                try db.run("DELETE FROM sessions WHERE account_id = ?", [.text(account.id)])
            }
        }
    }

    /// The folder of the account with this email, for the command line.
    public func booksFolder(email: String) throws -> String {
        guard let folder = folder(try named(email)) else { throw RemitError.conflict("these accounts are only in memory") }
        return folder
    }

    /// How many accounts keep their books somewhere other than the top of the data folder.
    public func othersCount() throws -> Int64 { try locked { try db.scalar("SELECT COUNT(*) FROM accounts WHERE first = 0 AND demo = 0 AND deleting = 0") } }

    /// Copies everything, the accounts and all their books, to a new folder that a server can be started on. Nobody is signed
    /// in in the copy. Returns how many sets of books were copied.
    public func copyEverything(to target: String) throws -> Int {
        guard let directory else { throw RemitError.conflict("these accounts are only in memory") }
        let files = FileManager.default
        guard !files.fileExists(atPath: target) else { throw RemitError.conflict("\(target) already exists") }
        try files.createDirectory(atPath: target, withIntermediateDirectories: true)
        // The list goes first: an account made while this runs is then left out whole, not copied without its books.
        try locked { try db.copy(to: target + "/accounts.sqlite") }
        let copy = try Database(path: target + "/accounts.sqlite")
        try copy.run("DELETE FROM sessions")
        var sources = [(directory, target)]
        for row in try copy.query("SELECT * FROM accounts WHERE deleting = 0 AND first = 0") {
            let a = account(from: row)
            sources.append((Accounts.folder(in: directory, a), Accounts.folder(in: target, a)))
        }
        var copied = 0
        for (from, to) in sources where files.fileExists(atPath: from + "/remit.sqlite") {
            try files.createDirectory(atPath: to, withIntermediateDirectories: true)
            try Ledger.backup(from: from + "/remit.sqlite", to: to + "/remit.sqlite", clock: clock)
            copied += 1
        }
        return copied
    }
}
