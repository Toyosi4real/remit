import Foundation
import RemitCore

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

let usage = """
remit \(Remit.version): invoicing that chases its own payments

Usage:
  remit serve [--port 7900] [--host 127.0.0.1] [--data ./remit-data] [--key SECRET] [--demo] [--log]
  remit reset-password --email EMAIL [--data ./remit-data]
  remit backup [--data ./remit-data] [--account EMAIL] --out FILE
  remit backup [--data ./remit-data] --all --out FOLDER
  remit restore [--data ./remit-data] [--account EMAIL] --from FILE
  remit version

Options:
  --port     Port for the console and API (default 7900)
  --host     IPv4 address to listen on (default 127.0.0.1)
  --data     Folder for the accounts and their books (default ./remit-data)
  --key      Let scripts use the API for the first account's books with this key (or set REMIT_KEY)
  --demo     Add a “Try the demo” button that opens a sample business with seven months of history
  --log      Print one line per request
  --account  Whose books to copy or replace (default: the first account's)
  --all      Copy every account and all their books to a new folder

"""

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data("remit: \(message)\n".utf8))
    exit(code)
}

/// Reads `--name value` options for the commands that are not `serve`. Those in `flags` take no value.
func options(_ args: [String], allowed: [String], flags: [String] = []) -> [String: String] {
    var found: [String: String] = [:]
    var i = 0
    while i < args.count {
        if flags.contains(args[i]) { found[args[i]] = ""; i += 1; continue }
        guard allowed.contains(args[i]) else { fail("unknown option “\(args[i])”. Run “remit help”.", code: 2) }
        guard i + 1 < args.count else { fail("\(args[i]) needs a value", code: 2) }
        found[args[i]] = args[i + 1]
        i += 2
    }
    return found
}

/// The accounts in a data folder that must already have some.
func openAccounts(_ dataDir: String) throws -> Accounts {
    guard FileManager.default.fileExists(atPath: dataDir + "/accounts.sqlite") else { fail("there are no accounts in \(dataDir)", code: 1) }
    return try Accounts(dataDirectory: dataDir)
}

/// `remit backup`: copy one account's books to a file, or everything to a folder, whether or not a server is running on them.
func backup(_ args: [String]) -> Never {
    let given = options(args, allowed: ["--data", "--out", "--account"], flags: ["--all"])
    let dataDir = given["--data"] ?? "./remit-data"
    guard let out = given["--out"] else { fail("backup needs --out", code: 2) }
    do {
        if given["--all"] != nil {
            guard given["--account"] == nil else { fail("--all and --account do not go together", code: 2) }
            let count = try openAccounts(dataDir).copyEverything(to: out)
            print("remit: every account and \(count) set\(count == 1 ? "" : "s") of books copied to \(out); start a server on it with --data")
            exit(0)
        }
        let folder = try given["--account"].map { try openAccounts(dataDir).booksFolder(email: $0) } ?? dataDir
        guard FileManager.default.fileExists(atPath: folder + "/remit.sqlite") else { fail("there is no database in \(folder)", code: 1) }
        let invoices = try Ledger.backup(from: folder + "/remit.sqlite", to: out)
        let size = ((try? FileManager.default.attributesOfItem(atPath: out))?[.size] as? NSNumber)?.intValue ?? 0
        print("remit: \(invoices) invoices copied to \(out) (\(size / 1024) KB)")
        if given["--account"] == nil, FileManager.default.fileExists(atPath: dataDir + "/accounts.sqlite") {
            let others = try openAccounts(dataDir).othersCount()
            if others > 0 { print("remit: these are the first account's books only; \(others) other account\(others == 1 ? " has" : "s have") books of their own, which --all copies too") }
        }
        exit(0)
    } catch let error as RemitError {
        fail(error.message, code: 1)
    } catch {
        fail("backup failed: \(error)", code: 1)
    }
}

