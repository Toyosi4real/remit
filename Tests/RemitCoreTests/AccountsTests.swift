import Foundation
import Testing
@testable import RemitCore

/// A browser: it keeps the cookie it is given and sends it back.
private final class Browser {
    let site: Site
    var token: String?
    var headers: [String: String] = ["host": "127.0.0.1:7900", "origin": "http://127.0.0.1:7900"]
    var peer = "10.0.0.1"
    var lastCookie: String?
    init(_ site: Site) { self.site = site }

    @discardableResult
    func send(_ method: String, _ path: String, _ body: [String: Any]? = nil, query: [String: String] = [:], extra: [String: String] = [:]) -> HTTPResponse {
        var h = headers.merging(extra) { _, b in b }
        if let token { h["cookie"] = "theme=dark; remit_session=\(token)" }
        let data = body.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let r = site.handle(HTTPRequest(method: method, path: path, query: query, headers: h, body: data, peer: peer))!
        lastCookie = r.headers["Set-Cookie"]
        if let set = lastCookie {
            let value = set.split(separator: ";")[0].dropFirst("remit_session=".count)
            token = value.isEmpty ? nil : String(value)
        }
        return r
    }
    @discardableResult
    func signUp(_ email: String, _ password: String = "correct horse", name: String = "Acme") -> HTTPResponse {
        send("POST", "/api/signup", ["name": name, "email": email, "password": password])
    }
    @discardableResult
    func signIn(_ email: String, _ password: String = "correct horse") -> HTTPResponse { send("POST", "/api/signin", ["email": email, "password": password]) }
    var who: String? { (object(send("GET", "/api/meta"))["account"] as? [String: Any])?["email"] as? String }
}

private func object(_ r: HTTPResponse) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:] }
private func array(_ r: HTTPResponse) -> [[String: Any]] { (try? JSONSerialization.jsonObject(with: r.body)) as? [[String: Any]] ?? [] }

/// A server with a clock the test controls.
private struct Town {
    let accounts: Accounts
    let site: Site
    let box = Box()
    let mailer = TestMailer()
    init(folder: String? = nil, key: String? = nil, demo: Bool = false, capacity: Int = .max, today: String = "2027-01-02", host: String = "127.0.0.1") throws {
        let box = self.box
        box.now = Int64(day(today).n) * 86_400 + 43_200
        accounts = try Accounts(dataDirectory: folder, capacity: capacity, clock: Clock { box.now }, mailer: mailer, hasher: quickHasher)
        try accounts.open(keyed: key != nil, demo: demo)
        site = Site(accounts: accounts, key: key, server: ServerInfo(host: host))
    }
    func browser() -> Browser { Browser(site) }
}

private func names(_ folder: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? ["unreadable"] }

private func folder(_ body: (String) throws -> Void) throws {
    let dir = try scratchFolder()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    try body(dir)
}

@Suite struct AccountTests {
    @Test func oldRoundsAreRaisedAtTheNextSignIn() throws {
        try folder { dir in
            let weak = try Accounts(dataDirectory: dir, hasher: PasswordHasher(testingRounds: 1))
            _ = try weak.signUp(name: "Ana", email: "ana@example.com", password: "correct horse", mayClaim: false)
            let read = { try Database(path: dir + "/accounts.sqlite").one("SELECT password FROM accounts")!.text("password") }
            #expect(try read().hasPrefix("pbkdf2-sha256$1$"))
            let strong = try Accounts(dataDirectory: dir, hasher: quickHasher)
            _ = try strong.signIn(email: "ana@example.com", password: "correct horse")
            #expect(try read().hasPrefix("pbkdf2-sha256$2$"))
            _ = try strong.signIn(email: "ana@example.com", password: "correct horse")
        }
    }

    @Test func signingUpSignsYouInAndSigningOutEndsIt() throws {
        let b = try Town().browser()
        #expect(b.send("GET", "/api/invoices").status == 401 && b.who == nil)
        let made = b.signUp(" Ana@Example.com ", name: "Ana's Bakery")
        #expect(made.status == 201 && b.who == "Ana@Example.com")
        #expect(object(b.send("GET", "/api/overview"))["business"] as? String == "Ana's Bakery")
        let token = b.token
        #expect(b.send("POST", "/api/signout").status == 200 && b.token == nil && b.who == nil)
        b.token = token                     // the cookie itself is dead, not only forgotten
        #expect(b.send("GET", "/api/invoices").status == 401)
        b.token = nil
        #expect(b.signIn("ana@example.COM").status == 200 && b.who == "Ana@Example.com")
    }

