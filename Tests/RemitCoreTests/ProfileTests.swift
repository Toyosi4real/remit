import Foundation
import Testing
@testable import RemitCore

@Suite struct ProfileTests {
    /// The settings record exactly as a build from before the tax number wrote it.
    static let olderSettings = #"{"businessName":"Harbour & Pine Studio","businessAddress":"2 Pine Quay\nLiverpool","businessEmail":"accounts@harbour.example","currency":"GBP","timezone":"Europe/London","numberPrefix":"HP-","nextNumber":57,"defaultTermsDays":21,"defaultTaxBp":2000,"baseUrl":"http://127.0.0.1:7900","paymentInstructions":"Pay by bank transfer.","sendReceipts":false}"#

    @Test func settingsFromBeforeTheTaxNumberAreUpgradedInPlace() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/remit.sqlite"
        var invoiceId: Int64 = 0
        do {
            let w = try World(path: path)
            invoiceId = try w.issued(try w.customer(), 9_000).id
            // Back to version 4: no audit log, and settings without the newer field.
            try rewind(w.ledger.db, to: 4)
            try w.ledger.db.run("UPDATE settings SET value = ? WHERE key = 'settings'", [.text(ProfileTests.olderSettings)])
        }
        let w = try World(path: path)
        #expect(try w.ledger.db.scalar("PRAGMA user_version") == Ledger.schemaVersion)
        var expected = Settings()
        expected.businessName = "Harbour & Pine Studio"; expected.businessAddress = "2 Pine Quay\nLiverpool"
        expected.businessEmail = "accounts@harbour.example"; expected.currency = "GBP"; expected.timezone = "Europe/London"
        expected.numberPrefix = "HP-"; expected.nextNumber = 57; expected.defaultTermsDays = 21; expected.defaultTaxBp = 2000
        expected.paymentInstructions = "Pay by bank transfer."; expected.sendReceipts = false
        expected.remindFromHour = 0                                  // it sent from midnight before there was a choice
        #expect(w.ledger.settings == expected && w.ledger.settings.taxNumber == "")
        // The stored record itself now carries the field, not only the copy in memory.
        let stored = try w.ledger.db.one("SELECT value FROM settings WHERE key = 'settings'")!.text("value")
        #expect(stored.contains("\"taxNumber\":\"\"") && stored.contains("\"nextNumber\":57"))
        #expect(try w.ledger.invoice(invoiceId).invoice.number == "INV-0001")
        // The upgrade is not a change anyone made, so it is not in the log; the first real edit is.
        #expect(try w.ledger.auditLog().total == 0)
        var p = w.ledger.profile
        p.taxNumber = "GB 123 4567 89"
        try w.ledger.updateProfile(p)
        #expect(try World(path: path).ledger.settings.taxNumber == "GB 123 4567 89")
        #expect(try w.ledger.sendInvoice(try w.draft(try w.customer("Second Ltd")).id).invoice.number == "HP-0057")
    }

    @Test func booksThatNeverSavedSettingsUpgradeToo() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        do {
            let old = try Ledger(path: dir + "/remit.sqlite")
            try rewind(old.db, to: 5)
            #expect(try old.db.scalar("SELECT COUNT(*) FROM settings") == 0)
        }
        let w = try World(path: dir + "/remit.sqlite")
        #expect(try w.ledger.db.scalar("PRAGMA user_version") == Ledger.schemaVersion && w.ledger.settings == Settings())
    }

    @Test func theProfileIsValidated() throws {
        let w = try World()
        func refused(_ edit: (inout BusinessProfile) -> Void) -> String? {
            var p = w.ledger.profile
            edit(&p)
            return failure { try w.ledger.updateProfile(p) }?.message
        }
        #expect(refused { $0.businessName = "   " } == "business name is required (120 characters at most)")
        #expect(refused { $0.businessName = String(repeating: "x", count: 121) } != nil)
        #expect(refused { $0.businessName = "Two\nLines" } == "business name must be one line")
        #expect(refused { $0.businessAddress = String(repeating: "x", count: 501) } == "business address can be 500 characters at most")
        #expect(refused { $0.businessEmail = "not an email" } == "business email is not an email address")
        #expect(refused { $0.taxNumber = String(repeating: "9", count: 41) } == "tax number is one line of 40 characters at most")
        #expect(refused { $0.taxNumber = "GB123\nGB456" } == "tax number is one line of 40 characters at most")
        #expect(refused { $0.paymentInstructions = String(repeating: "x", count: 1001) } == "payment instructions can be 1,000 characters at most")
        #expect(refused { $0.defaultTermsDays = -1 } == "payment terms must be 0 to 365 days")
        #expect(refused { $0.defaultTermsDays = 366 } != nil)
        #expect(refused { $0.currency = "pounds" } == "currency must be a three-letter code like USD")
        #expect(refused { $0.numberPrefix = "INV 2026-" } == "number prefix must be at most 12 characters with no spaces")
        #expect(refused { $0.nextNumber = 0 } == "next number must be 1 or more")
        #expect(try w.ledger.auditLog().total == 0 && w.ledger.settings == Settings())       // nothing refused was saved or logged

        var p = w.ledger.profile
        p.businessName = "  Northwind Traders "; p.businessAddress = " 1 Dock Road\nBristol\n"; p.taxNumber = " GB 123 4567 89 "
        p.paymentInstructions = "Pay to sort code 00-00-00.\n"; p.defaultTermsDays = 30; p.currency = "GBP"; p.numberPrefix = "NW-"; p.nextNumber = 100
        let saved = try w.ledger.updateProfile(p)
        #expect(saved.businessName == "Northwind Traders" && saved.businessAddress == "1 Dock Road\nBristol" && saved.taxNumber == "GB 123 4567 89")
        #expect(saved.paymentInstructions == "Pay to sort code 00-00-00." && w.ledger.profile == saved)
        // What the profile does not cover is left alone.
        #expect(w.ledger.settings.timezone == "UTC" && w.ledger.settings.baseUrl == Settings().baseUrl && w.ledger.settings.sendReceipts)
        let entry = try w.ledger.auditLog().entries[0]
        #expect(entry.action == "settings.changed" && entry.after.contains("tax number: GB 123 4567 89") && entry.before.contains("tax number: (empty)"))

        // The profile's defaults reach new customers and the next invoice.
        let c = try w.ledger.createCustomer(.init(name: "Acme Ltd", email: "ap@acme.example"))
        #expect(c.currency == "GBP" && c.termsDays == 30)
        let inv = try w.ledger.sendInvoice(try w.draft(c).id).invoice
        #expect(inv.number == "NW-0100" && inv.dueDay == inv.issueDay.adding(days: 30))
        // A number already given out cannot be handed out again.
        #expect(refused { $0.nextNumber = 100 } == "NW-0100 has already been used")
    }

    @Test func theProfileIsPrintedOnTheInvoiceACustomerSees() throws {
        let w = try World()
        let inv = try w.issued(try w.customer())
        let api = API(ledger: w.ledger)
        let plain = api.handle(HTTPRequest(method: "GET", path: "/i/" + inv.token))!.text
        #expect(!plain.contains("Tax number"))                      // nothing is printed until a number is set
        var p = w.ledger.profile
        p.businessName = "Northwind & Co"; p.businessAddress = "1 Dock Road\nBristol"; p.taxNumber = "GB <123>"
        p.paymentInstructions = "Sort code 00-00-00\nAccount 00000000"
        try w.ledger.updateProfile(p)
        // Where to pay is current on every unpaid invoice; who it is from is fixed when it is issued.
        let first = api.handle(HTTPRequest(method: "GET", path: "/i/" + inv.token))!.text
        #expect(first.contains("Sort code 00-00-00<br>Account 00000000") && !first.contains("Northwind"))
        let next = try w.issued(try w.customer("Second Ltd"))
        let page = api.handle(HTTPRequest(method: "GET", path: "/i/" + next.token))!.text
        #expect(page.contains("<div class=\"biz\">Northwind &amp; Co</div>") && page.contains("1 Dock Road<br>Bristol"))
        #expect(page.contains("<div class=\"addr tax\">Tax number GB &lt;123&gt;</div>"))
        #expect(page.contains("<h2>How to pay</h2><p>Sort code 00-00-00<br>Account 00000000</p><p>Reference: <b>INV-0002</b></p>"))
        #expect(page.contains("<title>Invoice INV-0002 · Northwind &amp; Co</title>"))
    }

    @Test func theProfileIsReadAndSavedOverHTTP() throws {
        let w = try World()
        let api = API(ledger: w.ledger, key: "s3cret-key-s3cret")
        func call(_ method: String, _ body: String? = nil, key: String? = "s3cret-key-s3cret") -> HTTPResponse? {
            api.handle(HTTPRequest(method: method, path: "/api/admin/profile", headers: key.map { ["authorization": "Bearer " + $0] } ?? [:], body: Data((body ?? "").utf8)))
        }
        func object(_ r: HTTPResponse?) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r?.body ?? Data())) as? [String: Any] ?? [:] }
        #expect(call("GET", key: nil)?.status == 401 && call("PUT", "{}", key: nil)?.status == 401)
        let current = object(call("GET"))
        #expect(current["businessName"] as? String == "Your business" && current["taxNumber"] as? String == "" && current["nextNumber"] as? Int == 1)
        #expect(current["timezone"] == nil && current.count == 9)
        var next = current
        next["businessName"] = "Northwind"; next["taxNumber"] = "DE 811 569 869"; next["defaultTermsDays"] = 45
        let saved = call("PUT", String(decoding: try JSONSerialization.data(withJSONObject: next), as: UTF8.self))
        #expect(saved?.status == 200 && object(saved)["taxNumber"] as? String == "DE 811 569 869")
        #expect(w.ledger.settings.businessName == "Northwind" && w.ledger.settings.defaultTermsDays == 45)
        #expect(try w.ledger.auditLog().entries.first?.actor == "console")
        next["currency"] = "euro"
        let bad = call("PUT", String(decoding: try JSONSerialization.data(withJSONObject: next), as: UTF8.self))
        #expect(bad?.status == 400 && object(bad)["error"] as? String == "currency must be a three-letter code like USD")
        #expect(object(call("PUT", #"{"businessName":"Only a name"}"#))["error"] as? String == "“businessAddress” is required")
        #expect(w.ledger.settings.businessName == "Northwind")
        // The older settings route keeps working, with or without the new field.
        let old = api.handle(HTTPRequest(method: "PUT", path: "/api/settings", headers: ["authorization": "Bearer s3cret-key-s3cret"], body: Data(ProfileTests.olderSettings.utf8)))
        #expect(old?.status == 200 && w.ledger.settings.numberPrefix == "HP-" && w.ledger.settings.taxNumber == "")
    }
}
