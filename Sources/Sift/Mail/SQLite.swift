import Foundation
import SQLite3

/// A tiny read-only SQLite wrapper, enough to query Mail's Envelope Index.
final class SQLiteDB {
    struct SQLiteError: LocalizedError {
        let message: String
        let code: Int32
        var errorDescription: String? { "SQLite \(code): \(message)" }
    }

    private var handle: OpaquePointer?

    init(readOnly path: String) throws {
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            handle = nil
            throw SQLiteError(message: msg, code: rc)
        }
        // Mail writes to this database constantly; wait briefly instead of failing.
        sqlite3_busy_timeout(handle, 3000)
    }

    deinit { sqlite3_close(handle) }

    struct Row {
        fileprivate let stmt: OpaquePointer

        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
        func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
        func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
        func string(_ i: Int32) -> String {
            guard let c = sqlite3_column_text(stmt, i) else { return "" }
            return String(cString: c)
        }
    }

    func query(_ sql: String, _ params: [Int64] = [], row: (Row) throws -> Void) throws {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw SQLiteError(message: String(cString: sqlite3_errmsg(handle)), code: rc)
        }
        defer { sqlite3_finalize(stmt) }
        for (i, p) in params.enumerated() { sqlite3_bind_int64(stmt, Int32(i + 1), p) }
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW { try row(Row(stmt: stmt)) }
            else if step == SQLITE_DONE { break }
            else { throw SQLiteError(message: String(cString: sqlite3_errmsg(handle)), code: step) }
        }
    }

    func tables() throws -> Set<String> {
        var out = Set<String>()
        try query("SELECT name FROM sqlite_master WHERE type = 'table'") { out.insert($0.string(0)) }
        return out
    }

    func columns(of table: String) throws -> Set<String> {
        var out = Set<String>()
        try query("PRAGMA table_info(\(table))") { out.insert($0.string(1)) }
        return out
    }
}
