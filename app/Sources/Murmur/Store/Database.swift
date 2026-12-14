import Foundation
import SQLite3

enum SQLValue: Equatable {
    case text(String), real(Double), int(Int64), null
}

struct DatabaseError: Error, CustomStringConvertible {
    let description: String
}

/// sqlite3 C API 的薄封装。流水线进程同时在写，所以开 WAL + busy_timeout；所有调用串行（加锁）。
final class Database: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSLock()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            throw DatabaseError(description: "打不开数据库 \(path)")
        }
        sqlite3_busy_timeout(handle, 3000)
        try execute("pragma journal_mode=wal")
        try execute("pragma foreign_keys=on")
    }

    deinit { sqlite3_close_v2(handle) }

    private func message() -> String { String(cString: sqlite3_errmsg(handle)) }

    /// 多条语句（无参数）用 exec；单条带参数用 prepare。
    func execute(_ sql: String, _ args: [SQLValue] = []) throws {
        lock.lock(); defer { lock.unlock() }
        if args.isEmpty {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw DatabaseError(description: message()) }
            return
        }
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw DatabaseError(description: message()) }
    }

    func query<T>(_ sql: String, _ args: [SQLValue] = [], map: (Row) throws -> T) throws -> [T] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw DatabaseError(description: message()) }
            out.append(try map(Row(stmt: stmt!)))
        }
        return out
    }

    private func prepare(_ sql: String, _ args: [SQLValue]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError(description: message() + " — " + sql)
        }
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case .text(let s): sqlite3_bind_text(stmt, n, s, -1, Self.transient)
            case .real(let d): sqlite3_bind_double(stmt, n, d)
            case .int(let v): sqlite3_bind_int64(stmt, n, v)
            case .null: sqlite3_bind_null(stmt, n)
            }
        }
        return stmt
    }
}

struct Row {
    let stmt: OpaquePointer

    func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
    func string(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
    func optString(_ i: Int32) -> String? { isNull(i) ? nil : string(i) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
    func optDouble(_ i: Int32) -> Double? { isNull(i) ? nil : double(i) }
    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(stmt, i)) }
}