    @Test func theFormSaysWhichFieldIsWrong() throws {
        let b = try Town().browser()
        func answer(_ name: String, _ email: String, _ password: String) -> (Int, String?) {
            let r = b.signUp(email, password, name: name)
            return (r.status, object(r)["field"] as? String)
        }
        #expect(answer(" ", "a@b.example", "correct horse") == (400, "name"))
        #expect(answer("Ana", "nonsense", "correct horse") == (400, "email"))
        #expect(answer("Ana", "a@b.example", "ninechars") == (400, "password"))
        #expect(answer("Ana", "a@b.example", "aaaaaaaaaa") == (201, nil))       // ten of anything will do
        #expect(answer("Eve", "A@B.example ", "correct horse") == (409, "email"))
    }

    @Test func aWrongPasswordAndAnUnknownEmailLookTheSame() throws {
        let b = try Town().browser()
        b.signUp("ana@example.com"); b.send("POST", "/api/signout")
        let wrong = b.signIn("ana@example.com", "not this one"), unknown = b.signIn("eve@example.com", "not this one")
        #expect(wrong.status == 401 && wrong.status == unknown.status && wrong.body == unknown.body && wrong.headers == unknown.headers)
        #expect(b.token == nil && object(wrong)["field"] as? String == "password")
    }

    @Test func theCookieIsKeptFromScriptsAndOtherSites() throws {
        let town = try Town(), b = town.browser()
        b.signUp("ana@example.com")
        #expect(b.lastCookie == "remit_session=\(b.token!); Path=/; HttpOnly; SameSite=Lax; Max-Age=2592000")
        #expect(b.token?.count == 64)          // 256 bits
        b.headers["x-forwarded-proto"] = "https"
        b.signIn("ana@example.com")
        #expect(b.lastCookie?.hasSuffix("; Secure") == true)
        b.headers["x-forwarded-proto"] = nil
        b.headers["origin"] = "https://127.0.0.1:7900"
        b.signIn("ana@example.com")
        #expect(b.lastCookie?.hasSuffix("; Secure") == true)
    }

