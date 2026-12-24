import Foundation
import SQLite3
import Testing

/// A database that closes with its last use.
final class Database {
    let handle: OpaquePointer?
    init(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var opened: OpaquePointer?
        try #require(sqlite3_open(url.path, &opened) == SQLITE_OK)
        handle = opened
    }
    deinit { sqlite3_close(handle) }
    func run(_ sql: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK, "\(sql)", sourceLocation: sourceLocation)
    }
    /// The first column of each row.
    func rows(_ sql: String) throws -> [String] {
        var statement: OpaquePointer?, values: [String] = []
        try #require(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, "\(sql)")
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW { values.append(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "NULL") }
        return values
    }
}
