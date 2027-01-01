import Foundation
import Testing
@testable import RemitCore

@Suite struct CustomerTests {
    @Test func validatesWhatItStores() throws {
        let w = try World()
        #expect(failure { _ = try w.ledger.createCustomer(.init(name: "  ")) } != nil)
        #expect(failure { _ = try w.ledger.createCustomer(.init(name: "A", email: "not-an-email")) } != nil)
        #expect(failure { _ = try w.ledger.createCustomer(.init(name: "A", email: "a@b")) } != nil)
        #expect(failure { _ = try w.ledger.createCustomer(.init(name: "A", currency: "DOLLARS")) } != nil)
        #expect(failure { _ = try w.ledger.createCustomer(.init(name: "A", termsDays: 400)) } != nil)
        let c = try w.ledger.createCustomer(.init(name: "  Acme Ltd ", email: " ap@acme.example ", currency: "eur"))
        #expect(c.name == "Acme Ltd" && c.email == "ap@acme.example" && c.currency == "EUR" && c.termsDays == 14)
    }

    @Test func nothingThatReachesASubjectLineCanHoldALineBreak() throws {
        let w = try World()
        for breakIn in ["\n", "\r", "\r\n", "\u{2028}"] {
            #expect(failure { _ = try w.ledger.createCustomer(.init(name: "Acme\(breakIn)Bcc: x@y.example")) }?.message == "customer name must be one line")
            #expect(failure { _ = try w.ledger.createReminderRule(.init(offsetDays: 40, subject: "Pay\(breakIn)now", body: "b")) }?.kind == .invalid)
        }
        #expect(failure { _ = try w.ledger.createCustomer(.init(name: "Acme", email: "a\u{0}b@c.example")) }?.kind == .invalid)
        #expect(try w.ledger.createCustomer(.init(name: "Acme\n")).name == "Acme")      // a trailing one is only trimmed
    }

    @Test func thePublicAddressMustMakeAWorkingLink() throws {
        let w = try World()
        func save(_ address: String) -> RemitError? {
            var s = w.ledger.settings
            s.baseUrl = address
            return failure { try w.ledger.updateSettings(s) }
        }
        for bad in ["http://", "https:///path", "https://a.example/?x=1", "https://a.example/#top", "https://a b.example", "https://user:pw@a.example", "ftp://a.example"] {
            #expect(save(bad)?.kind == .invalid, "\(bad)")
        }
        for good in ["https://billing.example.com/", "http://127.0.0.1:7900", "https://example.com/billing", "http://10.0.0.4:8080"] { #expect(save(good) == nil, "\(good)") }
        #expect(w.ledger.settings.baseUrl == "http://10.0.0.4:8080")
    }

    @Test func aLocalAddressFollowsTheServerAndAChosenOneStays() {
        func follow(_ saved: String, _ host: String, _ port: Int) -> String? {
            var s = Settings()
            s.baseUrl = saved
            return s.addressToFollow(host: host, port: port)
        }
        #expect(follow("http://127.0.0.1:7900", "127.0.0.1", 7900) == nil)
        #expect(follow("http://127.0.0.1:7900", "127.0.0.1", 8000) == "http://127.0.0.1:8000")
        #expect(follow("http://127.0.0.1:8000", "127.0.0.1", 7900) == "http://127.0.0.1:7900")       // and back again
        #expect(follow("http://0.0.0.0:7900", "0.0.0.0", 7900) == "http://127.0.0.1:7900")
        #expect(follow("http://127.0.0.1:7900", "10.0.0.4", 80) == "http://10.0.0.4:80")
        #expect(follow("https://billing.example.com", "127.0.0.1", 8000) == nil)
    }

    @Test func currencyIsFixedOnceThereAreInvoices() throws {
        let w = try World()
        let c = try w.customer()
        #expect(try w.ledger.updateCustomer(c.id, .init(name: "Acme", currency: "EUR")).currency == "EUR")
        _ = try w.draft(c)
        #expect(failure { _ = try w.ledger.updateCustomer(c.id, .init(name: "Acme", currency: "USD")) }?.kind == .conflict)
    }

    @Test func anEditKeepsTheCurrencyAndTermsItDoesNotMention() throws {
        let w = try World()
        let c = try w.customer(terms: 45, currency: "EUR")
        _ = try w.draft(c)
        let saved = try w.ledger.updateCustomer(c.id, .init(name: "Acme GmbH", email: c.email))
        #expect(saved.name == "Acme GmbH" && saved.currency == "EUR" && saved.termsDays == 45)
        #expect(try w.ledger.updateCustomer(c.id, .init(name: "Acme GmbH", termsDays: 7)).termsDays == 7)
    }

    @Test func aFieldThatIsTooLongIsNamed() throws {
        let w = try World()
        #expect(failure { _ = try w.ledger.createCustomer(.init(name: "Acme", address: String(repeating: "a", count: 501))) }?.message == "address can be 500 characters at most")
        #expect(failure { _ = try w.ledger.createCustomer(.init(name: "Acme", notes: String(repeating: "a", count: 2001))) }?.message == "notes can be 2,000 characters at most")
        let inv = try w.issued(try w.customer())
        #expect(failure { _ = try w.ledger.recordPayment(inv.id, .init(amount: 1, reference: String(repeating: "a", count: 201))) }?.message.contains("reference") == true)
    }

    @Test func everyInvoiceIsListedUnderExactlyOneState() throws {
        let w = try World("2026-03-14")
        let c = try w.customer()
        _ = try w.draft(c)
        try w.issued(c, due: "2026-03-20")
        try w.issued(c, issue: "2026-03-01", due: "2026-03-13")
        try w.issued(c, issue: "2026-03-01", due: "2026-03-14")                // due today is not overdue
        let part = try w.issued(c, due: "2026-03-20"), paid = try w.issued(c), gone = try w.issued(c), seen = try w.issued(c, due: "2026-03-20")
        try w.ledger.recordPayment(part.id, .init(amount: 1))
        try w.ledger.recordPayment(paid.id, .init(amount: paid.total))
        try w.ledger.voidInvoice(gone.id)
        _ = try w.ledger.publicInvoice(token: seen.token, opened: true)
        let all = try w.ledger.invoices()
        for (state, count) in ["draft": 1, "sent": 2, "viewed": 1, "partial": 1, "overdue": 1, "paid": 1, "void": 1] {
            #expect(try w.ledger.invoices(state: state) == all.filter { $0.state == state } && w.ledger.invoices(state: state).count == count, "\(state)")
        }
        #expect(try w.ledger.invoices(state: "unpaid").count == 5 && w.ledger.invoices(state: "all") == all && w.ledger.invoices(state: "nonsense").isEmpty)
    }

    @Test func customersAreImportedFromASpreadsheet() throws {
        let w = try World()
        try w.customer("Acme Ltd")
        let csv = "\u{FEFF}Company;E-mail;Billing address;Payment terms;Currency\r\n"
            + "Café Noir;ap@noir.example;\"1 Rue\r\nParis\";Net 45;eur\r\nacme ltd;x@y.example;;;\r\n;;;;\r\nBolt Co;not an address;;;\r\nCog Co;;;soon;\r\nDot Co;;;;\r\n"
        let r = try w.ledger.importCustomers(csv: csv)
        #expect(r.added == 2 && r.existing == 1 && r.errors.count == 2)
        #expect(r.errors[0].hasPrefix("Row 5: ") && r.errors[1] == "Row 6: “soon” is not a number of days")
        let noir = try #require(try w.ledger.customers().map(\.customer).first { $0.name == "Café Noir" })
        #expect(noir.email == "ap@noir.example" && noir.currency == "EUR" && noir.termsDays == 45 && noir.address.contains("Paris"))
        // The same file again adds nothing, and neither does our own export.
        #expect(try w.ledger.importCustomers(csv: csv).added == 0)
        #expect(try w.ledger.importCustomers(csv: w.ledger.exportCustomersCSV()) == CustomerImport(added: 0, existing: 3, errors: []))
        #expect(failure { _ = try w.ledger.importCustomers(csv: "a,b\n1,2\n") }?.message.contains("no column is called “name”") == true)
        #expect(failure { _ = try w.ledger.importCustomers(csv: "name\n") }?.kind == .invalid)
        #expect(API(ledger: w.ledger).handle(HTTPRequest(method: "POST", path: "/api/customers/import", body: Data(#"{"csv":"name\nEve Co\n"}"#.utf8)))?.status == 201)
    }

    @Test func removingDeletesOrArchives() throws {
        let w = try World()
        let fresh = try w.customer("Fresh Co")
        #expect(try w.ledger.removeCustomer(fresh.id) == "deleted")
        let busy = try w.customer("Busy Co")
        let inv = try w.issued(busy)
        #expect(failure { _ = try w.ledger.removeCustomer(busy.id) }?.message.contains("1 unpaid invoice") == true)
        try w.ledger.recordPayment(inv.id, .init(amount: 10_000))
        #expect(try w.ledger.removeCustomer(busy.id) == "archived")
        #expect(try w.ledger.customers().isEmpty)
        #expect(try w.ledger.customers(includeArchived: true).count == 1)
        #expect(failure { _ = try w.draft(busy) }?.kind == .conflict)
        _ = try w.ledger.restoreCustomer(busy.id)
        _ = try w.draft(busy)
    }

    @Test func summariesAddUp() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        let a = try w.issued(c, 10_000, issue: "2026-01-01", due: "2026-01-15")
        try w.issued(c, 5_000, issue: "2026-02-01", due: "2026-02-15")
        try w.issued(c, 2_000, issue: "2026-03-05", due: "2026-03-19")
        try w.ledger.recordPayment(a.id, .init(amount: 10_000, day: day("2026-01-25")))
        let s = try w.ledger.customers()[0]
        #expect(s.outstanding == 7_000 && s.overdue == 5_000 && s.paid == 10_000)
        #expect(s.openCount == 2 && s.invoiceCount == 3 && s.averageDaysLate == 10)
    }
}

