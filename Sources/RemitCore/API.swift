import Foundation

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    /// Header names in lower case.
    public var headers: [String: String]
    public var body: Data
    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method; self.path = path; self.query = query; self.headers = headers; self.body = body
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var contentType: String
    public var body: Data
    public var headers: [String: String] = [:]
    public init(status: Int, contentType: String, body: Data, headers: [String: String] = [:]) {
        self.status = status; self.contentType = contentType; self.body = body; self.headers = headers
    }
    public var text: String { String(decoding: body, as: UTF8.self) }
}

/// A page on any website can ask the browser to call http://127.0.0.1:7900, and by pointing its own domain
/// at 127.0.0.1 it could read the answer too. A server bound to this machine therefore only answers
/// requests addressed to this machine by name.
public enum HostGuard {
    public static func isLoopback(_ host: String) -> Bool { host == "localhost" || host.hasPrefix("127.") }

    /// `header` is the request's Host header; `bound` is the address the server listens on.
    public static func allows(header: String?, boundTo bound: String) -> Bool {
        guard isLoopback(bound) else { return true }      // a public address is reached by whatever name its proxy uses
        guard var name = header?.lowercased(), !name.isEmpty else { return false }
        if let colon = name.lastIndex(of: ":"), name[name.index(after: colon)...].allSatisfy(\.isNumber) { name = String(name[..<colon]) }
        return name == "localhost" || name == bound || name == "127.0.0.1"
    }

    /// True for a change that a page on some other site asked the browser to make. The browser would hide the
    /// answer from that page, but by then the invoice would already be void. Programs such as curl send neither
    /// header and are not affected.
    public static func isForged(method: String, headers: [String: String]) -> Bool {
        if method == "GET" || method == "HEAD" { return false }
        if let site = headers["sec-fetch-site"], site != "same-origin", site != "none" { return true }
        guard let origin = headers["origin"]?.lowercased() else { return false }
        guard let host = headers["host"]?.lowercased() else { return true }
        return origin != "http://" + host && origin != "https://" + host
    }
}

/// What the log may say about a request. Whoever sends one chooses every character of it.
public enum LogLine {
    /// An invoice link is a secret, however its slashes are doubled, and a decoded line break would start a line of the sender's own.
    public static func path(_ path: String) -> String {
        path.split(separator: "/").first == "i" ? "/i/…" : clean(path)
    }

    /// Control characters become "?", so nothing can end the line or drive the terminal it is read in.
    public static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.prefix(500).map { $0.value < 32 || (127...159).contains($0.value) || $0.value == 0x2028 || $0.value == 0x2029 ? "?" : $0 }))
    }
}

/// Validators for the console's own files, so a reload costs a 304 and not the whole script again.
public enum ETag {
    public static func of(_ body: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325       // FNV-1a: no secrecy needed, only change detection
        for byte in body { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return "\"" + String(hash, radix: 16) + "-" + String(body.count, radix: 16) + "\""
    }

    /// True when an If-None-Match header names this tag (a list, weak tags and `*` all count).
    public static func matches(_ header: String?, _ tag: String) -> Bool {
        guard let header else { return false }
        return header.split(separator: ",").contains {
            let candidate = $0.trimmingCharacters(in: .whitespaces)
            return candidate == "*" || candidate == tag || candidate == "W/" + tag
        }
    }
}

/// The HTTP surface, as a plain function from request to response so it can be tested without a socket.
public final class API: Sendable {
    public let ledger: Ledger
    private let key: String?
    private let demo: Bool
    private let server: ServerInfo

    public init(ledger: Ledger, key: String? = nil, demo: Bool = false, server: ServerInfo = ServerInfo()) {
        self.ledger = ledger
        self.key = key
        self.demo = demo
        self.server = server
    }

    /// Where the "Back up now" copies go: a folder beside the database.
    private var backupFolder: String? { server.dataDirectory.map { $0 + "/backups" } }

    private func requireBackupFolder() throws -> String {
        guard let folder = backupFolder else { throw RemitError.conflict("this server has no data folder to keep backups in") }
        return folder
    }