/// Asks for a password without showing it, or reads a line from whatever is piped in.
func readPassword(_ prompt: String) -> String {
    guard isatty(STDIN_FILENO) == 1 else { return readLine() ?? "" }
    FileHandle.standardError.write(Data(prompt.utf8))
    var before = termios()
    tcgetattr(STDIN_FILENO, &before)
    var quiet = before
    quiet.c_lflag &= ~tcflag_t(ECHO)
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &quiet)
    defer {
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &before)
        FileHandle.standardError.write(Data("\n".utf8))
    }
    return readLine() ?? ""
}

/// `remit reset-password`: there is no email to send a link in, so whoever runs the server sets a new password by hand.
func resetPassword(_ args: [String]) -> Never {
    let given = options(args, allowed: ["--data", "--email"])
    guard let email = given["--email"] else { fail("reset-password needs --email EMAIL", code: 2) }
    do {
        let accounts = try openAccounts(given["--data"] ?? "./remit-data")
        _ = try accounts.booksFolder(email: email)            // no such account is said before anything is typed
        let password = readPassword("New password for \(email): ")
        if isatty(STDIN_FILENO) == 1, readPassword("The same again: ") != password { fail("the two did not match; nothing was changed", code: 1) }
        try accounts.resetPassword(email: email, to: password)
        print("remit: \(email) has a new password and has been signed out everywhere")
        exit(0)
    } catch let error as RemitError {
        fail(error.message, code: 1)
    } catch {
        fail("the password could not be reset: \(error)", code: 1)
    }
}

/// One server per data folder: two would each send the same reminders. Held until the process ends.
func lockFolder(_ dataDir: String) {
    let lockFd = open(dataDir + "/remit.lock", O_CREAT | O_RDWR, 0o644)
    guard lockFd >= 0, flock(lockFd, LOCK_EX | LOCK_NB) == 0 else {
        fail("\(dataDir) is in use by another remit server; stop it first", code: 1)
    }
}

/// `remit restore`: put a backup in place of the books, keeping a copy of what was there.
func restore(_ args: [String]) -> Never {
    let given = options(args, allowed: ["--data", "--from", "--account"])
    let dataDir = given["--data"] ?? "./remit-data"
    guard let source = given["--from"] else { fail("restore needs --from FILE", code: 2) }
    do {
        try FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
        lockFolder(dataDir)
        let folder = try given["--account"].map { try openAccounts(dataDir).booksFolder(email: $0) } ?? dataDir
        let kept = try Ledger.restore(from: source, into: folder)
        print("remit: \(source) is now the books in \(folder)")
        if let kept { print("remit: what was there before is kept as \(folder)/backups/\(kept)") }
        exit(0)
    } catch let error as RemitError {
        fail(error.message, code: 1)
    } catch {
        fail("restore failed: \(error)", code: 1)
    }
}

/// How many accounts the open files this process is allowed will stretch to. Each keeps three open, and a fourth during a backup.
func roomForAccounts() -> Int {
    #if canImport(Darwin)
    // The shell's default on macOS is 256. Linux allows more to begin with, and `ulimit -n` or the service's own setting raises it.
    var limit = rlimit()
    if getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < 10_240 {
        limit.rlim_cur = min(10_240, limit.rlim_max)
        setrlimit(RLIMIT_NOFILE, &limit)
    }
    #endif
    return max(1, (sysconf(Int32(_SC_OPEN_MAX)) - 200) / 4)
}