@Suite struct BackupTests {
    @Test func aBackupIsACompleteSecondCopy() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remit-test-" + UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let live = try Ledger(path: dir + "/remit.sqlite")
        let c = try live.createCustomer(.init(name: "Acme Ltd", email: "ap@acme.example"))
        let d = try live.createInvoice(.init(customerId: c.id, lines: [LineInput(description: "Work", qtyMilli: 1000, unitMinor: 12_345, taxBp: 0)]))
        let sent = try live.sendInvoice(d.invoice.id).invoice
        try live.backup(to: dir + "/copy's.sqlite")                 // a quote in the name must not break the statement
        #expect(failure { try live.backup(to: dir + "/copy's.sqlite") }?.kind == .conflict)
        try live.recordPayment(sent.id, .init(amount: 12_345))      // after the copy: must not appear in it
        let copy = try Ledger(path: dir + "/copy's.sqlite")
        let restored = try copy.invoices()
        #expect(restored.count == 1 && restored[0].number == sent.number && restored[0].total == 12_345 && restored[0].paid == 0)
        #expect(try copy.customers().map(\.customer.name) == ["Acme Ltd"])
    }
}

@Suite struct InvoiceTests {
    @Test func aDraftHasNoNumberAndIssuingGivesTheNext() throws {
        let w = try World()
        let c = try w.customer()
        let first = try w.draft(c), second = try w.draft(c), third = try w.draft(c)
        #expect(first.number == nil && first.state == "draft")
        // Issue out of order, delete one: the sequence has no gap.
        #expect(try w.ledger.sendInvoice(third.id).invoice.number == "INV-0001")
        try w.ledger.deleteInvoice(second.id)
        #expect(try w.ledger.sendInvoice(first.id).invoice.number == "INV-0002")
        #expect(w.ledger.settings.nextNumber == 3)
    }

    @Test func aFailedIssueDoesNotUseUpANumber() throws {
        let w = try World()
        let silent = try w.customer("No Email Co", email: "")
        let d = try w.draft(silent)
        #expect(failure { _ = try w.ledger.sendInvoice(d.id, deliver: true) }?.message.contains("no email address") == true)
        #expect(w.ledger.settings.nextNumber == 1)
        #expect(try w.reload(d).status == "draft")
        #expect(try w.ledger.sendInvoice(d.id, deliver: false).invoice.number == "INV-0001")
        let empty = try w.ledger.createInvoice(.init(customerId: silent.id, lines: [])).invoice
        #expect(failure { _ = try w.ledger.sendInvoice(empty.id, deliver: false) } != nil)
        let free = try w.ledger.createInvoice(.init(customerId: silent.id, lines: [w.line(0)])).invoice
        #expect(failure { _ = try w.ledger.sendInvoice(free.id, deliver: false) }?.message.contains("nothing to pay") == true)
    }

    @Test func anIssuedInvoiceKeepsTheNamesAndAddressesItWentOutWith() throws {
        let w = try World()
        var s = w.ledger.settings
        s.businessName = "Old Name Ltd"; s.businessAddress = "1 First Street"; s.taxNumber = "GB1"
        try w.ledger.updateSettings(s)
        let c = try w.ledger.createCustomer(.init(name: "Acme Ltd", email: "ap@acme.example", address: "Old Yard"))
        let sent = try w.issued(c), draft = try w.draft(c)
        s = w.ledger.settings
        s.businessName = "New Name Ltd"; s.businessAddress = "2 Second Street"; s.taxNumber = "GB2"
        try w.ledger.updateSettings(s)
        try w.ledger.updateCustomer(c.id, .init(name: "Acme Holdings", email: "new@acme.example", address: "New Yard"))
        let old = try w.ledger.invoice(sent.id)
        #expect(old.parties.businessName == "Old Name Ltd" && old.parties.customerAddress == "Old Yard" && old.customer.email == "new@acme.example")
        let page = InvoicePage.render(old, settings: w.ledger.settings)
        #expect(page.contains("Old Name Ltd") && page.contains("Old Yard") && page.contains("Tax number GB1") && !page.contains("New Yard") && !page.contains("New Name"))
        #expect(try w.ledger.invoice(draft.id).parties.customerName == "Acme Holdings")          // a draft follows the change
        #expect(try w.ledger.sendInvoice(draft.id).parties.businessAddress == "2 Second Street")
    }

