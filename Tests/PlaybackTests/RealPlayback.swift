import Foundation

/// Whether the tests that play real video for seconds at a time are to run (`scripts/yt check`).
enum RealPlayback { static let wanted = ProcessInfo.processInfo.environment["FEATHERTUBE_REAL_PLAYBACK"] != nil }
