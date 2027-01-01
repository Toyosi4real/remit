import Foundation

/// The front door: works out who is asking, and hands the request to their books and no others.
public final class Site: Sendable {
    /// Pages may load only this server's own files and run no inline script.
    public static var contentPolicy: String { API.contentPolicy }
    static let cookie = "remit_session"

    private let accounts: Accounts
    private let key: String?
    private let server: ServerInfo

    public init(accounts: Accounts, key: String? = nil, server: ServerInfo = ServerInfo()) {
        self.accounts = accounts; self.key = key; self.server = server
    }

    private struct AccountView: Codable { var id: String; var name: String; var email: String; var demo: Bool }
    private struct Meta: Codable {
        var version: String
        var account: AccountView?
        var mergeFields: [String]
        /// The rest is about the books, and left out for a caller who has none.
        var today: Day?
        var business: String?
        /// Deposits waiting for a person.
        var toReview: Int64?
        /// For the sign-in page: whether the demo is open, whether anyone has an account yet, and what becomes of books that
        /// belong to nobody: "first", they go to the next account made, or "key", to whoever gives the access key.
        var demo: Bool?
        var empty: Bool?
        var claim: String?
    }
    private struct AccountPage: Codable { var account: AccountView; var createdAt: Int64; var sessions: Int64; var keyed: Bool }
    private struct SignUp: Codable { var name: String; var email: String; var password: String }
    private struct SignIn: Codable { var email: String; var password: String }
    private struct Rename: Codable { var name: String }
    private struct NewPassword: Codable { var current: String; var new: String }
    private struct Password: Codable { var password: String }
    private struct SignedIn: Codable { var account: AccountView }
    private struct Done: Codable { var ok = true }

    /// Who a request comes from.
    private enum Caller {
        case nobody
        case key
        case account(Account, token: String, renewed: Bool)
    }

    private func view(_ a: Account) -> AccountView { AccountView(id: a.id, name: a.name, email: a.email, demo: a.demo) }