    @Test func invoicesIssuedBeforeNamesWereKeptAreFilledInOnUpgrade() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        var sent: Int64 = 0, draft: Int64 = 0, customer: Int64 = 0
        do {
            let w = try World(path: dir + "/remit.sqlite")
            let c = try w.ledger.createCustomer(.init(name: "Acme Ltd", email: "ap@acme.example", address: "Old Yard"))
            customer = c.id; sent = try w.issued(c).id; draft = try w.draft(c).id
            try rewind(w.ledger.db, to: 6)
        }
        let w = try World(path: dir + "/remit.sqlite")
        #expect(try w.ledger.db.scalar("PRAGMA user_version") == Ledger.schemaVersion)
        try w.ledger.updateCustomer(customer, .init(name: "Acme Ltd", address: "New Yard"))
        #expect(try w.ledger.invoice(sent).parties.customerAddress == "Old Yard")
        #expect(try w.ledger.invoice(draft).parties.customerAddress == "New Yard")
    }

    @Test func anOldDraftCanBeDatedTodayWhenItIsIssued() throws {
        let w = try World("2026-03-01")
        let c = try w.customer()
        let a = try w.draft(c, issue: "2026-03-01", due: "2026-03-15"), b = try w.draft(c, issue: "2026-03-01", due: "2026-03-15")
        w.go("2026-04-10")
        #expect(try w.ledger.sendInvoice(a.id).invoice.state == "overdue")               // as written, when asked for nothing else
        let api = API(ledger: w.ledger)
        let r = api.handle(HTTPRequest(method: "POST", path: "/api/invoices/\(b.id)/send", body: Data(#"{"redate":true}"#.utf8)))
        #expect(r?.status == 200)
        let sent = try w.reload(b)
        #expect(sent.issueDay == day("2026-04-10") && sent.dueDay == day("2026-04-24") && sent.state == "sent")
        #expect(w.mailer.delivered.last?.body.contains("due on 24 April 2026") == true)
        #expect(try w.ledger.invoice(b.id).events.contains { $0.detail == "Dated 10 April 2026 instead of 1 March 2026" })
    }

    @Test func aDraftLeftBehindByAnArchivedCustomerCannotBeIssued() throws {
        let w = try World()
        let c = try w.customer()
        let d = try w.draft(c)
        #expect(try w.ledger.removeCustomer(c.id) == "archived")
        #expect(failure { _ = try w.ledger.sendInvoice(d.id) }?.message == "Acme Ltd is archived; restore them to issue this invoice")
        #expect(try w.ledger.settings.nextNumber == 1)
        _ = try w.ledger.restoreCustomer(c.id)
        #expect(try w.ledger.sendInvoice(d.id).invoice.number == "INV-0001")
    }

    @Test func numbersSkipOnesAlreadyTaken() throws {
        let w = try World()
        let c = try w.customer()
        try w.issued(c); try w.issued(c)
        var s = w.ledger.settings
        s.nextNumber = 2
        #expect(failure { _ = try w.ledger.updateSettings(s) }?.message == "INV-0002 has already been used")
        s.nextNumber = 10; s.numberPrefix = "HP-"
        try w.ledger.updateSettings(s)
        #expect(try w.issued(c).number == "HP-0010")
        #expect(Ledger.formatNumber(prefix: "INV-", n: 123_456) == "INV-123456")
    }

    @Test func datesDefaultFromTheCustomersTerms() throws {
        let w = try World("2026-03-10")
        let c = try w.customer(terms: 30)
        let d = try w.draft(c)
        #expect(d.issueDay == day("2026-03-10") && d.dueDay == day("2026-04-09"))
        #expect(failure { _ = try w.draft(c, issue: "2026-03-10", due: "2026-03-09") } != nil)
    }

    @Test func anIssuedInvoiceCannotBeEditedOrDeleted() throws {
        let w = try World()
        let c = try w.customer()
        let d = try w.draft(c)
        let edited = try w.ledger.updateInvoice(d.id, .init(customerId: c.id, lines: [w.line(25_000, tax: 1000)], discount: .percent(1000)))
        #expect(edited.invoice.total == 25_000 - 2_500 + 2_250)
        let inv = try w.ledger.sendInvoice(d.id).invoice
        #expect(failure { _ = try w.ledger.updateInvoice(inv.id, .init(customerId: c.id, lines: [w.line(1)])) }?.kind == .conflict)
        #expect(failure { try w.ledger.deleteInvoice(inv.id) }?.kind == .conflict)
        #expect(failure { _ = try w.ledger.sendInvoice(inv.id) }?.message == "INV-0001 has already been issued")
    }

    @Test func paymentsMoveAnInvoiceThroughItsStates() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        let inv = try w.issued(c, 10_000)
        #expect(inv.state == "sent" && inv.balance == 10_000)
        #expect(failure { _ = try w.ledger.recordPayment(inv.id, .init(amount: 10_001)) }?.message.contains("more than the $100.00 still owed") == true)
        #expect(failure { _ = try w.ledger.recordPayment(inv.id, .init(amount: 0)) } != nil)
        #expect(failure { _ = try w.ledger.recordPayment(inv.id, .init(amount: 100, day: day("2026-03-13"))) }?.message.contains("future") == true)
        #expect(failure { _ = try w.ledger.recordPayment(inv.id, .init(amount: 100, day: day("2016-03-10"))) }?.message.contains("check the year") == true)
        let part = try w.ledger.recordPayment(inv.id, .init(amount: 4_000)).invoice
        #expect(part.state == "partial" && part.balance == 6_000 && part.paid == 4_000)
        let done = try w.ledger.recordPayment(inv.id, .init(amount: 6_000, day: day("2026-03-09"))).invoice
        #expect(done.state == "paid" && done.balance == 0 && done.paidDay == day("2026-03-10"))
        #expect(failure { _ = try w.ledger.recordPayment(inv.id, .init(amount: 1)) }?.kind == .conflict)
        #expect(w.mailer.delivered.last?.subject == "Receipt for invoice INV-0001")
    }

    @Test func removingAPaymentReopensTheInvoice() throws {
        let w = try World()
        let c = try w.customer()
        let inv = try w.issued(c, 10_000)
        let paid = try w.ledger.recordPayment(inv.id, .init(amount: 10_000))
        let reopened = try w.ledger.deletePayment(paid.payments[0].id).invoice
        #expect(reopened.status == "open" && reopened.balance == 10_000 && reopened.paidAt == nil)
        #expect(try w.ledger.invoice(inv.id).events.first?.kind == "reopened")
        #expect(failure { _ = try w.ledger.deletePayment(999) }?.kind == .notFound)
    }

    @Test func overdueFollowsTheClock() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        let inv = try w.issued(c, 10_000, due: "2026-03-20")
        w.go("2026-03-20")
        #expect(try w.reload(inv).state == "sent")
        w.go("2026-03-25")
        let late = try w.reload(inv)
        #expect(late.state == "overdue" && late.daysOverdue == 5)
        #expect(try w.ledger.invoices(state: "overdue").count == 1)
        #expect(try w.ledger.invoices(state: "unpaid").count == 1)
        #expect(try w.ledger.invoices(search: "acme").count == 1)
        #expect(try w.ledger.invoices(search: "inv-0002").isEmpty)
    }

    @Test func voidingHasRules() throws {
        let w = try World()
        let c = try w.customer()
        let d = try w.draft(c)
        #expect(failure { _ = try w.ledger.voidInvoice(d.id) }?.message == "a draft can be deleted, not voided")
        let inv = try w.issued(c)
        try w.ledger.recordPayment(inv.id, .init(amount: 1))
        #expect(failure { _ = try w.ledger.voidInvoice(inv.id) }?.message.contains("payments recorded") == true)
        let other = try w.issued(c)
        let voided = try w.ledger.voidInvoice(other.id).invoice
        #expect(voided.state == "void" && voided.balance == 0 && voided.number == "INV-0002")
        #expect(try w.ledger.customers()[0].outstanding == 9_999)
    }

    @Test func theCustomerLinkRecordsTheFirstViewOnly() throws {
        let w = try World()
        let c = try w.customer()
        let d = try w.draft(c)
        #expect(failure { _ = try w.ledger.publicInvoice(token: d.token) }?.kind == .notFound)
        #expect(failure { _ = try w.ledger.publicInvoice(token: "nope") }?.kind == .notFound)
        let inv = try w.ledger.sendInvoice(d.id).invoice
        #expect(try w.ledger.publicInvoice(token: inv.token).invoice.state == "viewed")
        _ = try w.ledger.publicInvoice(token: inv.token)
        #expect(try w.ledger.invoice(inv.id).events.filter { $0.kind == "viewed" }.count == 1)
        let other = try w.issued(c)
        #expect(inv.token.count == 24 && inv.token != other.token)
    }

    @Test func duplicatingMakesAFreshDraft() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        let inv = try w.issued(c, 7_500, issue: "2026-01-01", due: "2026-01-15")
        let copy = try w.ledger.duplicateInvoice(inv.id)
        #expect(copy.invoice.status == "draft" && copy.invoice.number == nil && copy.invoice.total == 7_500)
        #expect(copy.invoice.issueDay == day("2026-03-10") && copy.lines.count == 1)
    }

    @Test func anUnpaidInvoiceCanBeEmailedAgain() throws {
        let w = try World()
        let c = try w.customer()
        w.mailer.failing = true
        let inv = try w.issued(c)
        w.mailer.failing = false
        try w.ledger.updateCustomer(c.id, .init(name: c.name, email: "right@acme.example"))
        let d = try w.ledger.emailInvoice(inv.id)
        #expect(w.mailer.delivered.map(\.to) == ["right@acme.example"] && w.mailer.delivered[0].subject == "Invoice INV-0001 from Your business")
        #expect(d.events[0].detail == "Emailed to right@acme.example" && d.invoice.number == "INV-0001")
        #expect(try w.ledger.auditLog().entries[0].action == "invoice.emailed")
        #expect(failure { try w.ledger.emailInvoice(try w.draft(c).id) }?.kind == .conflict)
        try w.ledger.recordPayment(inv.id, .init(amount: 10_000))
        #expect(failure { try w.ledger.emailInvoice(inv.id) }?.message.contains("nothing to ask for") == true)
        let silent = try w.customer("No Email Ltd", email: "")
        #expect(failure { try w.ledger.emailInvoice(try w.issued(silent).id) }?.kind == .invalid)
    }

    @Test func replacingALinkClosesTheOldOne() throws {
        let w = try World()
        let c = try w.customer()
        let inv = try w.issued(c)
        let d = try w.ledger.replaceLink(inv.id)
        #expect(d.invoice.token != inv.token && d.invoice.token.count == inv.token.count && d.link.hasSuffix("/i/" + d.invoice.token))
        #expect(failure { _ = try w.ledger.publicInvoice(token: inv.token) }?.kind == .notFound)
        #expect(try w.ledger.publicInvoice(token: d.invoice.token).invoice.id == inv.id)
        let line = try #require(try w.ledger.auditLog(AuditFilter(action: "invoice.link_replaced")).entries.first)
        #expect(![line.summary, line.before, line.after].contains { $0.contains(inv.token) || $0.contains(d.invoice.token) })
        #expect(failure { try w.ledger.replaceLink(try w.draft(c).id) }?.kind == .conflict)
    }

    @Test func aMailFailureNeverLosesTheInvoice() throws {
        let w = try World()
        let c = try w.customer()
        w.mailer.failing = true
        let inv = try w.issued(c)
        #expect(inv.status == "open" && inv.number == "INV-0001")
        let out = try w.ledger.outbox()
        #expect(out.count == 1 && out[0].status == "failed" && out[0].error.contains("refused"))
        #expect(try w.ledger.invoice(inv.id).events.contains { $0.kind == "email_failed" })
    }

    @Test func survivesARestart() throws {
        let path = NSTemporaryDirectory() + "remit-test-\(UUID().uuidString).sqlite"
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        var id: Int64 = 0
        do {
            let w = try World(path: path)
            var s = w.ledger.settings
            s.businessName = "Persisted Ltd"
            try w.ledger.updateSettings(s)
            let inv = try w.issued(try w.customer(), 12_345)
            try w.ledger.recordPayment(inv.id, .init(amount: 345))
            id = inv.id
        }
        let again = try World(path: path)
        let inv = try again.ledger.invoice(id)
        #expect(inv.invoice.number == "INV-0001" && inv.invoice.balance == 12_000 && inv.payments.count == 1)
        #expect(again.ledger.settings.businessName == "Persisted Ltd" && again.ledger.settings.nextNumber == 2)
        #expect(try again.ledger.reminderRules().count == 4)
    }

    @Test func settingsAreValidated() throws {
        let w = try World()
        var s = w.ledger.settings
        s.timezone = "Mars/Olympus"
        #expect(failure { _ = try w.ledger.updateSettings(s) }?.message.contains("not a time zone") == true)
        s = w.ledger.settings; s.currency = "usd"
        #expect(failure { _ = try w.ledger.updateSettings(s) } != nil)
        s = w.ledger.settings; s.baseUrl = "ftp://example.com"
        #expect(failure { _ = try w.ledger.updateSettings(s) } != nil)
        s = w.ledger.settings; s.baseUrl = "https://pay.example.com//"
        #expect(try w.ledger.updateSettings(s).baseUrl == "https://pay.example.com")
        #expect(try w.ledger.invoice(try w.issued(try w.customer()).id).link.hasPrefix("https://pay.example.com/i/"))
    }
}

