import os
import TubeCore

/// Failures nobody is shown, or is shown without the reason, for whoever looks into it later:
/// `log show --predicate 'subsystem == "personal.FeatherTube" && category == "Failures"'`.
enum FailureLog {
    private static let log = Logger(subsystem: "personal.FeatherTube", category: "Failures")

    /// `what` was being done, as a sentence starts: "A daily backup". The reason is without IDs or addresses (`FailureMessage.logReason`).
    static func note(_ what: String, _ error: any Error) {
        log.error("\(what, privacy: .public) failed: \(FailureMessage.logReason(error.localizedDescription), privacy: .public)")
    }
}
