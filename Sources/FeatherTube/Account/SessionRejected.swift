import Foundation
import TubeCore

/// YouTube answered, but not as this account: the saved cookies no longer sign in.
struct SessionRejected: LocalizedError {
    /// False when the direct read just can't use these cookies (no SAPISID); the helper still might.
    var certain = true
    var errorDescription: String? { FailureMessage.Kind.sessionRejected.message }
}