@Suite struct ReminderTests {
    private func subjects(_ w: World) throws -> [String] {
        try w.ledger.outbox().filter { $0.kind == "reminder" }.map(\.subject)
    }

    @Test func sendsEachReminderOnceOnItsDay() throws {
        let w = try World("2026-03-10")
        let inv = try w.issued(try w.customer(), 10_000, due: "2026-03-24")
        w.go("2026-03-20")
        #expect(try w.ledger.tick().remindersSent == 0)
        w.go("2026-03-21")
        #expect(try w.ledger.tick().remindersSent == 1)
        #expect(try w.ledger.tick().remindersSent == 0)
        #expect(try subjects(w) == ["Invoice INV-0001 is due on 24 March 2026"])
        w.go("2026-03-25")
        #expect(try w.ledger.tick().remindersSent == 1)
        #expect(w.mailer.delivered.last?.body.contains("$100.00") == true)
        #expect(w.mailer.delivered.last?.body.contains("/i/" + inv.token) == true)
        w.go("2026-03-31")
        #expect(try w.ledger.tick().remindersSent == 1)
        #expect(try subjects(w).first == "Reminder: invoice INV-0001 is 7 days overdue")
    }

    @Test func neverChasesAPaidOrVoidInvoice() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        let paid = try w.issued(c, 10_000, due: "2026-03-24")
        let voided = try w.issued(c, 10_000, due: "2026-03-24")
        _ = try w.draft(c, 10_000, due: "2026-03-24")
        try w.ledger.recordPayment(paid.id, .init(amount: 10_000))
        try w.ledger.voidInvoice(voided.id)
        w.go("2026-04-30")
        #expect(try w.ledger.tick() == TickResult())
    }

    @Test func afterDowntimeOnlyTheLatestReminderGoesOut() throws {
        let w = try World("2026-03-10")
        try w.issued(try w.customer(), 10_000, due: "2026-03-24")
        // Nothing ran for five weeks: "due soon", "overdue", "7 days" and "final" have all come due.
        w.go("2026-04-20")
        let r = try w.ledger.tick()
        #expect(r.remindersSent == 1 && r.remindersSkipped == 2)
        #expect(try subjects(w) == ["Final reminder: invoice INV-0001"])
        #expect(try w.ledger.tick() == TickResult())
    }

    @Test func aDueSoonNoteIsNotSentOnceOverdue() throws {
        let w = try World("2026-03-10")
        try w.issued(try w.customer(), 10_000, due: "2026-03-24")
        w.go("2026-03-25")
        let r = try w.ledger.tick()
        #expect(r.remindersSent == 1 && r.remindersSkipped == 0)
        #expect(try subjects(w) == ["Invoice INV-0001 is now overdue"])
    }

    @Test func aReminderWhoseDayHadPassedWhenTheInvoiceWentOutIsHeldBack() throws {
        let w = try World("2026-03-10")
        // Due in two days: the "three days before" reminder's day was already gone when it was issued.
        let inv = try w.issued(try w.customer(), 10_000, due: "2026-03-12")
        w.go("2026-03-11")
        #expect(try w.ledger.tick() == TickResult())
        #expect(try w.ledger.invoice(inv.id).nextReminder == UpcomingReminder(day: day("2026-03-13"), subject: "Invoice INV-0001 is now overdue"))
    }

    @Test func aCustomerWithoutEmailIsReportedOnceNotEveryMinute() throws {
        let w = try World("2026-03-10")
        let inv = try w.issued(try w.customer("Quiet Co", email: ""), 10_000, due: "2026-03-24")
        w.go("2026-03-25")
        #expect(try w.ledger.tick().remindersFailed == 1)
        #expect(try w.ledger.tick() == TickResult())
        #expect(try w.ledger.invoice(inv.id).events.first?.detail == "Reminder not sent: no email address")
    }

    @Test func deliveryFailuresRetryWithBackoffThenGiveUp() throws {
        let w = try World("2026-03-10")
        try w.issued(try w.customer(), 10_000, due: "2026-03-24")
        w.go("2026-03-25")
        w.mailer.failing = true
        #expect(try w.ledger.tick().remindersFailed == 1)
        #expect(try w.ledger.tick() == TickResult())          // inside the first hour: wait
        w.box.now += 3601
        #expect(try w.ledger.tick().remindersFailed == 1)
        w.box.now += 3601
        #expect(try w.ledger.tick() == TickResult())          // second wait is two hours
        w.box.now += 3601
        #expect(try w.ledger.tick().remindersFailed == 1)
        w.mailer.failing = false
        w.box.now += 86_400
        #expect(try w.ledger.tick() == TickResult())          // three strikes: recorded as failed, not retried forever
        #expect(try w.ledger.outbox().filter { $0.status == "failed" }.count == 3)
    }

    @Test func aRetrySucceedsWhenTheMailServerComesBack() throws {
        let w = try World("2026-03-10")
        try w.issued(try w.customer(), 10_000, due: "2026-03-24")
        w.go("2026-03-25")
        w.mailer.failing = true
        _ = try w.ledger.tick()
        w.mailer.failing = false
        w.box.now += 3601
        #expect(try w.ledger.tick().remindersSent == 1)
        #expect(try w.ledger.tick() == TickResult())
    }

    @Test func rulesAreChecked() throws {
        let w = try World()
        #expect(failure { _ = try w.ledger.createReminderRule(.init(offsetDays: 3, subject: "Hi {{customer.nmae}}", body: "x")) }?.message == "unknown merge field: {{customer.nmae}}")
        #expect(failure { _ = try w.ledger.createReminderRule(.init(offsetDays: 3, subject: "Hi", body: "Pay {{amount_due")) }?.message == "a {{ is never closed with }}")
        #expect(failure { _ = try w.ledger.createReminderRule(.init(offsetDays: 7, subject: "Hi", body: "x")) }?.kind == .conflict)
        #expect(failure { _ = try w.ledger.createReminderRule(.init(offsetDays: 400, subject: "Hi", body: "x")) } != nil)
        let rule = try w.ledger.createReminderRule(.init(offsetDays: 3, subject: "{{ invoice.number }} please", body: "{{amount_due}}"))
        _ = try w.ledger.updateReminderRule(rule.id, .init(offsetDays: 3, subject: "Later", body: "x", active: false))
        #expect(try w.ledger.reminderRules().map(\.offsetDays) == [-3, 1, 3, 7, 21])
        try w.ledger.deleteReminderRule(rule.id)
        #expect(failure { try w.ledger.deleteReminderRule(rule.id) }?.kind == .notFound)
        #expect(Template.render("{{a}} and {{ b }} and {{c}}", ["a": "1", "b": "2"]) == "1 and 2 and {{c}}")
    }

    @Test func aRuleAddedLaterNeverFollowsAFirmerReminder() throws {
        let w = try World("2026-03-01")
        let chased = try w.issued(try w.customer(), due: "2026-03-10")
        w.go("2026-03-31")                                              // 21 days late: the final reminder goes out
        #expect(try w.ledger.tick().remindersSent == 1)
        let fresh = try w.issued(try w.customer("Beta Ltd"), issue: "2026-03-20", due: "2026-04-01")
        try w.ledger.createReminderRule(.init(offsetDays: 5, subject: "A gentle nudge", body: "Hello"))
        #expect(try w.ledger.tick().remindersSent == 0)
        #expect(try w.ledger.tick().remindersSkipped == 0)              // settled once, not every minute
        #expect(try w.ledger.invoice(chased.id).events.allSatisfy { !$0.detail.contains("gentle") })
        w.go("2026-04-06")                                              // the new rule still works for everyone else
        #expect(try w.ledger.tick().remindersSent == 1)
        #expect(try w.ledger.invoice(fresh.id).events.contains { $0.detail.contains("gentle") })
    }

    @Test func theNextReminderShownIsTheOneThatIsSent() throws {
        let w = try World("2026-03-01")
        let inv = try w.issued(try w.customer(), due: "2026-03-10")
        /// What the invoice page promises, checked against what then goes out on that day.
        func promised(_ on: String, _ subject: String) throws {
            let next = try #require(try w.ledger.invoice(inv.id).nextReminder)
            #expect(next.day == day(on) && next.subject == subject)
            w.go(on)
            #expect(try w.ledger.tick().remindersSent == 1)
            #expect(w.mailer.delivered.last?.subject == subject)
        }
        try promised("2026-03-07", "Invoice INV-0001 is due on 10 March 2026")
        w.go("2026-03-09")
        // Held past the first two late notices: when the hold ends, the later of them goes out that day.
        try w.ledger.pauseReminders(inv.id, until: day("2026-03-20"))
        try promised("2026-03-20", "Reminder: invoice INV-0001 is 10 days overdue")
        try promised("2026-03-31", "Final reminder: invoice INV-0001")
        #expect(try w.ledger.invoice(inv.id).nextReminder == nil)
    }

    @Test func textWithANullCharacterIsRefusedRatherThanCutShort() throws {
        let w = try World("2026-03-01")
        #expect(failure { _ = try w.customer("Acme\0 Holdings") }?.kind == .invalid)
        #expect(try w.ledger.customers(includeArchived: true).isEmpty)
        #expect(try w.customer("Acme").name == "Acme")
    }

    @Test func aReminderThatHadNoAddressGoesOutOnceThereIsOne() throws {
        let w = try World("2026-03-01")
        let acme = try w.customer(email: "")
        let inv = try w.issued(acme, 10_000, due: "2026-03-10")
        for d in ["2026-03-07", "2026-03-11", "2026-03-17"] { w.go(d); #expect(try w.ledger.tick().remindersFailed == 1) }
        w.go("2026-03-19")
        #expect(try w.ledger.tick() == TickResult())
        try w.ledger.updateCustomer(acme.id, .init(name: acme.name, email: "", address: "1 New Street"))
        #expect(try w.ledger.tick() == TickResult())
        try w.ledger.updateCustomer(acme.id, .init(name: acme.name, email: "pay@acme.example"))
        let caughtUp = try w.ledger.tick()
        #expect(caughtUp.remindersSent == 1 && caughtUp.remindersSkipped == 1)      // the "due soon" note is moot by now
        #expect(w.mailer.delivered.last?.subject == "Reminder: invoice INV-0001 is 9 days overdue")
        // One that did arrive is not sent again because the address changes afterwards.
        try w.ledger.updateCustomer(acme.id, .init(name: acme.name, email: "accounts@acme.example"))
        #expect(try w.ledger.tick() == TickResult())
        #expect(try w.reload(inv).status == "open")
    }

    @Test func remindersWaitForTheHourWhereTheBusinessIs() throws {
        let w = try World("2026-07-01")
        var s = w.ledger.settings
        s.timezone = "America/New_York"                                  // four hours behind UTC in July
        s.remindFromHour = 9
        try w.ledger.updateSettings(s)
        let inv = try w.issued(try w.customer(), due: "2026-07-10")
        let midnight = Int64(day("2026-07-11").n) * 86_400 + 4 * 3600    // the first second of 11 July in New York
        w.box.now = midnight - 86_400 * 4 + 12 * 3600
        #expect(try w.ledger.tick().remindersSent == 1)                  // three days before, at noon
        w.box.now = midnight
        #expect(try w.reload(inv).state == "overdue" && (try w.ledger.tick()) == TickResult())
        w.box.now = midnight + 9 * 3600 - 1
        #expect(try w.ledger.tick() == TickResult())
        #expect(try w.ledger.tick(byHand: true).remindersSent == 1)      // someone pressed "Run now"
        w.box.now = midnight + 86_400 * 6 + 9 * 3600
        #expect(try w.ledger.tick().remindersSent == 1)
        s.remindFromHour = 24
        #expect(failure { try w.ledger.updateSettings(s) }?.kind == .invalid)
    }

    @Test func anInactiveRuleIsNotSent() throws {
        let w = try World("2026-03-10")
        try w.issued(try w.customer(), 10_000, due: "2026-03-24")
        for rule in try w.ledger.reminderRules() {
            _ = try w.ledger.updateReminderRule(rule.id, .init(offsetDays: rule.offsetDays, subject: rule.subject, body: rule.body, active: false))
        }
        w.go("2026-04-30")
        #expect(try w.ledger.tick() == TickResult())
    }
}