    private var security: SecurityStatus {
        SecurityStatus(accessKey: key != nil, host: server.host, port: server.port, loopbackOnly: HostGuard.isLoopback(server.host),
                       contentPolicy: API.contentPolicy, requestLog: server.requestLog, emailSimulated: ledger.emailIsSimulated)
    }

    /// Pages may load only this server's own files and run no inline script, so text a customer typed
    /// could not become code even if an escaping bug slipped through.
    public static let contentPolicy = "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; "
        + "object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"

    private struct Message: Codable { var error: String }
    private struct Done: Codable { var ok = true; var result: String? }
    private struct Meta: Codable { var version: String; var demo: Bool; var mergeFields: [String]; var locked: Bool; var today: Day; var business: String
        /// Deposits waiting for a person. Left out for a caller who has not shown the key.
        var toReview: Int64?
    }
    private struct Overview: Codable {
        var summary: Summary; var cash: [CashMonth]; var aging: AgingRow; var forecast: Forecast
        var attention: [Invoice]; var activity: [Event]; var business: String
    }
    private struct CustomerPage: Codable { var summary: CustomerSummary; var invoices: [Invoice]; var schedules: [Schedule] }
    private struct PreviewInput: Codable { var lines: [LineInput]; var discount: Discount? }
    private struct SendInput: Codable { var deliver: Bool?; var redate: Bool? }
    private struct PauseInput: Codable { var until: Day? }
    private struct PreviewMessage: Codable { var subject: String; var body: String; var offsetDays: Int64? }
    private struct ImportInput: Codable { var name: String?; var csv: String; var currency: String?; var dateOrder: String? }
    private struct CustomersInput: Codable { var csv: String }
    private struct ApplyInput: Codable { var allocations: [AllocationInput] }
    private struct LinkInput: Codable { var paymentId: Int64 }
    private struct Count: Codable { var matched: Int }
    private struct Admin: Codable {
        var data: DataStatus; var backups: [BackupFile]; var backupFolder: String?
        var automation: AutomationStatus; var security: SecurityStatus
    }
    private struct Reminders: Codable { var rules: [ReminderRule]; var outbox: [OutboxMessage]; var mergeFields: [String] }

