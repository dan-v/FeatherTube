import Foundation
import SQLite3
import TubeCore

/// Construct a minimal database, rather than copying a profile-wide database and filtering after decryption.
/// The same for every browser: Chromium's `Cookies` (with its `meta` table, which the helper needs for the schema version)
/// or Firefox's `cookies.sqlite`, YouTube's rows only, in a private folder the caller deletes.
enum BrowserCookieSnapshot {
    static func make(from profile: URL, browser: BrowserKind = .chrome, in folder: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let candidates = browser.cookieFiles.map { profile.appendingPathComponent($0) }
        guard let sourceURL = candidates.first(where: { FileManager.default.isReadableFile(atPath: $0.path) }) else {
            let reason = candidates.map { access($0.path, R_OK) == 0 ? 0 : errno }.first { $0 != ENOENT } ?? ENOENT
            throw AppFailure(message: "The \(browser.name) profile is not readable. Reconnect it in Settings.", causes: [.init(what: "no readable cookie file, errno", code: Int(reason))])
        }
        let directory = folder.appendingPathComponent(PrivateScratch.name("session"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            var source: OpaquePointer?, target: OpaquePointer?
            func failure(_ message: String, _ db: OpaquePointer?) -> AppFailure {
                AppFailure(message: message, causes: [.init(what: "SQLite", code: Int(sqlite3_extended_errcode(db)))])
            }
            guard sqlite3_open_v2(sourceURL.path, &source, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
                defer { sqlite3_close(source) }
                throw failure("Could not read the \(browser.name) cookie database.", source)
            }
            defer { sqlite3_close(source) }
            // The browser locks this database for a moment whenever it commits; wait that out instead of failing the refresh.
            sqlite3_busy_timeout(source, 1_000)
            let destination = directory.appendingPathComponent(browser.isChromium ? "Cookies" : "cookies.sqlite")
            guard sqlite3_open(destination.path, &target) == SQLITE_OK else {
                defer { sqlite3_close(target) }
                throw failure("Could not prepare a private YouTube session.", target)
            }
            defer { sqlite3_close(target) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            func execute(_ db: OpaquePointer?, _ sql: String) throws {
                guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure("Could not prepare the YouTube-only cookie database.", db) }
            }
            let cookies = browser.cookieTable
            try execute(source, "BEGIN")
            defer { sqlite3_exec(source, "ROLLBACK", nil, nil, nil) }
            try execute(target, "BEGIN")
            for table in browser.isChromium ? ["meta", cookies.table] : [cookies.table] {
                var schema: OpaquePointer?
                guard sqlite3_prepare_v2(source, "SELECT sql FROM sqlite_master WHERE type='table' AND name=?", -1, &schema, nil) == SQLITE_OK else { throw failure("Unrecognized \(browser.name) cookie database.", source) }
                defer { sqlite3_finalize(schema) }
                _ = table.withCString { sqlite3_bind_text(schema, 1, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
                guard sqlite3_step(schema) == SQLITE_ROW, let text = sqlite3_column_text(schema, 0) else { throw failure("Unrecognized \(browser.name) cookie database.", source) }
                try execute(target, String(cString: text))
                let filter = table == cookies.table ? " WHERE " + youTubeHosts(cookies.host) : ""
                var rows: OpaquePointer?
                guard sqlite3_prepare_v2(source, "SELECT * FROM \(table)\(filter)", -1, &rows, nil) == SQLITE_OK else { throw failure("Could not read YouTube cookies.", source) }
                defer { sqlite3_finalize(rows) }
                let count = sqlite3_column_count(rows)
                var insert: OpaquePointer?
                let placeholders = Array(repeating: "?", count: Int(count)).joined(separator: ",")
                guard sqlite3_prepare_v2(target, "INSERT INTO \(table) VALUES (\(placeholders))", -1, &insert, nil) == SQLITE_OK else { throw failure("Could not prepare YouTube cookies.", target) }
                defer { sqlite3_finalize(insert) }
                while true {
                    let status = sqlite3_step(rows)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw failure("Could not read YouTube cookies.", source) }
                    sqlite3_reset(insert); sqlite3_clear_bindings(insert)
                    for column in 0..<count { sqlite3_bind_value(insert, column + 1, sqlite3_column_value(rows, column)) }
                    guard sqlite3_step(insert) == SQLITE_DONE else { throw failure("Could not prepare YouTube cookies.", target) }
                }
            }
            try execute(target, "COMMIT")
            return directory
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func youTubeHosts(_ column: String) -> String {
        "lower(ltrim(\(column),'.'))='youtube.com' OR lower(ltrim(\(column),'.')) LIKE '%.youtube.com'"
    }

    /// Whether a profile is signed in to YouTube: a YouTube row named as the account cookies are. Only names and hosts are read,
    /// never a value, and nothing is copied, so this needs no Keychain and asks the browser for nothing.
    static func hasYouTubeSession(_ profile: URL, browser: BrowserKind) -> Bool {
        guard let database = browser.cookieFiles.map({ profile.appendingPathComponent($0) }).first(where: { FileManager.default.isReadableFile(atPath: $0.path) })
        else { return false }
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { if let db { sqlite3_close(db) }; return false }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1_000)
        let table = browser.cookieTable
        var statement: OpaquePointer?
        let sql = "SELECT 1 FROM \(table.table) WHERE (\(youTubeHosts(table.host))) AND \(table.name) IN ('SAPISID','__Secure-3PAPISID') LIMIT 1"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW
    }
}