@Suite struct PurchaseOrderTests {
    @Test func aPurchaseOrderNumberTravelsWithTheInvoice() throws {
        let w = try World()
        let c = try w.customer()
        let line = [LineInput(description: "Work", qtyMilli: 1000, unitMinor: 5_000, taxBp: 0)]
        let d = try w.ledger.createInvoice(.init(customerId: c.id, lines: line, poNumber: "  PO-88213 "))
        #expect(d.invoice.poNumber == "PO-88213")
        #expect(try w.ledger.updateInvoice(d.invoice.id, .init(customerId: c.id, lines: line, poNumber: "PO-88214")).invoice.poNumber == "PO-88214")
        let sent = try w.ledger.sendInvoice(d.invoice.id).invoice
        #expect(try w.ledger.invoices(search: "88214").map(\.id) == [sent.id])
        #expect(API(ledger: w.ledger).handle(HTTPRequest(method: "GET", path: "/i/" + sent.token))?.text.contains("<span>PO number</span><b>PO-88214</b>") == true)
        #expect(CSV.parse(try w.ledger.exportInvoicesCSV())[1].last == "PO-88214")
        #expect(try w.ledger.duplicateInvoice(sent.id).invoice.poNumber == "")      // a new order needs its own number
        #expect(failure { _ = try w.ledger.createInvoice(.init(customerId: c.id, lines: line, poNumber: String(repeating: "9", count: 61))) } != nil)
        #expect(failure { _ = try w.ledger.createInvoice(.init(customerId: c.id, lines: line, poNumber: "a\nb")) } != nil)
        #expect(try w.ledger.createInvoice(.init(customerId: c.id, lines: line)).invoice.poNumber == "")
    }