    private func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(value)) ?? Data("{\"error\":\"could not encode the response\"}".utf8)
        return HTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: data, headers: ["Cache-Control": "no-store"])
    }

    private func invoicePage(_ html: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, contentType: "text/html; charset=utf-8", body: Data(html.utf8),
                     headers: ["Cache-Control": "no-store", "X-Robots-Tag": "noindex", "Referrer-Policy": "no-referrer",
                               "Content-Security-Policy": API.contentPolicy])
    }

    private func fail(_ status: Int, _ message: String) -> HTTPResponse { json(Message(error: message), status: status) }

    private func decode<T: Decodable>(_ type: T.Type, _ req: HTTPRequest) throws -> T {
        guard !req.body.isEmpty else { throw RemitError.invalid("the request has no body") }
        do { return try JSONDecoder().decode(type, from: req.body) } catch let e as RemitError { throw e } catch let e as DecodingError {
            // "lines[1].unitMinor": where in the body the problem is, written as the caller would write it.
            let place = { (path: [any CodingKey]) in
                path.reduce("") { $0 + ($1.intValue.map { "[\($0)]" } ?? ($0.isEmpty ? "" : ".") + $1.stringValue) }
            }
            switch e {
            case .keyNotFound(let key, let c): throw RemitError.invalid("“\(place(c.codingPath + [key]))” is required")
            case .typeMismatch(_, let c) where c.codingPath.isEmpty: throw RemitError.invalid("the request body has the wrong shape: a JSON object is expected")
            case .typeMismatch(_, let c), .valueNotFound(_, let c): throw RemitError.invalid("“\(place(c.codingPath))” has the wrong type")
            case .dataCorrupted(let c):
                let path = place(c.codingPath)
                throw RemitError.invalid(path.isEmpty ? "the request body is not valid JSON" : "“\(path)” is not valid")
            @unknown default: throw RemitError.invalid("the request body could not be read")
            }
        }
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) { diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0) }
        return diff == 0
    }

    private func authorised(_ req: HTTPRequest) -> Bool {
        guard let key, let given = req.headers["authorization"], given.hasPrefix("Bearer ") else { return false }
        return API.same(String(given.dropFirst(7)), key)
    }

    /// Nil means "not mine": the caller serves the console's own files.
    public func handle(_ req: HTTPRequest) -> HTTPResponse? {
        let parts = req.path.split(separator: "/").map(String.init)
        if parts == ["healthz"] {
            // Open even when a key is set: it says nothing about the books, only whether the server is well.
            let health = ledger.health()
            return json(health, status: health.ok ? 200 : 503)
        }
        guard let first = parts.first, first == "api" || first == "i" else { return nil }
        do {
            if first == "i" {
                guard parts.count == 2, req.method == "GET" || req.method == "HEAD" else { return invoicePage(InvoicePage.notFound, status: 404) }
                // HEAD is how mail scanners and chat apps test a link. It must find the page, but nobody has read it.
                do {
                    let detail = try ledger.publicInvoice(token: parts[1], opened: req.method == "GET")
                    return invoicePage(InvoicePage.render(detail, settings: ledger.settings))
                } catch let e as RemitError where e.kind == .notFound { return invoicePage(InvoicePage.notFound, status: 404) }
            }
            let route = Array(parts.dropFirst())
            if route == ["meta"], req.method == "GET" || req.method == "HEAD" {
                let known = key == nil || authorised(req)
                return json(Meta(version: Remit.version, demo: demo, mergeFields: Template.fields, locked: key != nil, today: ledger.today, business: key == nil ? ledger.settings.businessName : "",
                                 toReview: known ? try ledger.depositsToReview() : nil))
            }
            if key != nil {
                guard authorised(req) else { return fail(401, "an access key is required") }
            } else if HostGuard.isForged(method: req.method, headers: req.headers) {
                // With a key set the key itself settles it: another site cannot know it.
                return fail(403, "changes can only be made from the console itself, not from a page on another site")
            }
            // Everything a request changes is credited to the person at the console.
            // HEAD asks for what GET would say; the server leaves the body out.
            return try ledger.acting(as: "console") { try dispatch(req.method == "HEAD" ? "GET" : req.method, route, req) }
        } catch let e as RemitError {
            return fail(e.kind == .invalid ? 400 : e.kind == .notFound ? 404 : 409, e.message)
        } catch {
            FileHandle.standardError.write(Data("remit: \(LogLine.clean(req.method)) \(LogLine.path(req.path)) failed: \(error)\n".utf8))
            return fail(500, "something went wrong on the server")
        }
    }

    private func id(_ s: String) throws -> Int64 {
        guard let v = Int64(s), v > 0 else { throw RemitError.notFound("not found") }
        return v
    }

    private func number(_ name: String, _ req: HTTPRequest) throws -> Int? {
        guard let raw = req.query[name], !raw.isEmpty else { return nil }
        guard let n = Int(raw), n >= 0 else { throw RemitError.invalid("“\(name)” must be a whole number") }
        return n
    }

    private func choice(_ name: String, _ req: HTTPRequest, _ allowed: [String]) throws -> String? {
        guard let raw = req.query[name], !raw.isEmpty else { return nil }
        guard allowed.contains(raw) else { throw RemitError.invalid("“\(name)” must be one of: " + allowed.joined(separator: ", ")) }
        return raw
    }

    private func auditFilter(_ req: HTTPRequest) throws -> AuditFilter {
        let text = { (name: String) in req.query[name].flatMap { $0.isEmpty ? nil : $0 } }
        return AuditFilter(entity: text("area"), action: text("action"), actor: text("who"), search: text("q"), from: try day("from", req), to: try day("to", req))
    }

    private func day(_ name: String, _ req: HTTPRequest) throws -> Day? {
        guard let raw = req.query[name], !raw.isEmpty else { return nil }
        guard let d = Day(raw) else { throw RemitError.invalid("“\(raw)” is not a date (use YYYY-MM-DD)") }
        return d
    }

    private func dispatch(_ method: String, _ r: [String], _ req: HTTPRequest) throws -> HTTPResponse {
        let currency = req.query["currency"].flatMap { $0.isEmpty ? nil : $0.uppercased() }
        if let currency, !Money.isCurrency(currency) { throw RemitError.invalid("currency must be a three-letter code like USD") }
        switch (method, r.count, r.first ?? "") {
        case ("GET", 1, "overview"):
            let overdue = try ledger.invoices(state: "overdue").filter { $0.currency == (currency ?? ledger.settings.currency) }
            return json(Overview(
                summary: try ledger.summary(currency: currency), cash: try ledger.cash(currency: currency),
                aging: try ledger.aging(currency: currency).totals, forecast: try ledger.forecast(currency: currency),
                attention: Array(overdue.sorted { $0.daysOverdue > $1.daysOverdue }.prefix(6)),
                activity: try ledger.activity(limit: 12), business: ledger.settings.businessName))

        case ("GET", 1, "settings"): return json(ledger.settings)
        case ("PUT", 1, "settings"): return json(try ledger.updateSettings(try decode(Settings.self, req)))

        case ("GET", 1, "customers"): return json(try ledger.customers(includeArchived: req.query["archived"] == "1"))
        case ("POST", 1, "customers"): return json(try ledger.createCustomer(try decode(CustomerInput.self, req)), status: 201)
        case ("POST", 2, "customers") where r[1] == "import": return json(try ledger.importCustomers(csv: try decode(CustomersInput.self, req).csv), status: 201)
        case ("GET", 2, "customers"):
            let cid = try id(r[1])
            _ = try ledger.customer(cid)
            guard let summary = try ledger.customers(includeArchived: true).first(where: { $0.customer.id == cid }) else { throw RemitError.notFound("not found") }
            return json(CustomerPage(summary: summary, invoices: try ledger.invoices(customerId: cid),
                                     schedules: try ledger.schedules().filter { $0.customerId == cid }))
        case ("GET", 3, "customers") where r[2] == "statement": return json(try ledger.accountStatement(customerId: try id(r[1]), from: try day("from", req), to: try day("to", req)))
        case ("PUT", 2, "customers"): return json(try ledger.updateCustomer(try id(r[1]), try decode(CustomerInput.self, req)))
        case ("DELETE", 2, "customers"): return json(Done(result: try ledger.removeCustomer(try id(r[1]))))
        case ("POST", 3, "customers") where r[2] == "restore": return json(try ledger.restoreCustomer(try id(r[1])))

        case ("GET", 1, "invoices"):
            return json(try ledger.invoices(state: try choice("state", req, ["all", "draft", "sent", "viewed", "partial", "overdue", "paid", "void", "unpaid"]),
                                            customerId: try number("customer", req).map(Int64.init), search: req.query["q"]))
        case ("POST", 1, "invoices"): return json(try ledger.createInvoice(try decode(InvoiceInput.self, req)), status: 201)
        case ("GET", 2, "invoices"): return json(try ledger.invoice(try id(r[1])))
        case ("PUT", 2, "invoices"): return json(try ledger.updateInvoice(try id(r[1]), try decode(InvoiceInput.self, req)))
        case ("DELETE", 2, "invoices"):
            try ledger.deleteInvoice(try id(r[1]))
            return json(Done())
        case ("POST", 3, "invoices"):
            let iid = try id(r[1])
            switch r[2] {
            case "send":
                let how = req.body.isEmpty ? SendInput() : try decode(SendInput.self, req)
                return json(try ledger.sendInvoice(iid, deliver: how.deliver ?? true, redate: how.redate ?? false))
            case "email": return json(try ledger.emailInvoice(iid))
            case "link": return json(try ledger.replaceLink(iid))
            case "void": return json(try ledger.voidInvoice(iid))
            case "pause": return json(try ledger.pauseReminders(iid, until: try decode(PauseInput.self, req).until))
            case "duplicate": return json(try ledger.duplicateInvoice(iid), status: 201)
            case "payments": return json(try ledger.recordPayment(iid, try decode(PaymentInput.self, req)), status: 201)
            default: throw RemitError.notFound("not found")
            }
        case ("POST", 1, "preview"):
            let input = try decode(PreviewInput.self, req)
            return json(try Totals.compute(lines: input.lines, discount: input.discount ?? .none))

        case ("GET", 1, "payments"): return json(try ledger.recentPayments(limit: 100))
        case ("DELETE", 2, "payments"): return json(try ledger.deletePayment(try id(r[1])))

        case ("GET", 1, "schedules"): return json(try ledger.schedules())
        case ("POST", 1, "schedules"): return json(try ledger.createSchedule(try decode(ScheduleInput.self, req)), status: 201)
        case ("PUT", 2, "schedules"): return json(try ledger.updateSchedule(try id(r[1]), try decode(ScheduleInput.self, req)))
        case ("DELETE", 2, "schedules"):
            try ledger.deleteSchedule(try id(r[1]))
            return json(Done())

        case ("GET", 1, "reminders"):
            return json(Reminders(rules: try ledger.reminderRules(), outbox: try ledger.outbox(), mergeFields: Template.fields))
        case ("POST", 2, "reminders") where r[1] == "preview":
            let input = try decode(PreviewMessage.self, req)
            return json(try ledger.previewReminder(subject: input.subject, body: input.body, offsetDays: input.offsetDays))
        case ("POST", 1, "reminders"): return json(try ledger.createReminderRule(try decode(ReminderRuleInput.self, req)), status: 201)
        case ("PUT", 2, "reminders"): return json(try ledger.updateReminderRule(try id(r[1]), try decode(ReminderRuleInput.self, req)))
        case ("DELETE", 2, "reminders"):
            try ledger.deleteReminderRule(try id(r[1]))
            return json(Done())
        case ("POST", 1, "tick"): return json(try ledger.tick(byHand: true))

        case ("GET", 1, "bank"): return json(try ledger.bankLines(state: try choice("state", req, ["all", "review", "unmatched", "partial", "matched", "ignored"])))
        case ("GET", 2, "bank") where r[1] == "payers": return json(try ledger.learnedPayers())
        case ("DELETE", 3, "bank") where r[1] == "payers":
            try ledger.forgetPayer(try id(r[2]))
            return json(Done())
        case ("GET", 2, "bank") where r[1] == "statements": return json(try ledger.statements())
        case ("DELETE", 3, "bank") where r[1] == "statements":
            try ledger.removeStatement(try id(r[2]))
            return json(Done())
        case ("POST", 2, "bank") where r[1] == "import":
            let input = try decode(ImportInput.self, req)
            return json(try ledger.importStatement(name: input.name ?? "statement.csv", csv: input.csv, currency: input.currency,
                                                   dateOrder: input.dateOrder ?? "auto"), status: 201)
        case ("POST", 2, "bank") where r[1] == "auto": return json(Count(matched: try ledger.autoMatch()))
        case ("POST", 3, "bank"):
            let lid = try id(r[1])
            switch r[2] {
            case "apply": return json(try ledger.applyBankLine(lid, try decode(ApplyInput.self, req).allocations))
            case "link": return json(try ledger.linkBankLine(lid, toPayment: try decode(LinkInput.self, req).paymentId))
            case "ignore": return json(try ledger.setBankLineIgnored(lid, true))
            case "restore": return json(try ledger.setBankLineIgnored(lid, false))
            default: throw RemitError.notFound("not found")
            }

        case ("GET", 1, "admin"):
            return json(Admin(data: try ledger.dataStatus(), backups: backupFolder.map(Ledger.backups) ?? [], backupFolder: backupFolder,
                              automation: try ledger.automationStatus(), security: security))
        case ("POST", 2, "admin") where r[1] == "integrity": return json(try ledger.integrityCheck())
        case ("POST", 3, "admin") where r[1] == "reminders" && (r[2] == "pause" || r[2] == "resume"):
            return json(try ledger.setRemindersPaused(r[2] == "pause"))
        case ("GET", 2, "admin") where r[1] == "backups": return json(Ledger.backups(in: try requireBackupFolder()))
        case ("POST", 2, "admin") where r[1] == "backups": return json(try ledger.takeBackup(in: try requireBackupFolder()), status: 201)
        case ("GET", 3, "admin") where r[1] == "backups":
            // Only a name of the exact shape a backup is given is looked up, so no path can be smuggled in.
            guard Ledger.backupTime(r[2]) != nil, let bytes = FileManager.default.contents(atPath: try requireBackupFolder() + "/" + r[2]) else {
                throw RemitError.notFound("no backup named \(r[2])")
            }
            return HTTPResponse(status: 200, contentType: "application/octet-stream", body: bytes,
                                headers: ["Content-Disposition": "attachment; filename=\"\(r[2])\"", "Cache-Control": "no-store"])
        case ("DELETE", 3, "admin") where r[1] == "backups":
            try ledger.deleteBackup(r[2], in: try requireBackupFolder())
            return json(Done())
        case ("GET", 2, "admin") where r[1] == "profile": return json(ledger.profile)
        case ("PUT", 2, "admin") where r[1] == "profile": return json(try ledger.updateProfile(try decode(BusinessProfile.self, req)))
        case ("GET", 2, "admin") where r[1] == "audit":
            return json(try ledger.auditLog(try auditFilter(req), offset: try number("offset", req) ?? 0, limit: try number("limit", req) ?? 50))

        case ("GET", 2, "reports"):
            switch r[1] {
            case "aging": return json(try ledger.aging(currency: currency))
            case "tax": return json(try ledger.taxReport(from: try day("from", req), to: try day("to", req), currency: currency))
            case "cash": return json(try ledger.cash(currency: currency, months: try number("months", req) ?? 12))
            case "forecast": return json(try ledger.forecast(currency: currency, weeks: try number("weeks", req) ?? 8))
            default: throw RemitError.notFound("not found")
            }
        case ("GET", 2, "export"):
            let csv: String
            switch r[1] {
            case "audit.csv": csv = try ledger.exportAuditCSV(try auditFilter(req))
            case "invoices.csv": csv = try ledger.exportInvoicesCSV(from: try day("from", req), to: try day("to", req))
            case "payments.csv": csv = try ledger.exportPaymentsCSV(from: try day("from", req), to: try day("to", req))
            case "customers.csv": csv = try ledger.exportCustomersCSV()
            case "statement.csv": csv = try ledger.exportStatementCSV(customerId: try id(req.query["customer"] ?? ""), from: try day("from", req), to: try day("to", req))
            case "tax.csv": csv = try ledger.exportTaxCSV(from: try day("from", req), to: try day("to", req), currency: currency)
            case "aging.csv": csv = try ledger.exportAgingCSV(currency: currency)
            default: throw RemitError.notFound("not found")
            }
            return HTTPResponse(status: 200, contentType: "text/csv; charset=utf-8", body: Data(csv.utf8),
                                headers: ["Content-Disposition": "attachment; filename=\"\(r[1])\"", "Cache-Control": "no-store"])
        default:
            throw RemitError.notFound("not found")
        }
    }
}

