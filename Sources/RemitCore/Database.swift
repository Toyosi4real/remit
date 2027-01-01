import CSQLite
import Foundation

public enum SQLValue: Equatable, Sendable, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral, ExpressibleByNilLiteral {
    case int(Int64)
    case text(String)
    case null
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(stringLiteral value: String) { self = .text(value) }
    public init(nilLiteral: ()) { self = .null }
    static func of(_ v: Int64?) -> SQLValue { v.map { .int($0) } ?? .null }
    static func of(_ v: Int) -> SQLValue { .int(Int64(v)) }
    static func of(_ v: String?) -> SQLValue { v.map { .text($0) } ?? .null }
    static func of(_ v: Bool) -> SQLValue { .int(v ? 1 : 0) }
    static func of(_ v: Day?) -> SQLValue { v.map { .int(Int64($0.n)) } ?? .null }
}

public struct Row {
    let values: [SQLValue]
    /// Where each column is. Every row of one result shares it: a dictionary per row made up most of the cost of a long list.
    let columns: [String: Int]
    private func value(_ k: String) -> SQLValue? { columns[k].map { values[$0] } }
    func int(_ k: String) -> Int64 { if case .int(let v)? = value(k) { return v }; return 0 }
    func optInt(_ k: String) -> Int64? { if case .int(let v)? = value(k) { return v }; return nil }
    func text(_ k: String) -> String { if case .text(let v)? = value(k) { return v }; return "" }
    func optText(_ k: String) -> String? { if case .text(let v)? = value(k) { return v }; return nil }
    func bool(_ k: String) -> Bool { int(k) != 0 }
    func day(_ k: String) -> Day { Day(Int(int(k))) }
    func optDay(_ k: String) -> Day? { optInt(k).map { Day(Int($0)) } }
}

public struct DatabaseError: Error, CustomStringConvertible {
    public let code: Int32
    public let message: String
    public var description: String { "database error \(code): \(message)" }
}

/// A thin, synchronous wrapper over one SQLite connection. Not thread-safe on its own; `Ledger` serialises access.
final class Database {
    private var handle: OpaquePointer?
    private var cache: [String: OpaquePointer] = [:]
    private var depth = 0
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close(handle)
            throw DatabaseError(code: SQLITE_CANTOPEN, message: "\(path): \(message)")
        }
        sqlite3_busy_timeout(handle, 5000)
        try exec("PRAGMA foreign_keys = ON")
        if path != ":memory:" {
            try exec("PRAGMA journal_mode = WAL")
            try exec("PRAGMA synchronous = FULL")
        }
    }

    deinit { close() }

    /// Lets go of the file, after which every use throws. Files must never be deleted under an open connection: as it
    /// closes, SQLite removes the write-ahead log by name, and that name may belong to a new database by then.
    func close() {
        for s in cache.values { sqlite3_finalize(s) }
        cache = [:]
        sqlite3_close(handle)
        handle = nil
    }

    private func requireOpen() throws {
        guard handle != nil else { throw DatabaseError(code: SQLITE_MISUSE, message: "this database has been closed") }
    }

    private func fail(_ code: Int32) -> DatabaseError {
        DatabaseError(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }

    func exec(_ sql: String) throws {
        try requireOpen()
        let rc = sqlite3_exec(handle, sql, nil, nil, nil)
        guard rc == SQLITE_OK else { throw fail(rc) }
    }

    /// Writes a complete copy of this database to a new file: one read snapshot, so it is safe while others write.
    ///
    /// It is written under another name, flushed to the disk and only then given its own, so a file called a backup is
    /// always a whole one, whatever stops the machine halfway.
    func copy(to path: String) throws {
        let files = FileManager.default, partial = path + ".partial"
        try? files.removeItem(atPath: partial)
        do {
            try exec("VACUUM INTO '\(partial.replacingOccurrences(of: "'", with: "''"))'")
            let written = try FileHandle(forUpdating: URL(fileURLWithPath: partial))
            try written.synchronize()
            try written.close()
            try files.moveItem(atPath: partial, toPath: path)
        } catch {
            try? files.removeItem(atPath: partial)
            throw error
        }
    }

    private func prepare(_ sql: String, _ binds: [SQLValue]) throws -> OpaquePointer {
        try requireOpen()
        var stmt = cache[sql]
        if stmt == nil {
            let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
            guard rc == SQLITE_OK, stmt != nil else { throw fail(rc) }
            cache[sql] = stmt
        }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        precondition(Int(sqlite3_bind_parameter_count(stmt)) == binds.count, "wrong number of values for: \(sql)")
        for (i, value) in binds.enumerated() {
            let n = Int32(i + 1)
            switch value {
            case .int(let v): sqlite3_bind_int64(stmt, n, v)
            case .text(let v):
                // SQLite would end the text at the zero byte and drop the rest without a word.
                guard !v.utf8.contains(0) else { throw RemitError.invalid("text cannot contain a null character") }
                sqlite3_bind_text(stmt, n, v, -1, Database.transient)
            case .null: sqlite3_bind_null(stmt, n)
            }
        }
        return stmt!
    }

    /// Runs a statement that returns nothing. The result is the row id of the last insert.
    @discardableResult
    func run(_ sql: String, _ binds: [SQLValue] = []) throws -> Int64 {
        let stmt = try prepare(sql, binds)
        defer { sqlite3_reset(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw fail(rc) }
        return sqlite3_last_insert_rowid(handle)
    }

    var changes: Int { Int(sqlite3_changes(handle)) }

    func query(_ sql: String, _ binds: [SQLValue] = []) throws -> [Row] {
        let stmt = try prepare(sql, binds)
        defer { sqlite3_reset(stmt) }
        var rows: [Row] = []
        let count = sqlite3_column_count(stmt)
        let columns = Dictionary((0..<count).map { (String(cString: sqlite3_column_name(stmt, $0)), Int($0)) }, uniquingKeysWith: { _, last in last })
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw fail(rc) }
            var values: [SQLValue] = []
            values.reserveCapacity(Int(count))
            for c in 0..<count {
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_INTEGER: values.append(.int(sqlite3_column_int64(stmt, c)))
                case SQLITE_NULL: values.append(.null)
                default: values.append(.text(String(cString: sqlite3_column_text(stmt, c))))
                }
            }
            rows.append(Row(values: values, columns: columns))
        }
        return rows
    }

    func one(_ sql: String, _ binds: [SQLValue] = []) throws -> Row? { try query(sql, binds).first }

    func scalar(_ sql: String, _ binds: [SQLValue] = []) throws -> Int64 {
        guard let row = try one(sql, binds), let v = row.values.first, case .int(let n) = v else { return 0 }
        return n
    }

    /// All or nothing for one part of a transaction: if `body` throws, only its own changes are undone and the
    /// transaction around it carries on.
    func savepoint<T>(_ body: () throws -> T) throws -> T {
        precondition(depth > 0, "a savepoint belongs inside a transaction")
        try exec("SAVEPOINT part")
        do {
            let result = try body()
            try exec("RELEASE part")
            return result
        } catch {
            try? exec("ROLLBACK TO part; RELEASE part")
            throw error
        }
    }

    /// All or nothing. A transaction inside a transaction joins the outer one.
    func tx<T>(_ body: () throws -> T) throws -> T {
        if depth > 0 { return try body() }
        try exec("BEGIN IMMEDIATE")
        depth += 1
        defer { depth -= 1 }
        do {
            let result = try body()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }
}
