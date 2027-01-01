import Foundation
import Testing
@testable import RemitCore

@Suite struct APITests {
    private func call(_ api: some Answers, _ method: String, _ path: String, _ body: String? = nil, key: String? = nil, query: [String: String] = [:]) -> HTTPResponse? {
        api.handle(HTTPRequest(method: method, path: path, query: query, headers: key.map { ["authorization": "Bearer " + $0] } ?? [:], body: Data((body ?? "").utf8)))
    }
    private func object(_ r: HTTPResponse?) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: r?.body ?? Data())) as? [String: Any] ?? [:]
    }

    @Test func createsIssuesAndPaysAnInvoiceOverHTTP() throws {
        let w = try World()
        let api = API(ledger: w.ledger)
        let c = call(api, "POST", "/api/customers", #"{"name":"Acme Ltd","email":"ap@acme.example","currency":"USD"}"#)
        #expect(c?.status == 201)
        let cid = object(c)["id"] as! Int
        let created = call(api, "POST", "/api/invoices", #"{"customerId":\#(cid),"dueDay":"2026-03-31","lines":[{"description":"Design","qtyMilli":2500,"unitMinor":8000,"taxBp":1000}],"discount":{"kind":"percent","value":500}}"#)
        #expect(created?.status == 201)
        let inv = object(created)["invoice"] as! [String: Any]
        #expect(inv["total"] as? Int == 20_900 && inv["state"] as? String == "draft" && inv["number"] == nil)   // 200.00 - 10.00 + 19.00
        let id = inv["id"] as! Int
        #expect((object(call(api, "POST", "/api/invoices/\(id)/send"))["invoice"] as? [String: Any])?["number"] as? String == "INV-0001")
        #expect(call(api, "POST", "/api/invoices/\(id)/payments", #"{"amount":20900}"#)?.status == 201)
        #expect((object(call(api, "GET", "/api/invoices/\(id)"))["invoice"] as? [String: Any])?["state"] as? String == "paid")
        #expect(object(call(api, "GET", "/api/overview"))["business"] as? String == "Your business")
    }

    @Test func explainsBadRequests() throws {
        let w = try World()
        let api = API(ledger: w.ledger)
        let c = try w.customer()
        func error(_ method: String, _ path: String, _ body: String? = nil) -> (Int, String) {
            let r = call(api, method, path, body)
            return (r?.status ?? 0, object(r)["error"] as? String ?? "")
        }
        #expect(error("POST", "/api/customers", "{not json") == (400, "the request body is not valid JSON"))
        #expect(error("POST", "/api/customers", "{}") == (400, "“name” is required"))
        #expect(error("POST", "/api/customers", "") == (400, "the request has no body"))
        #expect(error("POST", "/api/invoices", #"{"customerId":"x","lines":[]}"#) == (400, "“customerId” has the wrong type"))
        #expect(error("POST", "/api/invoices", #"{"customerId":\#(c.id),"dueDay":"31/03/2026","lines":[]}"#) == (400, "“31/03/2026” is not a date (use YYYY-MM-DD)"))
        #expect(error("POST", "/api/invoices", #"{"customerId":\#(c.id),"lines":[],"discount":{"kind":"bogus","value":1}}"#).0 == 400)
        let good = #"{"description":"x","qtyMilli":1000,"unitMinor":1,"taxBp":0}"#
        #expect(error("POST", "/api/preview", #"{"lines":[\#(good),{"description":"x","qtyMilli":1000,"taxBp":0}]}"#) == (400, "“lines[1].unitMinor” is required"))
        #expect(error("POST", "/api/preview", #"{"lines":[{"description":"x","qtyMilli":"two","unitMinor":1,"taxBp":0}]}"#) == (400, "“lines[0].qtyMilli” has the wrong type"))
        #expect(error("POST", "/api/preview", "[1]") == (400, "the request body has the wrong shape: a JSON object is expected"))
        #expect(error("GET", "/api/invoices/999") == (404, "no invoice with id 999"))
        #expect(error("GET", "/api/invoices/abc").0 == 404)
        #expect(error("GET", "/api/nothing").0 == 404)
        #expect(error("PATCH", "/api/invoices").0 == 404)
        #expect(error("DELETE", "/api/customers/\(c.id)").0 == 200)
        #expect(error("GET", "/api/overview?").0 == 404)
        #expect(call(api, "GET", "/api/overview", query: ["currency": "dollars"])?.status == 400)
        #expect(call(api, "GET", "/") == nil && call(api, "GET", "/app.js") == nil)
    }

    @Test func aFilterThatMakesNoSenseIsRefused() throws {
        let w = try World()
        let a = try w.customer("Acme Ltd"), b = try w.customer("Other Co")
        try w.issued(a); try w.issued(b)
        let api = API(ledger: w.ledger)
        let get = { (path: String, query: [String: String]) in api.handle(HTTPRequest(method: "GET", path: path, query: query))! }
        #expect(try JSONDecoder().decode([Invoice].self, from: get("/api/invoices", ["customer": "\(a.id)", "state": "unpaid"]).body).map(\.customerId) == [a.id])
        // These used to list every customer's invoices, no invoices and twelve months.
        #expect(get("/api/invoices", ["customer": "acme"]).status == 400)
        #expect(get("/api/invoices", ["state": "late"]).text.contains("must be one of: all, draft"))
        #expect(get("/api/reports/cash", ["months": "six"]).status == 400)
        #expect(get("/api/bank", ["state": "open"]).status == 400)
        #expect(get("/api/bank", ["state": ""]).status == 200)
    }

    @Test func aKeyLocksTheAPIButNotTheCustomersLink() throws {
        let w = try World()
        let api = try site(w.ledger, key: "s3cret-key")
        let inv = try w.issued(try w.customer())
        #expect(call(api, "GET", "/api/invoices")?.status == 401)
        #expect(call(api, "GET", "/api/invoices", key: "wrong")?.status == 401)
        #expect(call(api, "GET", "/api/invoices", key: "s3cret-key-and-more")?.status == 401)
        #expect(call(api, "GET", "/api/invoices", key: "s3cret-key")?.status == 200)
        #expect(call(api, "POST", "/api/tick")?.status == 401)
        let meta = object(call(api, "GET", "/api/meta"))
        #expect(meta["business"] == nil && meta["today"] == nil && meta["account"] == nil)
        #expect(call(api, "GET", "/i/" + inv.token)?.status == 200)
        // One character out: a different last letter, whatever the real one happens to be.
        #expect(call(api, "GET", "/i/" + String(inv.token.dropLast()) + (inv.token.hasSuffix("x") ? "y" : "x"))?.status == 404)
        #expect(call(api, "POST", "/i/" + inv.token)?.status == 404)
    }

    @Test func theInvoicePageHasOneHeadingThatNamesIt() throws {
        let w = try World()
        let page = InvoicePage.render(try w.ledger.invoice(try w.issued(try w.customer()).id), settings: w.ledger.settings)
        #expect(page.components(separatedBy: "<h1").count == 2 && page.contains("Invoice </span>INV-0001</h1>"))
    }

    @Test func headFindsWhatGetFinds() throws {
        let w = try World()
        try w.issued(try w.customer())
        let api = try site(w.ledger, key: "k")
        for path in ["/api/meta", "/api/overview", "/api/invoices/1", "/api/export/invoices.csv", "/api/nothing", "/api/invoices/9"] {
            let ask = { api.handle(HTTPRequest(method: $0, path: path, headers: ["authorization": "Bearer k"]))! }
            let get = ask("GET"), head = ask("HEAD")
            #expect(head.status == get.status && head.contentType == get.contentType, "\(path)")
        }
    }

    @Test func theReviewCountIsOnlyForThoseWithTheKey() throws {
        let w = try World()
        _ = try w.ledger.importStatement(name: "a.csv", csv: "date,description,amount\n2026-03-02,MYSTERY,12.00\n")
        let meta = { (site: Site, headers: [String: String]) in site.handle(HTTPRequest(method: "GET", path: "/api/meta", headers: headers))!.text }
        let locked = try site(w.ledger, key: "k")
        #expect(!meta(locked, [:]).contains("toReview") && !meta(locked, ["authorization": "Bearer x"]).contains("toReview"))
        #expect(meta(locked, ["authorization": "Bearer k"]).contains("\"toReview\":1"))
    }

    @Test func aDeadLinkExplainsItselfToTheCustomer() throws {
        let w = try World()
        let inv = try w.issued(try w.customer())
        let api = try site(w.ledger)
        _ = try w.ledger.replaceLink(inv.id)
        for path in ["/i/\(inv.token)", "/i/short", "/i/\(inv.token)/more", "/i"] {
            let page = api.handle(HTTPRequest(method: "GET", path: path))!
            #expect(page.status == 404 && page.contentType.hasPrefix("text/html") && page.text.contains("ask the business that sent it"))
            #expect(!page.text.contains("Your business") && page.headers["Cache-Control"] == "no-store")
        }
    }

    @Test func testingALinkIsNotReadingTheInvoice() throws {
        let w = try World()
        let api = try site(w.ledger)
        let inv = try w.issued(try w.customer())
        #expect(call(api, "HEAD", "/i/" + inv.token)?.status == 200)
        #expect(call(api, "HEAD", "/i/" + String(repeating: "x", count: 24))?.status == 404)
        #expect(try w.reload(inv).state == "sent")
        #expect(call(api, "GET", "/i/" + inv.token)?.status == 200)
        #expect(try w.reload(inv).state == "viewed")
    }

    @Test func theCustomerPageEscapesEverything() throws {
        let w = try World()
        var s = w.ledger.settings
        s.businessName = "Tom & <b>Jerry</b>"
        s.paymentInstructions = "Line one\n<img src=x onerror=alert(1)>"
        try w.ledger.updateSettings(s)
        let c = try w.ledger.createCustomer(.init(name: "<script>alert('x')</script>", email: "a@b.example", address: "1 \"Quote\" St\nTown"))
        let d = try w.ledger.createInvoice(.init(customerId: c.id, lines: [LineInput(description: "<i>Work</i>", qtyMilli: 1500, unitMinor: 1_000, taxBp: 750)], notes: "Thanks </p><script>"))
        let inv = try w.ledger.sendInvoice(d.invoice.id).invoice
        let page = try site(w.ledger).handle(HTTPRequest(method: "GET", path: "/i/" + inv.token))!
        #expect(page.contentType.hasPrefix("text/html") && page.headers["X-Robots-Tag"] == "noindex")
        #expect(page.headers["Content-Security-Policy"]?.contains("default-src 'self'") == true)
        #expect(!page.text.contains("onclick") && page.text.contains("<script src=\"/print.js\">"))
        let html = page.text
        #expect(!html.contains("<script>") && !html.contains("<img") && !html.contains("<i>Work"))
        #expect(html.contains("&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;"))
        #expect(html.contains("Tom &amp; &lt;b&gt;Jerry&lt;/b&gt;"))
        #expect(html.contains("1 &quot;Quote&quot; St<br>Town"))
        #expect(html.contains("<td class=\"num\">1.5</td>") && html.contains("7.5%") && html.contains("$16.13"))
        #expect(html.contains("<span class=\"how\">1.5 × $10.00, plus 7.5% tax</span>"))        // shown on a phone, where the columns do not fit
        #expect(html.contains("Reference: <b>INV-0001</b>"))
        #expect(try w.reload(inv).state == "viewed")
    }

    @Test func previewAndExport() throws {
        let w = try World()
        let api = API(ledger: w.ledger)
        let t = object(call(api, "POST", "/api/preview", #"{"lines":[{"description":"x","qtyMilli":3000,"unitMinor":333,"taxBp":2000}]}"#))
        #expect(t["subtotal"] as? Int == 999 && t["tax"] as? Int == 200 && t["total"] as? Int == 1_199)
        #expect(call(api, "POST", "/api/preview", #"{"lines":[{"description":"x","qtyMilli":0,"unitMinor":1,"taxBp":0}]}"#)?.status == 400)
        try w.issued(try w.customer())
        let csv = call(api, "GET", "/api/export/invoices.csv")
        #expect(csv?.contentType.hasPrefix("text/csv") == true && csv?.text.contains("INV-0001,Acme Ltd,sent,USD") == true)
        #expect(call(api, "GET", "/api/export/aging.csv")?.text.hasPrefix("customer,currency,not due") == true)
        #expect(call(api, "GET", "/api/export/payments.csv", query: ["from": "2026-01-01"])?.headers["Content-Disposition"] == "attachment; filename=\"payments.csv\"")
        #expect(call(api, "GET", "/api/export/payments.csv", query: ["from": "1 Jan"])?.status == 400)
        #expect(call(api, "GET", "/api/export/nothing.csv")?.status == 404)
    }

    @Test func bankEndpoints() throws {
        let w = try World("2026-03-20")
        let api = API(ledger: w.ledger)
        let inv = try w.issued(try w.customer(), 5_000)
        let body = try JSONSerialization.data(withJSONObject: ["name": "s.csv", "csv": "date,description,amount\n2026-03-12,SOMEONE,50.00\n2026-03-13,OTHER,1.00\n"])
        let imported = call(api, "POST", "/api/bank/import", String(decoding: body, as: UTF8.self))
        #expect(imported?.status == 201 && object(imported)["added"] as? Int == 2)
        let lines = try w.ledger.bankLines()
        let big = lines.first { $0.amount == 5_000 }!, small = lines.first { $0.amount == 100 }!
        #expect(call(api, "POST", "/api/bank/\(big.id)/apply", #"{"allocations":[{"invoiceId":\#(inv.id),"amount":5000}]}"#)?.status == 200)
        #expect(call(api, "POST", "/api/bank/\(small.id)/ignore")?.status == 200)
        #expect(call(api, "POST", "/api/bank/\(small.id)/restore")?.status == 200)
        #expect(object(call(api, "POST", "/api/bank/auto"))["matched"] as? Int == 0)
        #expect(call(api, "GET", "/api/bank", query: ["state": "review"])?.text.contains("OTHER") == true)
        #expect(try w.reload(inv).state == "paid")
    }

    @Test func aLocalServerOnlyAnswersToItsOwnName() {
        #expect(HostGuard.allows(header: "127.0.0.1:7900", boundTo: "127.0.0.1"))
        #expect(HostGuard.allows(header: "localhost:7900", boundTo: "127.0.0.1"))
        #expect(HostGuard.allows(header: "LOCALHOST", boundTo: "localhost"))
        #expect(!HostGuard.allows(header: "evil.example:7900", boundTo: "127.0.0.1"))
        #expect(!HostGuard.allows(header: "127.0.0.1.evil.example", boundTo: "127.0.0.1"))
        #expect(!HostGuard.allows(header: nil, boundTo: "127.0.0.1"))
        #expect(!HostGuard.allows(header: "", boundTo: "localhost"))
        // Bound to a public address, the name is whatever the proxy in front uses.
        #expect(HostGuard.allows(header: "billing.example.com", boundTo: "0.0.0.0"))
    }

    @Test func aPageOnAnotherSiteCannotChangeTheBooks() throws {
        let accounts = try Accounts(dataDirectory: nil, hasher: quickHasher)
        let account = try accounts.signUp(name: "Ana", email: "ana@example.com", password: "ten letters", mayClaim: false)
        let ledger = try accounts.ledger(of: account)
        let inv = try ledger.createCustomer(.init(name: "Acme")).id
        let token = try accounts.startSession(account)
        let site = Site(accounts: accounts, key: "0123456789abcdef")
        func rename(_ headers: [String: String], signedIn: Bool = true) -> Int {
            site.handle(HTTPRequest(method: "PUT", path: "/api/customers/\(inv)", headers: headers.merging(["host": "127.0.0.1:7900"]) { a, _ in a }
                .merging(signedIn ? ["cookie": "remit_session=" + token] : [:]) { a, _ in a }, body: Data(#"{"name":"Changed"}"#.utf8)))!.status
        }
        #expect(rename(["origin": "https://evil.example"]) == 403)
        #expect(rename(["origin": "null"]) == 403)
        #expect(rename(["origin": "http://127.0.0.1:8080"]) == 403)            // another program on this machine
        #expect(rename(["sec-fetch-site": "cross-site"]) == 403)
        #expect(rename(["sec-fetch-site": "same-site"]) == 403)
        #expect(try ledger.customer(inv).name == "Acme")
        // Nor can it sign somebody in, up or out.
        for path in ["signin", "signup", "signout", "demo", "account/password", "account/delete", "account/signout"] {
            let answer = site.handle(HTTPRequest(method: "POST", path: "/api/" + path, headers: ["host": "127.0.0.1:7900", "origin": "https://evil.example", "cookie": "remit_session=" + token], body: Data("{}".utf8)))!
            #expect(answer.status == 403 && answer.headers["Set-Cookie"] == nil, "\(path)")
        }
        // The console and programs that are not browsers get through, and so does a browser behind a proxy that renames the host.
        #expect(rename(["origin": "http://127.0.0.1:7900"]) == 200)
        #expect(rename(["origin": "http://127.0.0.1:7900", "sec-fetch-site": "same-origin"]) == 200)
        #expect(rename(["origin": "https://billing.example", "sec-fetch-site": "same-origin"]) == 200)
        #expect(rename([:]) == 200)
        // The access key settles it by itself: these are other books, with no such customer.
        #expect(rename(["origin": "https://billing.example", "authorization": "Bearer 0123456789abcdef"], signedIn: false) == 404)
    }

    @Test func aRequestCannotWriteItsOwnLogLines() {
        #expect(LogLine.path("/api/invoices/3") == "/api/invoices/3")
        #expect(LogLine.path("/x\nGET /api/admin 200") == "/x?GET /api/admin 200")
        #expect(LogLine.path("/\u{1b}[2Jcafé") == "/?[2Jcafé")
        #expect(LogLine.path("/i/abcdefghijkmnopq") == "/i/…" && LogLine.path("//i//abcdefghijkmnopq") == "/i/…")
        #expect(LogLine.path("/invoice.css") == "/invoice.css")
    }

    @Test func unchangedFilesAreNotSentAgain() {
        let a = ETag.of(Data("body { color: red }".utf8)), b = ETag.of(Data("body { color: blue }".utf8))
        #expect(a != b && a == ETag.of(Data("body { color: red }".utf8)) && a.hasPrefix("\"") && a.hasSuffix("\""))
        #expect(ETag.matches(a, a) && ETag.matches("W/" + a, a) && ETag.matches("\"other\", " + a, a) && ETag.matches("*", a))
        #expect(!ETag.matches(b, a) && !ETag.matches(nil, a) && !ETag.matches("", a))
    }

    @Test func theHealthCheckNoticesStalledAutomation() throws {
        let w = try World("2026-03-20")
        let api = try site(w.ledger, key: "s3cret-key")
        #expect(call(api, "GET", "/healthz")?.status == 200)          // open without the key, and fine before the first run
        try w.ledger.tick()
        #expect(w.ledger.health() == Health(ok: true, problem: nil))
        w.go("2026-03-21")
        let late = call(api, "GET", "/healthz")
        #expect(late?.status == 503 && (object(late)["problem"] as? String)?.contains("last ran") == true)
        try w.ledger.tick()
        #expect(call(api, "GET", "/healthz")?.status == 200)
    }

    @Test func theDemoReplaysCleanly() throws {
        let w = try World("2026-12-27")
        try Demo.seed(w.ledger)
        let all = try w.ledger.invoices()
        #expect(all.count > 60)
        #expect(all.contains { $0.state == "overdue" } && all.contains { $0.state == "paid" } && all.filter { $0.state == "draft" }.count == 2)
        // Every paid invoice is paid exactly; nothing is over-collected.
        #expect(all.allSatisfy { $0.paid <= $0.total && ($0.status != "paid" || $0.paid == $0.total) })
        let numbers = all.compactMap(\.number)
        #expect(Set(numbers).count == numbers.count)
        #expect(try w.ledger.bankLines(state: "review").count >= 3)
        #expect(try w.ledger.summary().currency == "GBP")
        // Seeding twice gives the same books: the demo is deterministic.
        let again = try World("2026-12-27")
        try Demo.seed(again.ledger)
        #expect(try again.ledger.invoices().map(\.total) == all.map(\.total))
    }
}