    @Test func booksFromAnOlderVersionAreUpgradedInPlace() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remit-test-" + UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/remit.sqlite"
        var number: String?
        do {
            let old = try Ledger(path: path)
            let c = try old.createCustomer(.init(name: "Acme Ltd", email: "ap@acme.example"))
            let d = try old.createInvoice(.init(customerId: c.id, lines: [LineInput(description: "Work", qtyMilli: 1000, unitMinor: 5_000, taxBp: 0)]))
            number = try old.sendInvoice(d.invoice.id).invoice.number
            // Put the file back to how version 1 left it.
            try rewind(old.db, to: 1)
        }
        let upgraded = try Ledger(path: path)
        let inv = try upgraded.invoices()[0]
        #expect(inv.number == number && inv.poNumber == "" && inv.remindersPausedUntil == nil && inv.total == 5_000)
        #expect(try upgraded.db.scalar("PRAGMA user_version") == Ledger.schemaVersion && (try upgraded.learnedPayers()).isEmpty)
        #expect(try upgraded.auditLog().total == 0)
    }
}

@Suite struct ReminderPreviewTests {
    @Test func aPreviewUsesTheInvoiceMostInNeedOfChasing() throws {
        let w = try World("2026-03-01")
        let sample = try w.ledger.previewReminder(subject: "Invoice {{invoice.number}}", body: "Hi {{customer.name}}, {{amount_due}} is {{days_overdue}} days late.")
        #expect(sample.sample && sample.invoiceNumber == nil && sample.subject == "Invoice INV-0001" && sample.body == "Hi Sample Customer, $1,250.00 is 7 days late.")
        try w.issued(try w.customer("Newer Co"), 900, issue: "2026-03-01", due: "2026-03-20")
        let old = try w.issued(try w.customer("Acme Ltd"), 5_000, issue: "2026-03-01", due: "2026-03-10")
        w.go("2026-03-15")
        let real = try w.ledger.previewReminder(subject: "Invoice {{invoice.number}}", body: "Hi {{customer.name}}, {{amount_due}} is {{days_overdue}} days late.")
        #expect(real == ReminderPreview(subject: "Invoice \(old.number!)", body: "Hi Acme Ltd, $50.00 is 5 days late.", recipient: "ap@acme.example", invoiceNumber: old.number, sample: false))
        // Written for three weeks late, it reads as it will then; written for before the due date, nothing is late.
        #expect(try w.ledger.previewReminder(subject: "s", body: "{{days_overdue}}", offsetDays: 21).body == "21")
        #expect(try w.ledger.previewReminder(subject: "s", body: "{{days_overdue}}", offsetDays: -3).body == "0")
        #expect(w.mailer.delivered.count == 2)                                 // the two invoice emails: a preview sends nothing
        #expect(failure { _ = try w.ledger.previewReminder(subject: "x", body: "{{custmer.name}}") }?.message == "unknown merge field: {{custmer.name}}")
        let api = API(ledger: w.ledger)
        let r = api.handle(HTTPRequest(method: "POST", path: "/api/reminders/preview", body: Data(#"{"subject":"Due {{due_date}}","body":"b"}"#.utf8)))
        #expect(r?.status == 200 && r?.text.contains("Due 10 March 2026") == true)
    }
}

@Suite struct PauseTests {
    @Test func aPromiseToPayHoldsTheReminders() throws {
        let w = try World("2026-03-01")
        let inv = try w.issued(try w.customer(), 5_000, issue: "2026-03-01", due: "2026-03-10")
        w.go("2026-03-11")
        #expect(try w.ledger.tick().remindersSent == 1)                       // 1 day after
        let held = try w.ledger.pauseReminders(inv.id, until: day("2026-04-05"))
        #expect(held.invoice.remindersPausedUntil == day("2026-04-05") && held.invoice.state == "overdue")
        // Both remaining rules fall inside the hold, so the later one is what goes out when it ends.
        #expect(held.nextReminder == UpcomingReminder(day: day("2026-04-05"), subject: "Final reminder: invoice INV-0001"))
        w.go("2026-03-17")
        #expect(try w.ledger.tick() == TickResult())                          // 7 days after: held
        w.go("2026-04-04")
        #expect(try w.ledger.tick() == TickResult())                          // 21 days after: still held
        w.go("2026-04-05")
        let after = try w.ledger.tick()                                       // the hold ends: one message, not two
        #expect(after.remindersSent == 1 && after.remindersSkipped == 1)
        #expect(w.mailer.delivered.last?.subject.hasPrefix("Final reminder") == true)
        #expect(try w.reload(inv).remindersPausedUntil == nil)
    }

    @Test func resumingEarlyAndTheLimits() throws {
        let w = try World("2026-03-01")
        let inv = try w.issued(try w.customer(), 5_000, issue: "2026-03-01", due: "2026-03-10")
        w.go("2026-03-12")
        #expect(failure { _ = try w.ledger.pauseReminders(inv.id, until: day("2026-03-12")) }?.message == "choose a day after today")
        #expect(failure { _ = try w.ledger.pauseReminders(inv.id, until: day("2026-07-01")) }?.message.contains("90 days") == true)
        _ = try w.ledger.pauseReminders(inv.id, until: day("2026-03-30"))
        #expect(try w.ledger.tick() == TickResult())
        let resumed = try w.ledger.pauseReminders(inv.id, until: nil)
        #expect(resumed.invoice.remindersPausedUntil == nil && resumed.events.contains { $0.kind == "reminders_resumed" })
        #expect(try w.ledger.tick().remindersSent == 1)
        try w.ledger.recordPayment(inv.id, .init(amount: 5_000))
        #expect(failure { _ = try w.ledger.pauseReminders(inv.id, until: day("2026-03-30")) }?.kind == .conflict)
    }
}

@Suite struct ScheduleTests {
    private func retainer(_ w: World, _ c: Customer, next: String, interval: String = "monthly", end: String? = nil, auto: Bool = true) throws -> Schedule {
        try w.ledger.createSchedule(.init(customerId: c.id, name: "Retainer", interval: interval, nextDay: day(next), endDay: end.map(day),
                                          termsDays: 14, autoSend: auto, lines: [w.line(50_000, tax: 2000)]))
    }

    @Test func aScheduleIsCheckedAsStrictlyAsTheInvoicesItCreates() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        func input(description: String = "Retainer", notes: String? = nil) -> ScheduleInput {
            .init(customerId: c.id, name: "Retainer", interval: "monthly", nextDay: day("2026-03-15"),
                  lines: [LineInput(description: description, qtyMilli: 1000, unitMinor: 50_000)], notes: notes)
        }
        // An invoice refuses these, so a schedule holding them could never bill: every run would fail on it.
        #expect(failure { _ = try w.ledger.createSchedule(input(description: String(repeating: "x", count: 501))) }?.message.contains("line 1") == true)
        #expect(failure { _ = try w.ledger.createSchedule(input(notes: String(repeating: "x", count: 2001))) }?.message.contains("notes") == true)
        let s = try w.ledger.createSchedule(input(description: "  Retainer \n", notes: " Thank you \n"))
        #expect(s.lines[0].description == "Retainer" && s.notes == "Thank you")
        #expect(failure { _ = try w.ledger.updateSchedule(s.id, input(notes: String(repeating: "x", count: 2001))) } != nil)
        w.go("2026-03-15")
        #expect(try w.ledger.tick().invoicesGenerated == 1)
    }

    @Test func oneScheduleThatCannotBillDoesNotStopTheRest() throws {
        let w = try World("2026-03-01")
        let acme = try w.customer()
        let owed = try w.issued(acme, due: "2026-03-09")
        let bad = try retainer(w, acme, next: "2026-03-10")
        let good = try retainer(w, try w.customer("Globex", email: "ap@globex.example"), next: "2026-03-10")
        // A row saved by a build that did not check notes: every invoice made from it is refused.
        try w.ledger.db.run("UPDATE schedules SET notes = ? WHERE id = ?", [.text(String(repeating: "x", count: 2001)), .int(bad.id)])
        w.go("2026-03-10")
        let result = try w.ledger.tick()
        #expect(result.invoicesGenerated == 1 && result.remindersSent == 1)       // Globex is billed and the overdue invoice is chased
        #expect(try w.ledger.invoices().map(\.customerName).sorted() == ["Acme Ltd", "Globex"])
        #expect(try w.ledger.schedule(good.id).nextDay == day("2026-04-10"))
        let paused = try w.ledger.schedule(bad.id)
        #expect(!paused.active && paused.nextDay == day("2026-03-10") && paused.generated == 0)
        let note = try w.ledger.auditLog(AuditFilter(action: "schedule.paused")).entries
        #expect(note.count == 1 && note[0].actor == "automation" && note[0].summary.contains("notes can be 2,000 characters"))
        #expect(paused.stoppedBecause == "its invoice could not be created (notes can be 2,000 characters at most)")
        #expect(try w.ledger.schedule(good.id).stoppedBecause == nil)
        let fixed = ScheduleInput(customerId: acme.id, name: "Retainer", interval: "monthly", nextDay: day("2026-04-10"), lines: [w.line(1_000)], active: false)
        #expect(try w.ledger.updateSchedule(bad.id, fixed).stoppedBecause == nil)         // paused by a person now, not stopped
        // The number the failed invoice would have taken was not used up.
        #expect(try w.ledger.invoices().compactMap(\.number).sorted() == [owed.number!, "INV-0002"])
        #expect(try w.ledger.tick() == TickResult())
    }

    @Test func billsOnTheDayAndNotBefore() throws {
        let w = try World("2026-03-10")
        let s = try retainer(w, try w.customer(), next: "2026-03-15")
        #expect(s.amount == 60_000)
        #expect(try w.ledger.tick().invoicesGenerated == 0)
        w.go("2026-03-15")
        #expect(try w.ledger.tick().invoicesGenerated == 1)
        #expect(try w.ledger.tick().invoicesGenerated == 0)
        let inv = try w.ledger.invoices()[0]
        #expect(inv.number == "INV-0001" && inv.state == "sent" && inv.total == 60_000 && inv.dueDay == day("2026-03-29") && inv.scheduleId == s.id)
        #expect(try w.ledger.schedule(s.id).nextDay == day("2026-04-15"))
        #expect(w.mailer.delivered.count == 1)
    }

    @Test func catchesUpEachMissedPeriodWithItsOwnDate() throws {
        let w = try World("2026-01-31")
        let s = try retainer(w, try w.customer(), next: "2026-01-31")
        w.go("2026-04-02")
        #expect(try w.ledger.tick().invoicesGenerated == 3)
        #expect(try w.ledger.invoices().map(\.issueDay).sorted() == [day("2026-01-31"), day("2026-02-28"), day("2026-03-31")])
        let after = try w.ledger.schedule(s.id)
        #expect(after.nextDay == day("2026-04-30") && after.generated == 3 && after.active)
    }

    @Test func otherIntervals() throws {
        let w = try World("2026-03-02")
        let c = try w.customer()
        let weekly = try retainer(w, c, next: "2026-03-02", interval: "weekly")
        let quarterly = try retainer(w, c, next: "2026-03-02", interval: "quarterly")
        let yearly = try retainer(w, c, next: "2026-03-02", interval: "yearly")
        _ = try w.ledger.tick()
        #expect(try w.ledger.schedule(weekly.id).nextDay == day("2026-03-09"))
        #expect(try w.ledger.schedule(quarterly.id).nextDay == day("2026-06-02"))
        #expect(try w.ledger.schedule(yearly.id).nextDay == day("2027-03-02"))
        #expect(failure { _ = try retainer(w, c, next: "2026-03-02", interval: "fortnightly") } != nil)
    }

    @Test func stopsAtItsEndDate() throws {
        let w = try World("2026-01-10")
        let s = try retainer(w, try w.customer(), next: "2026-01-10", end: "2026-02-20")
        w.go("2026-06-01")
        #expect(try w.ledger.tick().invoicesGenerated == 2)
        #expect(try w.ledger.schedule(s.id).active == false)
        #expect(try w.ledger.tick().invoicesGenerated == 0)
    }

    @Test func aMistypedStartDateCannotFloodACustomer() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        #expect(failure { _ = try retainer(w, c, next: "2016-03-10", interval: "weekly") }?.message.contains("check the year") == true)
        let s = try retainer(w, c, next: "2025-12-10")                   // last quarter, billed late on purpose
        #expect(try w.ledger.tick().invoicesGenerated == 4)
        let typo = ScheduleInput(customerId: c.id, name: "Retainer", interval: "monthly", nextDay: day("2016-04-10"), lines: [w.line(1_000)])
        #expect(failure { _ = try w.ledger.updateSchedule(s.id, typo) }?.kind == .invalid)
    }

    @Test func aLongGapIsCaughtUpInBatches() throws {
        let w = try World("2026-03-10")
        let s = try retainer(w, try w.customer(), next: "2026-03-10", interval: "weekly")
        w.go("2027-03-08")                                               // 52 Tuesdays later the server is switched back on
        #expect(try w.ledger.tick().invoicesGenerated == 36)
        #expect(try w.ledger.tick().invoicesGenerated == 16)
        #expect(try w.ledger.tick().invoicesGenerated == 0)
        #expect(try w.ledger.schedule(s.id).nextDay == day("2027-03-09"))
    }

    @Test func aWeeklyScheduleMadeMonthlyBillsOnItsNextDate() throws {
        let w = try World("2026-03-31")
        let c = try w.customer()
        let s = try retainer(w, c, next: "2026-03-31", interval: "weekly")
        _ = try w.ledger.tick()                                          // next is Tuesday 7 April
        _ = try w.ledger.updateSchedule(s.id, .init(customerId: c.id, name: "Retainer", interval: "monthly", nextDay: day("2026-04-07"), lines: [w.line(1_000)]))
        w.go("2026-04-07"); _ = try w.ledger.tick()
        #expect(try w.ledger.schedule(s.id).nextDay == day("2026-05-07"))      // not 31 May, the day the weekly run began
    }

    @Test func aPausedScheduleDoesNotBillThePauseWhenItResumes() throws {
        let w = try World("2026-01-31")
        let c = try w.customer()
        let s = try retainer(w, c, next: "2026-01-31")
        _ = try w.ledger.tick()                                          // January is billed; next is 28 February
        func set(_ active: Bool, end: String? = nil) throws -> Schedule {
            try w.ledger.updateSchedule(s.id, .init(customerId: c.id, name: "Retainer", interval: "monthly", nextDay: day("2026-02-28"),
                                                    endDay: end.map(day), lines: [w.line(1_000)], active: active))
        }
        _ = try set(false)
        w.go("2026-07-15")
        #expect(try w.ledger.tick().invoicesGenerated == 0)
        #expect(failure { _ = try set(true, end: "2026-04-15") }?.message.contains("ended on 15 April 2026") == true)
        #expect(try set(true).nextDay == day("2026-06-30"))
        #expect(try w.ledger.tick().invoicesGenerated == 1)              // June only, not February to June
        #expect(try w.ledger.schedule(s.id).nextDay == day("2026-07-31"))
    }

    @Test func resumingBeforeTheNextDateChangesNothing() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        let s = try retainer(w, c, next: "2026-03-20")
        let input = { (active: Bool) in ScheduleInput(customerId: c.id, name: "Retainer", interval: "monthly", nextDay: day("2026-03-20"), lines: [w.line(1_000)], active: active) }
        _ = try w.ledger.updateSchedule(s.id, input(false))
        #expect(try w.ledger.updateSchedule(s.id, input(true)).nextDay == day("2026-03-20"))
    }

