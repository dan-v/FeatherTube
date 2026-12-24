import Foundation

/// The preferences a personal backup carries, and what a restored value may be. Everything is checked
/// before anything on disk changes, so one bad value rejects the whole backup.
public enum BackupPreferences {
    public struct Invalid: Error, Equatable {
        public let message: String
    }

    public static let keys = [PreferenceKey.maxHeight, PreferenceKey.playbackRate, PreferenceKey.volume, PreferenceKey.channelRates, PreferenceKey.captionsOn, PreferenceKey.captionsTrack, CaptionPreference.rewindKey, PreferenceKey.preferredAudioLanguage, PreferenceKey.evenVolume, PreferenceKey.cardWidth, PreferenceKey.continuesQueue, PreferenceKey.sponsorBlockEnabled, PreferenceKey.skipCategories]

    /// A property list hands booleans back as NSNumber too; true must not pass as a volume of 1.
    private static func isBool(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

    /// A merge keeps this Mac's preferences, but channel speeds are a collection: the backup's fill in, and a channel with its speed on both sides keeps this Mac's.
    public static func mergedChannelRates(current: [String: NSNumber], backup: [String: NSNumber]) -> [String: NSNumber] {
        current.merging(backup) { mine, _ in mine }
    }

    /// Throws `Invalid` unless `value` is acceptable for `key`. Unknown keys aren't this function's concern; callers drop them.
    public static func validate(_ key: String, _ value: Any) throws {
        switch key {
        case PreferenceKey.maxHeight, PreferenceKey.playbackRate, PreferenceKey.volume, PreferenceKey.cardWidth:
            let bounds: ClosedRange<Double> = key == PreferenceKey.maxHeight ? 144...4320 : key == PreferenceKey.volume ? 0...1 : key == PreferenceKey.cardWidth ? 160...640 : 0.25...4
            guard let number = value as? NSNumber, !isBool(number), number.doubleValue.isFinite, bounds.contains(number.doubleValue), key != PreferenceKey.maxHeight || number.doubleValue == number.doubleValue.rounded() else { throw Invalid(message: "The backup has an invalid \(key) preference.") }
        case CaptionPreference.rewindKey:
            guard let number = value as? NSNumber, !isBool(number),
                  CaptionPreference.rewindOptions.contains(where: { Double($0) == number.doubleValue }) else {
                throw Invalid(message: "The backup has an invalid caption rewind interval.")
            }
        case PreferenceKey.captionsOn, PreferenceKey.evenVolume, PreferenceKey.continuesQueue, PreferenceKey.sponsorBlockEnabled:
            guard let number = value as? NSNumber, isBool(number) else { throw Invalid(message: "The backup has an invalid toggle preference.") }
        case PreferenceKey.skipCategories:
            guard let categories = value as? [String], categories.allSatisfy(SponsorRanges.allCategories.contains) else { throw Invalid(message: "The backup has invalid skip categories.") }
        case PreferenceKey.channelRates:
            guard let rates = value as? [String: NSNumber], rates.count <= 10_000,
                  rates.allSatisfy({ $0.key.count <= 64 && !isBool($0.value) && $0.value.doubleValue.isFinite && (0.25...4).contains($0.value.doubleValue) }) else { throw Invalid(message: "The backup has invalid channel speeds.") }
        default:
            guard let text = value as? String, text.count <= 200 else { throw Invalid(message: "The backup has invalid language preferences.") }
        }
    }
}
