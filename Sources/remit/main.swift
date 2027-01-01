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
  remit backup [--data ./remit-data] --out FILE
  remit restore [--data ./remit-data] --from FILE
  remit version

Options:
  --port   Port for the console and API (default 7900)
  --host   IPv4 address to listen on (default 127.0.0.1)
  --data   Folder for the database (default ./remit-data)
  --key    Require this access key for the console and API (or set REMIT_KEY)
  --demo   Fill an empty database with seven months of sample history
  --log    Print one line per request

"""

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data("remit: \(message)\n".utf8))
    exit(code)
}

/// `remit backup`: copy the books to one file, whether or not a server is running on them.
func backup(_ args: [String]) -> Never {
    var dataDir = "./remit-data"
    var out: String?
    var i = 0
    while i < args.count {
        guard i + 1 < args.count else { fail("\(args[i]) needs a value", code: 2) }
        switch args[i] {
        case "--data": dataDir = args[i + 1]
        case "--out": out = args[i + 1]
        default: fail("unknown option “\(args[i])”. Run “remit help”.", code: 2)
        }
        i += 2
    }
    guard let out else { fail("backup needs --out FILE", code: 2) }
    let source = dataDir + "/remit.sqlite"
    guard FileManager.default.fileExists(atPath: source) else { fail("there is no database in \(dataDir)", code: 1) }
    do {
        let ledger = try Ledger(path: source)
        try ledger.backup(to: out)
        let size = ((try? FileManager.default.attributesOfItem(atPath: out))?[.size] as? NSNumber)?.intValue ?? 0
        // The copy is noted in the live books, credited to the command line, so the admin page shows it was taken.
        try ledger.acting(as: "command line") { try ledger.noteBackup(name: URL(fileURLWithPath: out).lastPathComponent, sizeBytes: Int64(size)) }
        print("remit: \(try ledger.invoices().count) invoices copied to \(out) (\(size / 1024) KB)")
        exit(0)
    } catch let error as RemitError {
        fail(error.message, code: 1)
    } catch {
        fail("backup failed: \(error)", code: 1)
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
    var dataDir = "./remit-data"
    var source: String?
    var i = 0
    while i < args.count {
        guard i + 1 < args.count else { fail("\(args[i]) needs a value", code: 2) }
        switch args[i] {
        case "--data": dataDir = args[i + 1]
        case "--from": source = args[i + 1]
        default: fail("unknown option “\(args[i])”. Run “remit help”.", code: 2)
        }
        i += 2
    }
    guard let source else { fail("restore needs --from FILE", code: 2) }
    do {
        try FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
        lockFolder(dataDir)
        let kept = try Ledger.restore(from: source, into: dataDir)
        print("remit: \(source) is now the books in \(dataDir)")
        if let kept { print("remit: what was there before is kept as \(dataDir)/backups/\(kept)") }
        exit(0)
    } catch let error as RemitError {
        fail(error.message, code: 1)
    } catch {
        fail("restore failed: \(error)", code: 1)
    }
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

    // The key is the only thing between the network and the books, so it has to be too long to guess.
    if let key, key.count < 16 {
        fail("the access key must be at least 16 characters; try: openssl rand -hex 16", code: 2)
    }

    // It travels in a header, where browsers send nothing but plain characters and spaces at the ends are dropped.
    if let key, !key.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) {
        fail("the access key can only have letters, digits and symbols from an English keyboard, with no spaces", code: 2)
    }

    // Anyone who can reach the port can read every invoice, so an open address needs a key.
    if !HostGuard.isLoopback(host), key == nil {
        fail("refusing to listen on \(host) without an access key: pass --key or set REMIT_KEY", code: 2)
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

    let ledger: Ledger
    do {
        if let kept = try Ledger.backUpBeforeUpgrade(path: dataDir + "/remit.sqlite", in: dataDir + "/backups") {
            print("remit: these books were made by an older version; a copy from before the upgrade is in \(dataDir)/backups/\(kept)")
        }
        ledger = try Ledger(path: dataDir + "/remit.sqlite")
        if demo, try ledger.customers(includeArchived: true).isEmpty {
            try Demo.seed(ledger)
            print("remit: demo data created")
        }
        var s = ledger.settings
        if let address = s.addressToFollow(host: host, port: port) {
            s.baseUrl = address
            try ledger.updateSettings(s)
        }
        let first = try ledger.tick()
        if first != TickResult() {
            print("remit: caught up: \(first.invoicesGenerated) recurring invoices, \(first.remindersSent) reminders sent")
        }
    } catch {
        fail("cannot open the database in \(dataDir): \(error)", code: 1)
    }

    let api = API(ledger: ledger, key: key, demo: demo,
                  server: ServerInfo(dataDirectory: dataDir, host: host, port: port, requestLog: logRequests))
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
        if let response = api.handle(request) { return response }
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
        return HTTPResponse(status: 200, contentType: asset.type, body: body, headers: ["ETag": tag, "Cache-Control": "no-cache", "Content-Security-Policy": API.contentPolicy, "Referrer-Policy": "no-referrer"])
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

    // Recurring invoices and reminders run once a minute for as long as the server is up, and the day's backup with them.
    let backupFolder = dataDir + "/backups"
    let ticker = Thread {
        var nextBackupTry = Date.distantPast
        while true {
            if Date() >= nextBackupTry {
                do { try ledger.takeDailyBackup(in: backupFolder) } catch {
                    nextBackupTry = Date().addingTimeInterval(3600)       // a full disk is not worth a complaint every minute
                    FileHandle.standardError.write(Data("remit: the daily backup failed and will be tried again in an hour: \(error)\n".utf8))
                }
            }
            Thread.sleep(forTimeInterval: 60)
            do { try ledger.tick() } catch {
                FileHandle.standardError.write(Data("remit: background run failed: \(error)\n".utf8))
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

    print("remit: console at http://\(host):\(port)\(key == nil ? "" : " (access key required)")")
    print("remit: data in \(dataDir)")
    fflush(nil)     // the address is visible at once even when output goes to a file
    server.run(answer)
    _ = sources
    exit(0)
}

run()