    @Test func aCustomersCurrencyCannotChangeUnderASchedule() throws {
        let w = try World()
        let c = try w.customer()
        let s = try retainer(w, c, next: "2026-04-01")
        #expect(failure { _ = try w.ledger.updateCustomer(c.id, .init(name: c.name, currency: "JPY")) }?.message.contains("recurring schedule") == true)
        #expect(try w.ledger.updateCustomer(c.id, .init(name: "Renamed", currency: "USD")).name == "Renamed")
        try w.ledger.deleteSchedule(s.id)
        #expect(try w.ledger.updateCustomer(c.id, .init(name: c.name, currency: "JPY")).currency == "JPY")
    }

    @Test func aStandingPurchaseOrderIsOnEveryInvoice() throws {
        let w = try World("2026-03-01")
        let c = try w.customer()
        var input = ScheduleInput(customerId: c.id, name: "Retainer", interval: "monthly", nextDay: day("2026-03-01"), lines: [w.line(5_000)], poNumber: " PO-7781 ")
        let s = try w.ledger.createSchedule(input)
        #expect(s.poNumber == "PO-7781")
        try w.ledger.tick(); w.go("2026-04-01"); try w.ledger.tick()
        #expect(try w.ledger.invoices().map(\.poNumber) == ["PO-7781", "PO-7781"])
        input.nextDay = try w.ledger.schedule(s.id).nextDay
        input.poNumber = "PO-9000\nsecond line"
        #expect(failure { try w.ledger.updateSchedule(s.id, input) }?.message.contains("purchase order") == true)
        input.poNumber = "PO-9000"
        #expect(try w.ledger.updateSchedule(s.id, input).poNumber == "PO-9000")
    }

