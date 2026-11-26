import Foundation
import SQLite3

/// Each edit replaces one session, template or exercise in a single SQLite transaction.
final class JournalDatabase {
    private var handle: OpaquePointer?
    private let copyBytes = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(directory supplied: URL? = nil) throws {
        var directory: URL
        if let supplied {
            directory = supplied
        } else {
            directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
                .appendingPathComponent("GoodGym", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let url = directory.appendingPathComponent("journal.sqlite")
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = error()
            sqlite3_close(handle)
            handle = nil
            throw message
        }
        do {
            try exec("PRAGMA journal_mode=WAL")
            try exec("PRAGMA synchronous=FULL")
            try exec("CREATE TABLE IF NOT EXISTS entries (kind TEXT NOT NULL, id TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY (kind,id))")
        } catch {
            sqlite3_close(handle)
            handle = nil
            throw error
        }
    }

    deinit { sqlite3_close(handle) }

    private func error() -> JournalFailure {
        let detail = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开数据库"
        return JournalFailure("训练日志读写失败。\(detail)")
    }

    func transaction<T>(_ operation: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let value = try operation()
            try exec("COMMIT")
            return value
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw error() }
    }

    private func withStatement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw error() }
        defer { sqlite3_finalize(stmt) }
        return try body(stmt)
    }

    private func bind(_ value: String, to stmt: OpaquePointer, at index: Int32) throws {
        guard sqlite3_bind_text(stmt, index, value, -1, copyBytes) == SQLITE_OK else { throw error() }
    }

    func records<T: Decodable>(_ type: T.Type, kind: String) throws -> [T] {
        try withStatement("SELECT payload FROM entries WHERE kind = ? ORDER BY id") { stmt in
            try bind(kind, to: stmt, at: 1)
            var result: [T] = []
            var status = sqlite3_step(stmt)
            while status == SQLITE_ROW {
                guard let p = sqlite3_column_blob(stmt, 0) else { throw error() }
                let data = Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, 0)))
                result.append(try JSONDecoder().decode(T.self, from: data))
                status = sqlite3_step(stmt)
            }
            guard status == SQLITE_DONE else { throw error() }
            return result
        }
    }

    func record<T: Decodable>(_ type: T.Type, kind: String, id: String) throws -> T? {
        try withStatement("SELECT payload FROM entries WHERE kind=? AND id=?") { stmt in
            try bind(kind, to: stmt, at: 1)
            try bind(id, to: stmt, at: 2)
            let result = sqlite3_step(stmt)
            if result == SQLITE_DONE { return nil }
            guard result == SQLITE_ROW, let pointer = sqlite3_column_blob(stmt, 0) else { throw error() }
            let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(stmt, 0)))
            return try JSONDecoder().decode(type, from: data)
        }
    }

    func save<T: Encodable>(_ value: T, kind: String, id: String) throws {
        let data = try JSONEncoder().encode(value)
        try withStatement("INSERT INTO entries(kind,id,payload) VALUES (?,?,?) ON CONFLICT(kind,id) DO UPDATE SET payload=excluded.payload") { stmt in
            try bind(kind, to: stmt, at: 1)
            try bind(id, to: stmt, at: 2)
            let status = data.withUnsafeBytes { bytes in
                sqlite3_bind_blob(stmt, 3, bytes.baseAddress, Int32(bytes.count), copyBytes)
            }
            guard status == SQLITE_OK, sqlite3_step(stmt) == SQLITE_DONE else { throw error() }
        }
    }

    func remove(kind: String, id: String) throws {
        try withStatement("DELETE FROM entries WHERE kind=? AND id=?") { stmt in
            try bind(kind, to: stmt, at: 1)
            try bind(id, to: stmt, at: 2)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw error() }
        }
    }
}
