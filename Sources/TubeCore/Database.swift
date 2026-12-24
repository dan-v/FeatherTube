import Foundation
import SQLite3

/// The system's SQLite as the app uses it: one connection, each statement prepared once, values bound and read by type.
/// It isn't safe across threads: whoever owns one keeps it on one queue.
final class Database {
    struct Failure: LocalizedError, Equatable {
        /// SQLite's extended code; `primary` is its family (`SQLITE_FULL`, `SQLITE_NOTADB`).
        let code: Int32
        let message: String
        var primary: Int32 { code & 0xFF }
        /// The file itself is at fault, not the disk or whoever else has it open.
        var isDamage: Bool { [SQLITE_CORRUPT, SQLITE_NOTADB].contains(primary) }
        var errorDescription: String? { message }
    }

    private let handle: OpaquePointer
    private var prepared: [String: OpaquePointer] = [:]

    enum Opening { case creating, existing, readOnly }
    /// `creating`: a file that isn't there is made. A file that isn't a database fails here, before anything is written to it.
    init(url: URL, _ opening: Opening = .creating) throws {
        let access = switch opening {
        case .creating: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        case .existing: SQLITE_OPEN_READWRITE
        case .readOnly: SQLITE_OPEN_READONLY
        }
        var opened: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &opened, access | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK, let opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close_v2(opened)
            throw Failure(code: code, message: message)
        }
        handle = opened
        sqlite3_extended_result_codes(opened, 1)
        sqlite3_busy_timeout(opened, 2_000)
        // The file is only read when something asks, so this is what finds out that it isn't a database.
        _ = try first("SELECT count(*) FROM sqlite_schema") { $0.int(0) }
        if opening == .creating { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
    }

    /// A database file's bytes, in memory and read-only.
    init(bytes: Data) throws {
        var opened: OpaquePointer?
        guard sqlite3_open(":memory:", &opened) == SQLITE_OK, let opened, !bytes.isEmpty, let copy = sqlite3_malloc64(UInt64(bytes.count)) else {
            sqlite3_close_v2(opened)
            throw Failure(code: SQLITE_CANTOPEN, message: "Nothing to open")
        }
        handle = opened
        let raw = copy.assumingMemoryBound(to: UInt8.self)
        bytes.copyBytes(to: raw, count: bytes.count)
        // SQLite frees the copy, whatever it says.
        try check(sqlite3_deserialize(opened, "main", raw, Int64(bytes.count), Int64(bytes.count), UInt32(SQLITE_DESERIALIZE_READONLY | SQLITE_DESERIALIZE_FREEONCLOSE)))
    }

    deinit {
        for statement in prepared.values { sqlite3_finalize(statement) }
        sqlite3_close_v2(handle)
    }

    /// Changes go to a log beside the file and are in it for good once written: the app being killed loses none, and a power cut can
    /// only lose the last few, never damage the file (`checkpoint_fullfsync` has the disk really write before the log is reused).
    func useLog() throws {
        _ = try first("PRAGMA journal_mode = WAL") { $0.text(0) }
        try execute("PRAGMA synchronous = NORMAL; PRAGMA checkpoint_fullfsync = ON")
    }

    /// The log's changes moved into the file itself, and the log emptied.
    func checkpoint() throws { _ = try first("PRAGMA wal_checkpoint(TRUNCATE)") { $0.int(0) } }

    /// The schema's version, in the file's header.
    func version() throws -> Int { try first("PRAGMA user_version") { $0.int(0) } ?? 0 }

    /// Several statements with nothing to bind.
    func execute(_ script: String) throws { try check(sqlite3_exec(handle, script, nil, nil, nil)) }

    func run(_ sql: String, _ values: [any DatabaseValue] = []) throws { _ = try step(sql, values) { _ in false } }

    func rows<Value>(_ sql: String, _ values: [any DatabaseValue] = [], _ read: (Row) throws -> Value) throws -> [Value] {
        var found: [Value] = []
        try step(sql, values) { found.append(try read($0)); return true }
        return found
    }

    func first<Value>(_ sql: String, _ values: [any DatabaseValue] = [], _ read: (Row) throws -> Value) throws -> Value? {
        var found: Value?
        try step(sql, values) { found = try read($0); return false }
        return found
    }

    func columns(of table: String) throws -> Set<String> { Set(try rows("PRAGMA table_info(\(table))") { $0.text(1) }) }

    /// All of it or none of it, whatever fails or whenever the app ends.
    func transaction<Value>(_ body: () throws -> Value) throws -> Value {
        try run("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try run("COMMIT")
            return value
        } catch {
            // Some failures (a full disk) have already undone it; then there's nothing left to undo.
            if sqlite3_get_autocommit(handle) == 0 { try? run("ROLLBACK") }
            throw error
        }
    }