    @Test func canLeaveDraftsForReview() throws {
        let w = try World("2026-03-10")
        _ = try retainer(w, try w.customer(), next: "2026-03-10", auto: false)
        _ = try w.ledger.tick()
        #expect(try w.ledger.invoices()[0].state == "draft")
        #expect(w.mailer.delivered.isEmpty)
    }

    @Test func issuesWithoutEmailWhenThereIsNoAddress() throws {
        let w = try World("2026-03-10")
        _ = try retainer(w, try w.customer("Quiet Co", email: ""), next: "2026-03-10")
        #expect(try w.ledger.tick().invoicesGenerated == 1)
        #expect(try w.ledger.invoices()[0].state == "sent")
        #expect(try w.ledger.outbox().isEmpty)
    }

    @Test func archivingACustomerPausesTheirSchedules() throws {
        let w = try World("2026-03-10")
        let c = try w.customer()
        let s = try retainer(w, c, next: "2026-03-10")
        _ = try w.ledger.tick()
        try w.ledger.recordPayment(try w.ledger.invoices()[0].id, .init(amount: 60_000))
        #expect(try w.ledger.removeCustomer(c.id) == "archived")
        w.go("2026-06-10")
        #expect(try w.ledger.tick().invoicesGenerated == 0)
        #expect(try w.ledger.schedule(s.id).active == false)
    }

    @Test func editingKeepsOrMovesTheAnchor() throws {
        let w = try World("2026-01-31")
        let c = try w.customer()
        let s = try retainer(w, c, next: "2026-01-31")
        _ = try w.ledger.tick()   // next is now 28 Feb, anchored to the 31st
        let same = ScheduleInput(customerId: c.id, name: "Renamed", interval: "monthly", nextDay: day("2026-02-28"), lines: [w.line(1_000)])
        _ = try w.ledger.updateSchedule(s.id, same)
        w.go("2026-02-28"); _ = try w.ledger.tick()
        #expect(try w.ledger.schedule(s.id).nextDay == day("2026-03-31"))
        let moved = ScheduleInput(customerId: c.id, name: "Renamed", interval: "monthly", nextDay: day("2026-03-15"), lines: [w.line(1_000)])
        _ = try w.ledger.updateSchedule(s.id, moved)
        w.go("2026-03-15"); _ = try w.ledger.tick()
        #expect(try w.ledger.schedule(s.id).nextDay == day("2026-04-15"))
    }
}
