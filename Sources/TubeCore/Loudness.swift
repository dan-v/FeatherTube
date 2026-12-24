import Foundation

/// Even loudness between videos, as youtube.com does it: YouTube says how far each one's sound is above its usual level
/// (`loudnessDb`, 0 at about -14 LUFS), and a louder one is turned down by that much. A quieter one plays as it is: turning it up
/// would clip its peaks.
public enum Loudness {
    /// What to multiply the volume by: 1 for a quiet video, or one whose level isn't known.
    public static func gain(_ loudness: Double?) -> Float {
        guard let loudness, loudness.isFinite, loudness > 0 else { return 1 }
        // No real video is 30 dB over; a level that says so is wrong, and mustn't silence it.
        return loudness > 30 ? 1 : Float(pow(10, -loudness / 20))
    }
}