    @Test func nothingUsableIsStoredOrAnswered() throws {
        try folder { dir in
            let town = try Town(folder: dir), b = town.browser()
            let answers = [b.signUp("ana@example.com", "correct horse"), b.send("GET", "/api/account"), b.send("GET", "/api/meta"), b.send("GET", "/api/admin")]
            let token = b.token!
            for a in answers { #expect(!a.text.contains("correct horse") && !a.text.contains("pbkdf2") && !a.text.contains(token)) }
            var stored = Data()
            for name in try FileManager.default.contentsOfDirectory(atPath: dir) where name.hasPrefix("accounts.sqlite") {
                stored += FileManager.default.contents(atPath: dir + "/" + name) ?? Data()
            }
            #expect(stored.range(of: Data("ana@example.com".utf8)) != nil)
            #expect(stored.range(of: Data("correct horse".utf8)) == nil && stored.range(of: Data(token.utf8)) == nil)
            #expect(stored.range(of: Data(Secret.fingerprint(token).utf8)) != nil)
        }
    }

    @Test func aSessionLastsThirtyDaysFromItsLastUse() throws {
        let town = try Town(), b = town.browser()
        b.signUp("ana@example.com")
        town.box.now += 20 * 86_400
        #expect(b.send("GET", "/api/invoices").status == 200 && b.lastCookie != nil)       // extended, and the browser told
        #expect(b.send("GET", "/api/invoices").status == 200 && b.lastCookie == nil)       // once a day at most
        town.box.now += 29 * 86_400
        #expect(b.who != nil)
        town.box.now += 30 * 86_400
        #expect(b.send("GET", "/api/invoices").status == 401)
    }

    @Test func signingInReplacesTheSession() throws {
        let b = try Town().browser()
        b.signUp("ana@example.com")
        let first = b.token
        b.signIn("ana@example.com")
        #expect(b.token != first)
        b.token = first
        #expect(b.who == nil)
        b.token = String(repeating: "0", count: 64)
        #expect(b.send("GET", "/api/invoices").status == 401)
    }

    @Test func changingThePasswordEndsTheOtherSessions() throws {
        let town = try Town(), here = town.browser(), there = town.browser()
        here.signUp("ana@example.com"); there.signIn("ana@example.com")
        #expect(object(here.send("GET", "/api/account"))["sessions"] as? Int == 2)
        let wrong = here.send("POST", "/api/account/password", ["current": "not this one", "new": "another horse"])
        #expect(wrong.status == 400 && object(wrong)["field"] as? String == "current" && there.who != nil)
        #expect(object(here.send("POST", "/api/account/password", ["current": "correct horse", "new": "short"]))["field"] as? String == "new")
        let before = here.token
        #expect(here.send("POST", "/api/account/password", ["current": "correct horse", "new": "another horse"]).status == 200)
        #expect(here.who != nil && here.token != before && there.who == nil)
        #expect(there.signIn("ana@example.com", "correct horse").status == 401 && there.signIn("ana@example.com", "another horse").status == 200)
        #expect(here.send("POST", "/api/account/signout").status == 200 && here.who == nil && there.who == nil)
    }

    @Test func theNameCanBeChanged() throws {
        let b = try Town().browser()
        b.signUp("ana@example.com", name: "Ana")
        #expect((object(b.send("PUT", "/api/account", ["name": " Ana Silva "]))["account"] as? [String: Any])?["name"] as? String == "Ana Silva")
        #expect(object(b.send("PUT", "/api/account", ["name": ""]))["field"] as? String == "name")
        #expect(object(b.send("GET", "/api/overview"))["business"] as? String == "Ana")          // invoices keep the business name they have
    }

    @Test func repeatedFailuresAreSlowedWithoutLockingTheOwnerOut() throws {
        let town = try Town(), owner = town.browser(), stranger = town.browser()
        owner.signUp("ana@example.com"); owner.send("POST", "/api/signout"); owner.signIn("ana@example.com"); owner.send("POST", "/api/signout")
        stranger.peer = "10.9.9.9"
        for _ in 0..<5 { #expect(stranger.signIn("ana@example.com", "guess guess").status == 401) }
        let slowed = stranger.signIn("ana@example.com", "correct horse")
        #expect(slowed.status == 429 && slowed.headers["Retry-After"] == "5" && object(slowed)["error"] as? String == "too many attempts; try again in 5 seconds")
        #expect(owner.signIn("ana@example.com").status == 200)            // from somewhere else, at the same moment
        town.box.now += 5
        #expect(stranger.signIn("ana@example.com").status == 200)
        // From many places at once the account as a whole is slowed, but never for more than half a minute, and not for
        // the place its owner uses.
        for i in 0..<20 { stranger.peer = "10.8.0.\(i)"; stranger.signIn("ana@example.com", "guess guess") }
        stranger.peer = "10.8.1.1"
        for _ in 0..<50 { town.box.now += 1; stranger.signIn("ana@example.com", "guess guess") }
        let wait = object(stranger.signIn("ana@example.com", "guess guess"))["retryAfter"] as? Int ?? 99
        #expect(wait <= 30)
        #expect(owner.signIn("ana@example.com").status == 200)
    }

    @Test func oneAddressCannotTryManyAccountsOrOpenMany() throws {
        let town = try Town(), b = town.browser()
        var answers = (0..<31).map { b.signIn("user\($0)@example.com", "guess guess").status }
        #expect(answers.prefix(30).allSatisfy { $0 == 401 } && answers.last == 429)
        answers = (0..<11).map { b.signUp("new\($0)@example.com").status }
        #expect(answers.prefix(10).allSatisfy { $0 == 201 } && answers.last == 429)
        // Behind a proxy on this machine it is the last address that counts, not what the sender put before it.
        b.peer = "127.0.0.1"
        for i in 0..<5 { b.headers["x-forwarded-for"] = "1.1.1.\(i), 10.7.7.7"; b.signIn("eve@example.com", "guess guess") }
        #expect(b.signIn("eve@example.com", "guess guess").status == 429)
        b.headers["x-forwarded-for"] = "10.7.7.8"
        #expect(b.signIn("eve@example.com", "guess guess").status == 401)
        b.peer = "10.7.7.9"                  // someone connecting directly cannot claim to be elsewhere
        #expect(Site.place(HTTPRequest(method: "GET", path: "/", headers: ["x-forwarded-for": "1.2.3.4"], peer: "10.7.7.9")) == "10.7.7.9")
    }

    @Test func aFullServerSaysSo() throws {
        let town = try Town(capacity: 1)
        #expect(town.browser().signUp("ana@example.com").status == 201)
        let full = town.browser().signUp("eve@example.com")
        #expect(full.status == 503 && full.text.contains("no room"))
    }
}

@Suite struct IsolationTests {
    /// Two businesses on one server. Ana has one of everything; Eve has nothing.
    private func two(_ dir: String, _ body: (Town, Browser, Browser, Invoice) throws -> Void) throws {
        let town = try Town(folder: dir), ana = town.browser(), eve = town.browser()
        ana.signUp("ana@example.com", name: "Ana's Bakery"); eve.signUp("eve@example.com", name: "Eve's Garage")
        #expect(ana.send("POST", "/api/customers", ["name": "Secret Client", "email": "ap@secret.example"]).status == 201)
        let line: [String: Any] = ["description": "Confidential cake", "qtyMilli": 1000, "unitMinor": 12_300, "taxBp": 0]
        #expect(ana.send("POST", "/api/invoices", ["customerId": 1, "dueDay": "2027-01-04", "lines": [line]]).status == 201)
        #expect(ana.send("POST", "/api/invoices/1/send").status == 200)
        #expect(ana.send("POST", "/api/schedules", ["customerId": 1, "name": "Weekly secret", "interval": "weekly", "nextDay": "2027-01-05", "lines": [line]]).status == 201)
        #expect(ana.send("POST", "/api/bank/import", ["name": "secret.csv", "csv": "date,description,amount\n2027-01-02,SECRET PAYER,1.00\n"]).status == 201)
        #expect(ana.send("POST", "/api/admin/backups").status == 201)
        let inv = try JSONDecoder().decode(InvoiceDetail.self, from: ana.send("GET", "/api/invoices/1").body).invoice
        try body(town, ana, eve, inv)
    }

    /// Every address the API answers to that reads something, and what a stranger's copy of it must not hold.
    private static let reads = ["overview", "settings", "customers", "invoices", "payments", "schedules", "reminders", "bank", "bank/payers", "bank/statements",
                                "admin", "admin/backups", "admin/profile", "admin/audit", "reports/aging", "reports/tax", "reports/cash", "reports/forecast",
                                "export/audit.csv", "export/invoices.csv", "export/payments.csv", "export/customers.csv", "export/tax.csv", "export/aging.csv", "meta", "account"]

    @Test func nothingOfOneAccountShowsInAnother() throws {
        try folder { dir in
            try two(dir) { _, ana, eve, inv in
                for path in IsolationTests.reads {
                    let hers = ana.send("GET", "/api/" + path), his = eve.send("GET", "/api/" + path)
                    #expect(hers.status == 200 && his.status == 200, "\(path)")
                    for secret in ["Secret", "SECRET", "Confidential", "secret.csv", inv.token, "ana@example.com", "Ana's Bakery", "12300", "123.00"] {
                        #expect(!his.text.contains(secret), "\(path) gave away \(secret)")
                    }
                }
                #expect(array(eve.send("GET", "/api/customers", query: ["archived": "1"])).isEmpty)
                let counts = (object(eve.send("GET", "/api/admin"))["data"] as! [String: Any])["counts"] as! [[String: Any]]
                #expect(counts.allSatisfy { ["Reminder rules", "Audit entries"].contains($0["name"] as! String) || $0["rows"] as? Int == 0 })
            }
        }
    }

    @Test func anIdFromAnotherAccountIsNotFound() throws {
        try folder { dir in
            try two(dir) { town, ana, eve, inv in
                let line: [String: Any] = ["description": "x", "qtyMilli": 1000, "unitMinor": 1, "taxBp": 0]
                let rule: [String: Any] = ["offsetDays": 2, "subject": "s", "body": "b"]
                let backup = array(ana.send("GET", "/api/admin/backups"))[0]["name"] as! String
                let tries: [(String, String, [String: Any]?)] = [
                    ("GET", "customers/1", nil), ("GET", "customers/1/statement", nil), ("PUT", "customers/1", ["name": "Mine"]), ("DELETE", "customers/1", nil), ("POST", "customers/1/restore", nil),
                    ("GET", "invoices/1", nil), ("PUT", "invoices/1", ["customerId": 1, "lines": [line]]), ("DELETE", "invoices/1", nil),
                    ("POST", "invoices/1/send", nil), ("POST", "invoices/1/email", nil), ("POST", "invoices/1/link", nil), ("POST", "invoices/1/void", nil), ("POST", "invoices/1/duplicate", nil),
                    ("POST", "invoices/1/pause", ["until": "2027-02-01"]), ("POST", "invoices/1/payments", ["amount": 1]), ("POST", "invoices", ["customerId": 1, "lines": [line]]),
                    ("DELETE", "payments/1", nil), ("POST", "schedules", ["customerId": 1, "name": "n", "interval": "weekly", "nextDay": "2027-02-01", "lines": [line]]),
                    ("PUT", "schedules/1", ["customerId": 1, "name": "n", "interval": "weekly", "nextDay": "2027-02-01", "lines": [line]]), ("DELETE", "schedules/1", nil), ("PUT", "reminders/99", rule),
                    ("POST", "bank/1/apply", ["allocations": [["invoiceId": 1, "amount": 100]]]), ("POST", "bank/1/link", ["paymentId": 1]), ("POST", "bank/1/ignore", nil), ("POST", "bank/1/restore", nil),
                    ("DELETE", "bank/payers/1", nil), ("DELETE", "bank/statements/1", nil), ("GET", "admin/backups/" + backup, nil), ("DELETE", "admin/backups/" + backup, nil),
                ]
                let before = IsolationTests.reads.filter { $0 != "admin" && $0 != "meta" }.map { ana.send("GET", "/api/" + $0).body }
                for (method, path, body) in tries { #expect(eve.send(method, "/api/" + path, body).status == 404, "\(method) \(path)") }
                #expect(eve.send("GET", "/api/export/statement.csv", query: ["customer": "1"]).status == 404)
                #expect(IsolationTests.reads.filter { $0 != "admin" && $0 != "meta" }.map { ana.send("GET", "/api/" + $0).body } == before)
                #expect(ana.send("GET", "/api/admin/backups/" + backup).status == 200)

                // The same addresses are closed altogether without an account.
                let nobody = town.browser()
                for (method, path, body) in tries { #expect(nobody.send(method, "/api/" + path, body).status == 401, "\(method) \(path)") }
                for path in IsolationTests.reads where path != "meta" { #expect(nobody.send("GET", "/api/" + path).status == 401, "\(path)") }
                #expect(nobody.send("POST", "/api/tick").status == 401)
            }
        }
    }

    @Test func eachAccountNumbersItsOwnInvoices() throws {
        try folder { dir in
            try two(dir) { _, ana, eve, _ in
                eve.send("POST", "/api/customers", ["name": "Other"])
                let line: [String: Any] = ["description": "Oil", "qtyMilli": 1000, "unitMinor": 100, "taxBp": 0]
                eve.send("POST", "/api/invoices", ["customerId": 1, "lines": [line]])
                #expect((object(eve.send("POST", "/api/invoices/1/send", ["deliver": false]))["invoice"] as? [String: Any])?["number"] as? String == "INV-0001")
                #expect((object(ana.send("GET", "/api/invoices/1"))["invoice"] as? [String: Any])?["number"] as? String == "INV-0001")
            }
        }
    }

    @Test func theAutomationKeepsAccountsApart() throws {
        try folder { dir in
            try two(dir) { town, ana, eve, _ in
                eve.send("POST", "/api/admin/reminders/pause")           // her reminders, not Ana's
                town.box.now += 10 * 86_400
                for (ledger, _) in town.accounts.allBooks() { try ledger.tick() }
                #expect(array(ana.send("GET", "/api/invoices")).count == 3)          // one by hand, two weeks of the schedule
                #expect((object(ana.send("GET", "/api/reminders"))["outbox"] as! [[String: Any]]).contains { $0["kind"] as? String == "reminder" && ($0["body"] as! String).contains("Ana's Bakery") })
                #expect(array(eve.send("GET", "/api/invoices")).isEmpty && (object(eve.send("GET", "/api/reminders"))["outbox"] as! [Any]).isEmpty)
                // One person's "Run now" runs nobody else's.
                town.box.now += 7 * 86_400
                eve.send("POST", "/api/tick")
                #expect(array(ana.send("GET", "/api/invoices")).count == 3)
            }
        }
    }

    @Test func whatTheMatcherLearnsStaysWithWhoTaughtIt() throws {
        let town = try Town(), ana = town.browser(), eve = town.browser()
        let line: [String: Any] = ["description": "Work", "qtyMilli": 1000, "unitMinor": 5_000, "taxBp": 0]
        for (b, email) in [(ana, "ana@example.com"), (eve, "eve@example.com")] {
            b.signUp(email)
            b.send("POST", "/api/customers", ["name": "Shared Client"])
            for _ in 0..<2 { b.send("POST", "/api/invoices", ["customerId": 1, "lines": [line]]) }
            b.send("POST", "/api/invoices/1/send", ["deliver": false]); b.send("POST", "/api/invoices/2/send", ["deliver": false])
            b.send("POST", "/api/bank/import", ["csv": "date,description,amount\n2027-01-02,R PATEL PERSONAL,50.00\n"])
        }
        #expect(ana.send("POST", "/api/bank/1/apply", ["allocations": [["invoiceId": 1, "amount": 5_000]]]).status == 200)
        #expect(array(ana.send("GET", "/api/bank/payers")).count == 1 && array(eve.send("GET", "/api/bank/payers")).isEmpty)
        town.box.now += 86_400
        let next = ["csv": "date,description,amount\n2027-01-03,R PATEL PERSONAL,50.00\n"]
        #expect(object(ana.send("POST", "/api/bank/import", next))["autoMatched"] as? Int == 1)
        #expect(object(eve.send("POST", "/api/bank/import", next))["autoMatched"] as? Int == 0)
    }

    @Test func anInvoiceLinkOpensThatInvoiceAndNothingElse() throws {
        try folder { dir in
            try two(dir) { town, ana, eve, inv in
                let nobody = town.browser()
                for b in [nobody, eve, ana] {
                    let page = b.send("GET", "/i/" + inv.token)
                    #expect(page.status == 200 && page.text.contains("Confidential cake") && page.text.contains("Ana&#39;s Bakery"))
                    #expect(!page.text.contains("ana@example.com") && !page.text.contains("SECRET PAYER") && page.headers["Set-Cookie"] == nil)
                }
                #expect(Set(inv.token).count > 8 && inv.token.count == 24)
                // Not by id, by number, by part of the link, by a pattern, nor while it is a draft.
                ana.send("POST", "/api/invoices/1/duplicate")
                let draft = (object(ana.send("GET", "/api/invoices/2"))["invoice"] as! [String: Any])["token"] as! String
                for guess in ["1", "INV-0001", String(inv.token.dropLast()), inv.token + "x", "%%%%%%%%%%%%%%%%%%%%%%%%", inv.token.uppercased(), draft] {
                    #expect(nobody.send("GET", "/i/" + guess).status == 404, "\(guess)")
                }
                // Holding a link is not being signed in.
                #expect(nobody.send("GET", "/api/invoices/1").status == 401)
            }
        }
    }

    @Test func aPageLeftOpenByTheLastPersonCannotTouchTheNext() throws {
        let town = try Town(), b = town.browser()
        b.signUp("ana@example.com")
        let ana = (object(b.send("GET", "/api/meta"))["account"] as! [String: Any])["id"] as! String
        b.signUp("eve@example.com")
        b.send("POST", "/api/customers", ["name": "Eve's client"])
        #expect(b.send("DELETE", "/api/customers/1", extra: ["x-remit-account": ana]).status == 401)
        #expect(b.send("POST", "/api/account/signout", extra: ["x-remit-account": ana]).status == 401)
        #expect(array(b.send("GET", "/api/customers")).count == 1)
    }

    @Test func deletingAnAccountDeletesItsFilesAndOnlyThose() throws {
        try folder { dir in
            try two(dir) { town, ana, eve, inv in
                let other = town.browser()
                other.signIn("eve@example.com")
                #expect(names(dir + "/accounts").count == 1)          // Ana, the first, is at the top
                #expect(object(eve.send("POST", "/api/account/delete", ["password": "not this one"]))["field"] as? String == "password")
                #expect(eve.who != nil)
                #expect(eve.send("POST", "/api/account/delete", ["password": "correct horse"]).status == 200)
                #expect(eve.token == nil && other.who == nil && eve.signIn("eve@example.com").status == 401)
                #expect(names(dir + "/accounts").isEmpty)
                #expect(array(ana.send("GET", "/api/customers")).count == 1)

                FileManager.default.createFile(atPath: dir + "/backups/notes.txt", contents: Data("mine".utf8))
                #expect(ana.send("POST", "/api/account/delete", ["password": "correct horse"]).status == 200)
                #expect(ana.send("GET", "/i/" + inv.token).status == 404)
                #expect(names(dir).filter { $0.hasPrefix("remit") }.isEmpty)
                #expect(names(dir + "/backups") == ["notes.txt"])
                // The address is free again, and what it gets is new.
                #expect(eve.signUp("ana@example.com").status == 201 && array(eve.send("GET", "/api/customers")).isEmpty)
            }
        }
    }

    @Test func aDeletionCutShortIsFinishedAtTheNextStart() throws {
        try folder { dir in
            try two(dir) { _, _, _, _ in
                let db = try Database(path: dir + "/accounts.sqlite")
                try db.run("UPDATE accounts SET deleting = 1 WHERE first = 0")
                let again = try Town(folder: dir)
                #expect(names(dir + "/accounts").isEmpty)
                #expect(again.browser().signIn("eve@example.com").status == 401 && again.browser().signIn("ana@example.com").status == 200)
            }
        }
    }
}

@Suite struct UpgradeTests {
    /// Books written by remit 0.1.0, before there were accounts.
    private func oldFolder(_ body: (String) throws -> Void) throws {
        try folder { dir in
            let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/books-0.1.0.sqlite").path
            try FileManager.default.copyItem(atPath: fixture, toPath: dir + "/remit.sqlite")
            try body(dir)
        }
    }
    private let link = "/i/cSgsA3QESQZuUEv64b3wEYJB"

    @Test func theFirstAccountGetsTheBooksThatWereThere() throws {
        try oldFolder { dir in
            let town = try Town(folder: dir), ana = town.browser(), eve = town.browser()
            // Until then they are nobody's to read, but links already sent still work and the automation still runs.
            #expect(ana.send("GET", "/api/customers").status == 401)
            #expect(object(ana.send("GET", "/api/meta"))["claim"] as? String == "first" && !ana.send("GET", "/api/meta").text.contains("Joinery"))
            #expect(ana.send("GET", link).text.contains("OMJ-0001") && town.accounts.allBooks().count == 1)

            #expect(ana.signUp("ana@example.com", name: "Ana").status == 201)
            eve.signUp("eve@example.com")
            #expect(array(ana.send("GET", "/api/customers")).count == 2 && array(ana.send("GET", "/api/invoices")).count == 3)
            #expect(array(ana.send("GET", "/api/schedules")).count == 1 && array(ana.send("GET", "/api/bank/payers")).count == 1)
            let settings = object(ana.send("GET", "/api/settings"))
            #expect(settings["businessName"] as? String == "Old Mill Joinery" && settings["numberPrefix"] as? String == "OMJ-" && settings["nextNumber"] as? Int == 3)
            #expect(array(eve.send("GET", "/api/customers")).isEmpty && object(eve.send("GET", "/api/meta"))["claim"] == nil)
            #expect(eve.send("GET", link).status == 200)

            // And still after a restart.
            let again = try Town(folder: dir), back = again.browser()
            back.signIn("ana@example.com")
            #expect(array(back.send("GET", "/api/invoices")).count == 3 && again.accounts.allBooks().count == 2)
        }
    }

    @Test func withAKeyOnlyItsHolderGetsThem() throws {
        try oldFolder { dir in
            let key = "0123456789abcdef", bearer = ["authorization": "Bearer 0123456789abcdef"]
            let town = try Town(folder: dir, key: key), stranger = town.browser(), owner = town.browser(), script = town.browser()
            #expect(array(script.send("GET", "/api/customers", extra: bearer)).count == 2)       // scripts go on working throughout
            #expect(object(stranger.send("GET", "/api/meta"))["claim"] as? String == "key")
            stranger.signUp("eve@example.com")
            #expect(array(stranger.send("GET", "/api/customers")).isEmpty)
            let bad = owner.send("POST", "/api/signup", ["name": "Ana", "email": "ana@example.com", "password": "correct horse"], extra: ["authorization": "Bearer wrong"])
            #expect(bad.status == 401 && owner.token == nil)
            owner.send("POST", "/api/signup", ["name": "Ana", "email": "ana@example.com", "password": "correct horse"], extra: bearer)
            #expect(array(owner.send("GET", "/api/customers")).count == 2)
            script.send("POST", "/api/customers", ["name": "From a script"], extra: bearer)
            #expect(array(owner.send("GET", "/api/customers")).count == 3 && array(stranger.send("GET", "/api/customers")).isEmpty)
            // The key opens books. It is not an account, and it opens nobody else's.
            #expect(script.send("GET", "/api/account", extra: bearer).status == 403)
            #expect(((object(owner.send("GET", "/api/admin"))["security"] as! [String: Any])["accessKey"] as? Bool) == true)
            #expect(((object(stranger.send("GET", "/api/admin"))["security"] as! [String: Any])["accessKey"] as? Bool) == false)
        }
    }
}

@Suite struct DemoAndOperatorTests {
    @Test func theDemoOpensWithoutTypingAndCannotBeTakenOver() throws {
        try folder { dir in
            let town = try Town(folder: dir, demo: true), b = town.browser(), ana = town.browser()
            #expect(object(b.send("GET", "/api/meta"))["demo"] as? Bool == true)
            ana.signUp("ana@example.com")
            #expect(array(ana.send("GET", "/api/customers")).isEmpty)
            #expect(b.send("POST", "/api/demo").status == 200)
            #expect((object(b.send("GET", "/api/meta"))["account"] as? [String: Any])?["demo"] as? Bool == true && array(b.send("GET", "/api/invoices")).count > 60)
            for (method, path, body) in [("PUT", "", ["name": "x"]), ("POST", "/password", ["current": "", "new": "correct horse"]), ("POST", "/delete", ["password": "x"]), ("POST", "/signout", [:])] {
                #expect(b.send(method, "/api/account" + path, body).status == 403, "\(path)")
            }
            #expect(b.signIn("", "").status == 400 && b.signIn("demo", "anything at all").status == 401)
            // Started without it, the same data has no demo, and whoever was in it is out.
            b.send("POST", "/api/demo")
            let without = try Town(folder: dir), same = without.browser()
            same.token = b.token
            #expect(same.who == nil && same.send("POST", "/api/demo").status == 404 && without.accounts.allBooks().count == 1)
            #expect(object(same.send("GET", "/api/meta"))["demo"] as? Bool == false)
        }
    }

    @Test func theOperatorCanResetAPassword() throws {
        try folder { dir in
            let town = try Town(folder: dir), b = town.browser()
            b.signUp("ana@example.com")
            // Another process, while the server runs.
            let tool = try Accounts(dataDirectory: dir, hasher: quickHasher)
            #expect(failure { try tool.resetPassword(email: "eve@example.com", to: "another horse") }?.kind == .notFound)
            #expect(failure { try tool.resetPassword(email: "ana@example.com", to: "short") }?.message == "use at least 10 characters")
            #expect(b.who != nil)
            try tool.resetPassword(email: " ANA@example.com", to: "another horse")
            #expect(b.who == nil && b.signIn("ana@example.com").status == 401 && b.signIn("ana@example.com", "another horse").status == 200)
        }
    }

    @Test func aCopyOfEverythingStartsAsAServer() throws {
        try folder { dir in
            let town = try Town(folder: dir), ana = town.browser(), eve = town.browser()
            ana.signUp("ana@example.com"); eve.signUp("eve@example.com")
            ana.send("POST", "/api/customers", ["name": "A"]); eve.send("POST", "/api/customers", ["name": "B"])
            #expect(try town.accounts.copyEverything(to: dir + "/copy") == 2)
            #expect(failure { _ = try town.accounts.copyEverything(to: dir + "/copy") }?.kind == .conflict)
            let copy = try Town(folder: dir + "/copy"), b = copy.browser()
            b.token = eve.token
            #expect(b.who == nil && b.signIn("eve@example.com").status == 200)
            #expect(array(b.send("GET", "/api/customers")).map { ($0["customer"] as! [String: Any])["name"] as! String } == ["B"])
        }
    }

    @Test func booksThatCannotBeOpenedKeepOnlyTheirOwnerOut() throws {
        try folder { dir in
            let town = try Town(folder: dir), ana = town.browser(), eve = town.browser()
            ana.signUp("ana@example.com"); eve.signUp("eve@example.com")
            let hers = try town.accounts.booksFolder(email: "eve@example.com")
            for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: hers + "/remit.sqlite" + suffix) }
            try Data("this is not a database at all, whatever its name says".utf8).write(to: URL(fileURLWithPath: hers + "/remit.sqlite"))
            let again = try Town(folder: dir), a = again.browser(), e = again.browser()
            a.signIn("ana@example.com"); e.signIn("eve@example.com")
            #expect(a.send("GET", "/api/customers").status == 200 && e.send("GET", "/api/customers").status == 503)
            #expect(a.send("GET", "/healthz").status == 503)
        }
    }
}