    private static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) { diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0) }
        return diff == 0
    }

    // MARK: Cookies

    private static func token(in req: HTTPRequest) -> String? {
        for pair in (req.headers["cookie"] ?? "").split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces) == cookie { return kv[1].trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    /// The server itself speaks plain HTTP, so a proxy in front says how the browser reached it, and so does the browser.
    private static func isSecure(_ req: HTTPRequest) -> Bool {
        let scheme = req.headers["x-forwarded-proto"]?.split(separator: ",").first?.trimmingCharacters(in: .whitespaces).lowercased()
        return scheme == "https" || req.headers["origin"]?.lowercased().hasPrefix("https://") == true
    }

    private static func setCookie(_ token: String?, _ req: HTTPRequest) -> String {
        "\(cookie)=\(token ?? ""); Path=/; HttpOnly; SameSite=Lax; Max-Age=\(token == nil ? 0 : Accounts.sessionSeconds)" + (isSecure(req) ? "; Secure" : "")
    }

    private func answer<T: Encodable>(_ value: T, status: Int = 200, token: String?, _ req: HTTPRequest) -> HTTPResponse {
        var response = API.json(value, status: status)
        response.headers["Set-Cookie"] = Site.setCookie(token, req)
        return response
    }

    /// Where attempts are counted against: the address the connection came from or, when that is a proxy on this machine, the
    /// last address it noted. Earlier ones in the header are whatever the sender wrote there.
    static func place(_ req: HTTPRequest) -> String {
        if req.peer.isEmpty || HostGuard.isLoopback(req.peer), let last = req.headers["x-forwarded-for"]?.split(separator: ",").last {
            return String(last.trimmingCharacters(in: .whitespaces).prefix(64))
        }
        return req.peer
    }

    // MARK: Who is asking

    private func caller(_ req: HTTPRequest) throws -> Caller {
        // Only "Bearer" is for us. A proxy with a password of its own may pass its "Basic" header along.
        if let given = req.headers["authorization"], given.lowercased().hasPrefix("bearer ") {
            guard let key, Site.same(String(given.dropFirst(7)), key) else { throw Refusal(401, "that access key is not accepted") }
            return .key
        }
        guard let token = Site.token(in: req), let found = try accounts.session(token) else { return .nobody }
        return .account(found.account, token: token, renewed: found.renewed)
    }

    /// Nil means "not mine": the caller serves the console's own files.
    public func handle(_ req: HTTPRequest) -> HTTPResponse? {
        let parts = req.path.split(separator: "/").map(String.init)
        if parts == ["healthz"] {
            // Open to all: it says nothing about the books, only whether the server is well.
            let health = accounts.health()
            return API.json(health, status: health.ok ? 200 : 503)
        }
        if parts.first == "i" { return invoicePage(req, parts) }
        guard parts.first == "api" else { return nil }
        return API.answering(req) { try route(req, Array(parts.dropFirst())) }
    }

    private func route(_ req: HTTPRequest, _ r: [String]) throws -> HTTPResponse {
        let caller = try caller(req)
        if case .key = caller {} else if HostGuard.isForged(method: req.method, headers: req.headers) {
            // With the key the key itself settles it: another site cannot know it.
            throw Refusal(403, "changes can only be made from the console itself, not from a page on another site")
        }
        let method = req.method == "HEAD" ? "GET" : req.method
        let browser = Site.token(in: req)

        switch (method, r) {
        case ("GET", ["meta"]): return try meta(req, caller)
        case ("POST", ["signup"]):
            let input = try API.decode(SignUp.self, req)
            var mayClaim = key == nil
            if case .key = caller { mayClaim = true }
            let account = try accounts.signUp(name: input.name, email: input.email, password: input.password, mayClaim: mayClaim,
                                              origin: req.headers["origin"], from: Site.place(req))
            return answer(SignedIn(account: view(account)), status: 201, token: try accounts.startSession(account, replacing: browser), req)
        case ("POST", ["signin"]):
            let input = try API.decode(SignIn.self, req)
            let (account, token) = try accounts.signIn(email: input.email, password: input.password, from: Site.place(req), replacing: browser)
            return answer(SignedIn(account: view(account)), token: token, req)
        case ("POST", ["demo"]):
            let account = try accounts.openDemo(from: Site.place(req))
            return answer(SignedIn(account: view(account)), token: try accounts.startSession(account, replacing: browser), req)
        case ("POST", ["signout"]):
            if let browser { try accounts.endSession(browser) }
            return answer(Done(), token: nil, req)
        default: break
        }

        switch caller {
        case .nobody: throw Refusal(401, "sign in first")
        case .key:
            if r.first == "account" { throw Refusal(403, "the access key opens books, not an account; sign in to change the account") }
            return books(try accounts.ledgerForKey(), folder: accounts.backupFolder(of: nil), keyed: true, req)
        case .account(let account, let token, let renewed):
            // A page left open from before somebody else signed in, in another tab, still shows the other account's records.
            // What is pressed there must not reach whatever has the same number in these books.
            if let meant = req.headers["x-remit-account"], meant != account.id {
                throw Refusal(401, "someone else has signed in from this browser since this page was opened")
            }
            if r.first == "account" { return try accountRoute(method, r, req, account) }
            var response = books(try accounts.ledger(of: account), folder: accounts.backupFolder(of: account), keyed: account.first && key != nil, req)
            if renewed { response.headers["Set-Cookie"] = Site.setCookie(token, req) }
            return response
        }
    }

    private func books(_ ledger: Ledger, folder: String?, keyed: Bool, _ req: HTTPRequest) -> HTTPResponse {
        var server = server
        server.dataDirectory = folder
        return API(ledger: ledger, keyed: keyed, server: server).handle(req)!
    }

    private func meta(_ req: HTTPRequest, _ caller: Caller) throws -> HTTPResponse {
        var meta = Meta(version: Remit.version, mergeFields: Template.fields)
        let ledger: Ledger
        var renewal: String?
        switch caller {
        case .nobody:
            meta.demo = (try? accounts.demoAccount()) != nil
            meta.empty = accounts.isEmpty
            meta.claim = accounts.hasUnclaimedBooks ? (key == nil ? "first" : "key") : nil
            return API.json(meta)
        case .key: ledger = try accounts.ledgerForKey()
        case .account(let account, let token, let renewed):
            ledger = try accounts.ledger(of: account)
            meta.account = view(account)
            if renewed { renewal = token }
        }
        meta.today = ledger.today
        meta.business = ledger.settings.businessName
        meta.toReview = try ledger.depositsToReview()
        return renewal.map { answer(meta, token: $0, req) } ?? API.json(meta)
    }

    private func accountRoute(_ method: String, _ r: [String], _ req: HTTPRequest, _ account: Account) throws -> HTTPResponse {
        let page = { (a: Account) in
            API.json(AccountPage(account: self.view(a), createdAt: a.createdAt, sessions: try self.accounts.sessionCount(a), keyed: a.first && self.key != nil))
        }
        switch (method, Array(r.dropFirst())) {
        case ("GET", []): return try page(account)
        case ("PUT", []): return try page(try accounts.rename(account, to: try API.decode(Rename.self, req).name))
        case ("POST", ["password"]):
            let input = try API.decode(NewPassword.self, req)
            try accounts.changePassword(account, current: input.current, new: input.new)
            return answer(Done(), token: try accounts.startSession(account), req)
        case ("POST", ["signout"]):
            try accounts.endAllSessions(account)
            return answer(Done(), token: nil, req)
        case ("POST", ["delete"]):
            try accounts.delete(account, password: try API.decode(Password.self, req).password)
            return answer(Done(), token: nil, req)
        default: throw RemitError.notFound("not found")
        }
    }

    // MARK: The customer's page

    private func invoicePage(_ req: HTTPRequest, _ parts: [String]) -> HTTPResponse {
        let page = { (html: String, status: Int) in
            HTTPResponse(status: status, contentType: "text/html; charset=utf-8", body: Data(html.utf8),
                         headers: ["Cache-Control": "no-store", "X-Robots-Tag": "noindex", "Referrer-Policy": "no-referrer",
                                   "Content-Security-Policy": API.contentPolicy])
        }
        guard parts.count == 2, req.method == "GET" || req.method == "HEAD" else { return page(InvoicePage.notFound, 404) }
        do {
            // HEAD is how mail scanners and chat apps test a link. It must find the page, but nobody has read it.
            let found = try accounts.publicInvoice(token: parts[1], opened: req.method == "GET")
            return page(InvoicePage.render(found.detail, settings: found.settings), 200)
        } catch let e as RemitError where e.kind == .notFound {
            return page(InvoicePage.notFound, 404)
        } catch {
            return API.answering(req) { throw error }
        }
    }
}
