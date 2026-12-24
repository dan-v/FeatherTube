import Foundation

/// How long videos take to finish from where they were left, at their speed.
public enum WatchTime {
    /// Seconds of wall-clock time; nil when the length is unknown (live streams, premieres).
    public static func remaining(duration: Double?, resume: Double?, rate: Double) -> Double? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return max(0, duration - min(duration, max(0, resume ?? 0))) / max(0.25, rate)
    }

    /// With a speed per video (a channel's remembered speed, else the usual one).
    public static func total(_ videos: [FeedVideo], rate: (FeedVideo) -> Double, resume: (String) -> Double?) -> Double {
        videos.reduce(0) { $0 + (remaining(duration: $1.duration, resume: resume($1.id), rate: rate($1)) ?? 0) }
    }

    /// "45 min", "1 hr", "6 hr 12 min".
    public static func label(_ seconds: Double) -> String {
        guard seconds.isFinite, abs(seconds) < 1e12 else { return "0 min" }   // a corrupt length must not trap the conversion
        let minutes = max(0, Int((seconds / 60).rounded()))
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }
}
