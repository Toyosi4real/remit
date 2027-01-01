import Foundation
@testable import RemitCore

final class Box: @unchecked Sendable { var now: Int64 = 0 }

final class TestMailer: Mailer, @unchecked Sendable {
    var failing = false
    var delivered: [(to: String, subject: String, body: String)] = []
    func deliver(to: String, subject: String, body: String) throws {
        if failing { throw RemitError.invalid("mail server refused the connection") }
        delivered.append((to, subject, body))
    }
}

func day(_ s: String) -> Day { Day(s)! }

/// A ledger with a clock the test controls.
struct World {
    let ledger: Ledger
    let box = Box()
    let mailer = TestMailer()

    init(_ today: String = "2026-03-10", path: String = ":memory:") throws {
        let box = self.box
        ledger = try Ledger(path: path, clock: Clock { box.now }, mailer: mailer)
        go(today)
    }

    func go(_ d: String) { box.now = Int64(day(d).n) * 86_400 + 43_200 }

    func customer(_ name: String = "Acme Ltd", email: String = "ap@acme.example", terms: Int64 = 14, currency: String = "USD") throws -> Customer {
        try ledger.createCustomer(.init(name: name, email: email, currency: currency, termsDays: terms))
    }

    func line(_ minor: Int64, tax: Int64 = 0) -> LineInput { LineInput(description: "Work", qtyMilli: 1000, unitMinor: minor, taxBp: tax) }

    func draft(_ c: Customer, _ minor: Int64 = 10_000, issue: String? = nil, due: String? = nil) throws -> Invoice {
        try ledger.createInvoice(.init(customerId: c.id, issueDay: issue.map(day), dueDay: due.map(day), lines: [line(minor)])).invoice
    }

    @discardableResult
    func issued(_ c: Customer, _ minor: Int64 = 10_000, issue: String? = nil, due: String? = nil) throws -> Invoice {
        try ledger.sendInvoice(try draft(c, minor, issue: issue, due: due).id, deliver: !c.email.isEmpty).invoice
    }

    func reload(_ i: Invoice) throws -> Invoice { try ledger.invoice(i.id).invoice }
}

/// Takes a database back to how an older version left it, by removing what each later version added.
func rewind(_ db: Database, to version: Int) throws {
    if version < 9 { try db.exec("DROP INDEX payments_amount") }
    if version < 8 { try db.exec("ALTER TABLE schedules DROP COLUMN po_number") }
    if version < 7 { try db.exec("ALTER TABLE invoices DROP COLUMN parties") }
    if version < 5 { try db.exec("DROP TABLE audit_log") }
    if version < 4 { try db.exec("DROP TABLE payer_aliases") }
    if version < 3 { try db.exec("ALTER TABLE invoices DROP COLUMN po_number") }
    if version < 2 { try db.exec("ALTER TABLE invoices DROP COLUMN remind_after") }
    try db.exec("PRAGMA user_version = \(version)")
}

func failure(_ body: () throws -> Void) -> RemitError? {
    do { try body(); return nil } catch let e as RemitError { return e } catch { return RemitError.invalid("unexpected: \(error)") }
}

/// Anything that answers requests: the front door, or one set of books behind it.
protocol Answers { func handle(_ req: HTTPRequest) -> HTTPResponse? }
extension API: Answers {}
extension Site: Answers {}

/// The front door over books that are already open, reached with the access key `key`.
func site(_ ledger: Ledger, key: String? = nil, folder: String? = nil, server: ServerInfo = ServerInfo()) throws -> Site {
    let accounts = try Accounts(dataDirectory: folder, hasher: quickHasher)
    accounts.adopt(ledger)
    return Site(accounts: accounts, key: key, server: server)
}