func run() -> Never {
    // The books hold customers' names, addresses and debts: every file made here is for this user alone.
    umask(0o077)
    var args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first else { print(usage); exit(2) }
    args.removeFirst()
    if args.contains("--help") || args.contains("-h") { print(usage); exit(0) }

    switch command {
    case "version", "--version", "-v":
        print(Remit.version)
        exit(0)
    case "help", "--help", "-h":
        print(usage)
        exit(0)
    case "serve":
        break
    case "backup":
        backup(args)
    case "restore":
        restore(args)
    case "reset-password":
        resetPassword(args)
    default:
        fail("unknown command “\(command)”. Run “remit help”.", code: 2)
    }

    var port = 7900
    var host = "127.0.0.1"
    var dataDir = "./remit-data"
    var key: String?
    var demo = false
    var logRequests = false
    var uiDir: String?
    var i = 0
    func value(_ flag: String) -> String {
        i += 1
        guard i < args.count else { fail("\(flag) needs a value", code: 2) }
        return args[i]
    }
    while i < args.count {
        switch args[i] {
        case "--port":
            let raw = value("--port")
            guard let p = Int(raw), (1...65535).contains(p) else { fail("“\(raw)” is not a port (1 to 65535)", code: 2) }
            port = p
        case "--host": host = value("--host")
        case "--data": dataDir = value("--data")
        case "--key":
            let k = value("--key")
            guard !k.isEmpty else { fail("--key cannot be empty", code: 2) }
            key = k
        case "--demo": demo = true
        case "--log": logRequests = true
        case "--ui": uiDir = value("--ui")
        default: fail("unknown option “\(args[i])”. Run “remit help”.", code: 2)
        }
        i += 1
    }

    // A key on the command line is visible to every user of the machine in the process list.
    if key == nil, let fromEnvironment = ProcessInfo.processInfo.environment["REMIT_KEY"], !fromEnvironment.isEmpty {
        key = fromEnvironment
    }

    // The key opens the first account's books to whoever has it, so it has to be too long to guess.
    if let key, key.count < 16 {
        fail("the access key must be at least 16 characters; try: openssl rand -hex 16", code: 2)
    }

    // It travels in a header, where browsers send nothing but plain characters and spaces at the ends are dropped.
    if let key, !key.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) {
        fail("the access key can only have letters, digits and symbols from an English keyboard, with no spaces", code: 2)
    }

    signal(SIGPIPE, SIG_IGN)

    do {
        try FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
    } catch {
        fail("cannot create \(dataDir): \(error.localizedDescription)", code: 1)
    }

    lockFolder(dataDir)
    // The address comes first: opening the books catches up on reminders and points invoice links at this port, and a
    // server that then failed to start would have done both for nothing.
    let server: Server
    do { server = try Server(host: host, port: port) } catch { fail("\(error)", code: 1) }
    // Books from before files were made private.
    for name in ["remit.sqlite", "remit.sqlite-wal", "remit.sqlite-shm"] where FileManager.default.fileExists(atPath: dataDir + "/" + name) {
        chmod(dataDir + "/" + name, 0o600)
    }

    let accounts: Accounts
    do {
        accounts = try Accounts(dataDirectory: dataDir, capacity: roomForAccounts(), address: (host, port))
        try accounts.open(keyed: key != nil, demo: demo) { print("remit: \($0)") }
    } catch {
        fail("cannot open the database in \(dataDir): \(error)", code: 1)
    }
    // Books that belong to nobody go to the first person to sign up. On this machine that is its owner; on a network it
    // could be anyone.
    if !HostGuard.isLoopback(host), key == nil, accounts.hasUnclaimedBooks {
        fail("the books in \(dataDir) belong to no account yet, and on \(host) whoever signed up first would get them: "
            + "start once without --host and sign up, or pass --key or set REMIT_KEY so that only someone with the key can", code: 2)
    }
    var first = TickResult()
    for (ledger, _) in accounts.allBooks() {
        do {
            let done = try ledger.tick()
            first.invoicesGenerated += done.invoicesGenerated
            first.remindersSent += done.remindersSent
        } catch { FileHandle.standardError.write(Data("remit: catching up failed for one account: \(error)\n".utf8)) }
    }
    if first != TickResult() {
        print("remit: caught up: \(first.invoicesGenerated) recurring invoices, \(first.remindersSent) reminders sent")
    }

    let site = Site(accounts: accounts, key: key, server: ServerInfo(host: host, port: port, requestLog: logRequests))
    let assets: [String: (type: String, bytes: [UInt8])] = [
        "/": ("text/html; charset=utf-8", PackageResources.index_html),
        "/app.js": ("text/javascript; charset=utf-8", PackageResources.app_js),
        "/style.css": ("text/css; charset=utf-8", PackageResources.style_css),
        "/invoice.css": ("text/css; charset=utf-8", PackageResources.invoice_css),
        "/boot.js": ("text/javascript; charset=utf-8", PackageResources.boot_js),
        "/print.js": ("text/javascript; charset=utf-8", PackageResources.print_js),
    ]
    let assetDir = uiDir
    let boundHost = host

    let respond: @Sendable (HTTPRequest) -> HTTPResponse = { request in
        guard HostGuard.allows(header: request.headers["host"], boundTo: boundHost) else {
            return HTTPResponse(status: 403, contentType: "text/plain; charset=utf-8", body: Data("this server only answers to localhost\n".utf8))
        }
        if let response = site.handle(request) { return response }
        guard request.method == "GET" || request.method == "HEAD" else {
            return HTTPResponse(status: 405, contentType: "text/plain; charset=utf-8", body: Data("method not allowed\n".utf8))
        }
        guard let asset = assets[request.path] else {
            return HTTPResponse(status: 404, contentType: "text/plain; charset=utf-8", body: Data("not found\n".utf8))
        }
        var body = Data(asset.bytes)
        if let assetDir, let fresh = FileManager.default.contents(atPath: assetDir + (request.path == "/" ? "/index.html" : request.path)) {
            body = fresh
        }
        let tag = ETag.of(body)
        if ETag.matches(request.headers["if-none-match"], tag) {
            return HTTPResponse(status: 304, contentType: asset.type, body: Data(), headers: ["ETag": tag, "Cache-Control": "no-cache"])
        }
        return HTTPResponse(status: 200, contentType: asset.type, body: body, headers: ["ETag": tag, "Cache-Control": "no-cache", "Content-Security-Policy": Site.contentPolicy, "Referrer-Policy": "no-referrer"])
    }
    let logging = logRequests
    let answer: Server.Handler = { request in
        guard logging else { return respond(request) }
        let started = DispatchTime.now().uptimeNanoseconds
        let response = respond(request)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        print("\(LogLine.clean(request.method)) \(LogLine.path(request.path)) \(response.status) \(String(format: "%.1f", ms))ms")
        fflush(nil)
        return response
    }

    // Recurring invoices and reminders run once a minute for as long as the server is up, and the day's backup with them:
    // one account's books after another's, each in a transaction of its own, so a failure in one stops none of the rest.
    let ticker = Thread {
        var nextBackupTry: [ObjectIdentifier: Date] = [:]
        while true {
            for (ledger, folder) in accounts.allBooks() {
                guard let folder, Date() >= nextBackupTry[ObjectIdentifier(ledger)] ?? .distantPast else { continue }
                do { try ledger.takeDailyBackup(in: folder) } catch {
                    nextBackupTry[ObjectIdentifier(ledger)] = Date().addingTimeInterval(3600)       // a full disk is not worth a complaint every minute
                    FileHandle.standardError.write(Data("remit: the daily backup failed and will be tried again in an hour: \(error)\n".utf8))
                }
            }
            Thread.sleep(forTimeInterval: 60)
            for (ledger, _) in accounts.allBooks() {
                do { try ledger.tick() } catch {
                    FileHandle.standardError.write(Data("remit: background run failed: \(error)\n".utf8))
                }
            }
        }
    }
    ticker.start()

    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let stopQueue = DispatchQueue(label: "remit.stop")
    let sources = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
        let source = DispatchSource.makeSignalSource(signal: number, queue: stopQueue)
        source.setEventHandler {
            server.stop()
            print("\nremit: stopped cleanly")
            exit(0)
        }
        source.resume()
        return source
    }

    print("remit: console at http://\(host):\(port)\(accounts.isEmpty ? " (open it to create the first account)" : "")")
    if accounts.hasUnclaimedBooks, FileManager.default.fileExists(atPath: dataDir + "/remit.sqlite") {
        print("remit: the books in \(dataDir) go to " + (key == nil ? "the first account created" : "the account created with the access key"))
    }
    print("remit: data in \(dataDir)")
    fflush(nil)     // the address is visible at once even when output goes to a file
    server.run(answer)
    _ = sources
    exit(0)
}

run()