/// The page a customer sees when they open their invoice link. Everything they typed or we stored is escaped.
public enum InvoicePage {
    public static func escape(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    static func quantity(_ milli: Int64) -> String {
        var s = String(milli / 1000)
        let frac = milli % 1000
        if frac != 0 {
            var f = String(format: "%03d", frac)
            while f.hasSuffix("0") { f.removeLast() }
            s += "." + f
        }
        return s
    }

    static func percent(_ bp: Int64) -> String {
        bp % 100 == 0 ? "\(bp / 100)%" : String(format: "%d.%02d%%", bp / 100, bp % 100).replacingOccurrences(of: "0%", with: "%")
    }

    /// For a link that was mistyped or has been replaced. It names no business, because whoever holds a dead link has shown
    /// no right to know whose it was.
    static let notFound = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="robots" content="noindex"><title>This invoice link does not work</title>
        <link rel="stylesheet" href="/invoice.css"></head>
        <body class="public"><main class="sheet gone">
        <h1>This invoice link does not work</h1>
        <p>It may have been replaced by a newer one, or part of it may be missing.</p>
        <p>Check the most recent email about the invoice, or ask the business that sent it for a new link.</p>
        </main></body></html>
        """

    public static func render(_ d: InvoiceDetail, settings s: Settings) -> String {
        let inv = d.invoice
        let who = d.parties
        let e = escape
        let money = { (v: Int64) in e(Money.display(v, currency: inv.currency)) }
        let block = { (text: String) in e(text).replacingOccurrences(of: "\n", with: "<br>") }
        let status: (label: String, tone: String) = switch inv.state {
        case "paid": ("Paid", "good")
        case "void": ("Void", "muted")
        case "overdue": ("Overdue by \(inv.daysOverdue) day\(inv.daysOverdue == 1 ? "" : "s")", "bad")
        case "partial": ("Partly paid", "warn")
        default: ("Due \(inv.dueDay.long)", "info")
        }
        var rows = ""
        for line in d.lines {
            let how = "\(quantity(line.qtyMilli)) × \(money(line.unitMinor))" + (line.taxBp > 0 ? ", plus \(percent(line.taxBp)) tax" : "")
            rows += "<tr><td>\(e(line.description))<span class=\"how\">\(how)</span></td><td class=\"num\">\(quantity(line.qtyMilli))</td><td class=\"num\">\(money(line.unitMinor))</td><td class=\"num\">\(line.taxBp > 0 ? percent(line.taxBp) : "–")</td><td class=\"num\">\(money(line.amount))</td></tr>"
        }
        var sums = "<div><span>Subtotal</span><span>\(money(inv.subtotal))</span></div>"
        if inv.discountAmount > 0 {
            let label = if case .percent(let bp) = inv.discount { "Discount (\(percent(bp)))" } else { "Discount" }
            sums += "<div><span>\(label)</span><span>−\(money(inv.discountAmount))</span></div>"
        }
        for g in d.taxGroups { sums += "<div><span>Tax \(percent(g.taxBp)) on \(money(g.base))</span><span>\(money(g.tax))</span></div>" }
        sums += "<div class=\"total\"><span>Total</span><span>\(money(inv.total))</span></div>"
        if inv.paid > 0 { sums += "<div><span>Paid</span><span>−\(money(inv.paid))</span></div>" }
        if inv.status == "open" { sums += "<div class=\"due\"><span>Amount due</span><span>\(money(inv.balance))</span></div>" }
        let number = e(inv.number ?? "")
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="robots" content="noindex"><title>Invoice \(number) · \(e(who.businessName))</title>
        <link rel="stylesheet" href="/invoice.css"></head>
        <body class="public"><main class="sheet">
        <header><div><div class="biz">\(e(who.businessName))</div><div class="addr">\(block(who.businessAddress))</div><div class="addr">\(e(who.businessEmail))</div>\(who.taxNumber.isEmpty ? "" : "<div class=\"addr tax\">Tax number \(e(who.taxNumber))</div>")</div>
        <div class="meta"><div class="doc" aria-hidden="true">Invoice</div><h1 class="no"><span class="hidden">Invoice </span>\(number)</h1><span class="pill \(status.tone)">\(e(status.label))</span></div></header>
        <section class="parties"><div><h2>Billed to</h2><div class="who">\(e(who.customerName))</div><div class="addr">\(block(who.customerAddress))</div></div>
        <div class="dates"><div><span>Issued</span><b>\(inv.issueDay.long)</b></div><div><span>Due</span><b>\(inv.dueDay.long)</b></div>\(inv.poNumber.isEmpty ? "" : "<div><span>PO number</span><b>\(e(inv.poNumber))</b></div>")</div></section>
        <table><thead><tr><th>Description</th><th class="num">Qty</th><th class="num">Unit price</th><th class="num">Tax</th><th class="num">Amount</th></tr></thead><tbody>\(rows)</tbody></table>
        <section class="sums">\(sums)</section>
        \(inv.notes.isEmpty ? "" : "<section class=\"notes\"><h2>Notes</h2><p>\(block(inv.notes))</p></section>")
        \(inv.status == "open" && !s.paymentInstructions.isEmpty ? "<section class=\"notes pay\"><h2>How to pay</h2><p>\(block(s.paymentInstructions))</p><p>Reference: <b>\(number)</b></p></section>" : "")
        <footer><button data-print>Print or save as PDF</button></footer>
        <script src="/print.js"></script>
        </main></body></html>
        """
    }
}
