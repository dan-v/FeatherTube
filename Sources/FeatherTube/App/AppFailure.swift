import Foundation

struct AppFailure: LocalizedError {
    let message: String
    /// What was behind it, by kind and number, for a report. The message may quote a path or a file, and stays out of one.
    var causes: [Cause] = []
    struct Cause { let what: StaticString; var code: Int? }
    var errorDescription: String? { message }
}