    /// Runs a statement, handing each row to `row` until it says to stop.
    private func step(_ sql: String, _ values: [any DatabaseValue], _ row: (Row) throws -> Bool) throws {
        let statement = try statement(sql)
        defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
        precondition(Int(sqlite3_bind_parameter_count(statement)) == values.count, "\(values.count) values for \(sql)")
        for (index, value) in values.enumerated() { try check(value.bind(to: statement, at: Int32(index + 1))) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: if try !row(Row(statement: statement)) { return }
            case SQLITE_DONE: return
            case let code: throw failure(code)
            }
        }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        if let known = prepared[sql] { return known }
        var made: OpaquePointer?
        try check(sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &made, nil))
        guard let made else { throw Failure(code: SQLITE_MISUSE, message: "An empty statement") }
        prepared[sql] = made
        return made
    }

    private func check(_ code: Int32) throws { if code != SQLITE_OK { throw failure(code) } }
    private func failure(_ code: Int32) -> Failure {
        let extended = sqlite3_extended_errcode(handle)
        return Failure(code: extended & 0xFF == code & 0xFF ? extended : code, message: String(cString: sqlite3_errmsg(handle)))
    }

    /// The row a statement is on. Good only inside the closure it's handed to.
    struct Row {
        fileprivate let statement: OpaquePointer

        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        func text(_ column: Int32) -> String {
            // The text first, then its length, as SQLite asks.
            guard let bytes = sqlite3_column_text(statement, column) else { return "" }
            return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, column))), as: UTF8.self)
        }
        func data(_ column: Int32) -> Data? {
            guard let bytes = sqlite3_column_blob(statement, column) else { return nil }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
        }
        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func date(_ column: Int32) -> Date { Date(timeIntervalSinceReferenceDate: double(column)) }

        func optional<Value>(_ column: Int32, _ read: (Int32) -> Value) -> Value? { isNull(column) ? nil : read(column) }
        func url(_ column: Int32) -> URL? { optional(column, text).flatMap { URL(string: $0) } }
        func bool(_ column: Int32) -> Bool? { optional(column) { int($0) != 0 } }
    }
}

/// What a statement can be given.
protocol DatabaseValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32
}

/// SQLite takes its own copy: a Swift string's bytes are only there during the call.
private let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

extension String: DatabaseValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        // Bound apart: an empty string's bytes may have no address, and SQLite takes that as null.
        guard !isEmpty else { return sqlite3_bind_text(statement, index, "", 0, copied) }
        var text = self
        return text.withUTF8 { bytes in
            bytes.withMemoryRebound(to: CChar.self) { sqlite3_bind_text(statement, index, $0.baseAddress, Int32($0.count), copied) }
        }
    }
}
extension Double: DatabaseValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 { sqlite3_bind_double(statement, index, self) }
}
extension Int: DatabaseValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 { sqlite3_bind_int64(statement, index, Int64(self)) }
}
extension Bool: DatabaseValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 { sqlite3_bind_int64(statement, index, self ? 1 : 0) }
}
extension Date: DatabaseValue {
    /// As Swift holds it (seconds since 2001), so a date comes back exactly as it went in.
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 { timeIntervalSinceReferenceDate.bind(to: statement, at: index) }
}
extension URL: DatabaseValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 { absoluteString.bind(to: statement, at: index) }
}
extension Data: DatabaseValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        withUnsafeBytes { $0.isEmpty ? sqlite3_bind_zeroblob(statement, index, 0) : sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), copied) }
    }
}
extension Optional: DatabaseValue where Wrapped: DatabaseValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        switch self {
        case .some(let value): value.bind(to: statement, at: index)
        case .none: sqlite3_bind_null(statement, index)
        }
    }
}

// MARK: Videos and channels as rows

extension FeedVideo {
    /// The columns every table that lists videos has, in the order `values` and `init(_:from:)` use.
    static let columns = ["id", "title", "channel", "channel_title", "duration", "published", "published_within", "avatar", "thumbnail", "members_only", "live", "views"]
    static let columnTypes = """
        id TEXT NOT NULL, title TEXT NOT NULL, channel TEXT NOT NULL, channel_title TEXT NOT NULL, duration REAL, published REAL, \
        published_within REAL, avatar TEXT, thumbnail TEXT, members_only INTEGER, live INTEGER, views TEXT
        """
    var values: [any DatabaseValue] {
        [id, title, channelID, channelTitle, duration, timestamp, timestampResolution, avatarURL, thumbnailURL, membersOnly, live, views]
    }
    /// Exactly what was written, its views as they were.
    init(_ row: Database.Row, from first: Int32 = 0) {
        id = row.text(first); title = row.text(first + 1); channelID = row.text(first + 2); channelTitle = row.text(first + 3)
        duration = row.optional(first + 4, row.double); timestamp = row.optional(first + 5, row.double)
        timestampResolution = row.optional(first + 6, row.double)
        avatarURL = row.url(first + 7); thumbnailURL = row.url(first + 8)
        membersOnly = row.bool(first + 9); live = row.bool(first + 10); views = row.optional(first + 11, row.text)
    }
}

extension Channel {
    init(_ row: Database.Row) { self.init(id: row.text(0), title: row.text(1), avatarURL: row.url(2)) }
}

/// "?, ?, ?" for a statement's values.
func placeholders(_ count: Int) -> String { Array(repeating: "?", count: count).joined(separator: ", ") }
