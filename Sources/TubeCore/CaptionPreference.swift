import Foundation

public enum CaptionPreference {
    public static let rewindKey = "captionRewindSeconds"
    public static let rewindOptions = [5, 10, 15, 30]
    public static let defaultRewindSeconds = 10

    /// The bare language of a track ID or a language code: "auto:pt-BR-orig" and "pt" are both "pt".
    static func base(_ code: String) -> String {
        let plain = code.replacingOccurrences(of: "auto:", with: "").replacingOccurrences(of: "-orig", with: "").lowercased()
        return plain.split(separator: "-").first.map(String.init) ?? plain
    }

    /// A dubbed video has an "-orig" auto track for each dub. The one to offer is in the language spoken in the audio that plays,
    /// else one you read. Taken from a dictionary, this was a different language each launch: German, then Japanese, on an English video.
    public static func automaticOriginal(keys: [String], spokenLanguage: String?, languages: [String]) -> String? {
        let originals = keys.filter { $0.hasSuffix("-orig") }.sorted()
        for wanted in [spokenLanguage].compactMap({ $0 }) + languages {
            if let match = originals.first(where: { base($0) == base(wanted) }) { return match }
        }
        return originals.first
    }

    public static func choose(ids: [String], languages: [String], explicit: String?) -> String? {
        if let explicit, ids.contains(explicit) { return explicit }
        for preferred in languages {
            let matches = ids.filter { base($0) == base(preferred) }
            if let manual = matches.first(where: { !$0.hasPrefix("auto:") }) { return manual }
            if let automatic = matches.first { return automatic }
        }
        return ids.first { !$0.hasPrefix("auto:") } ?? ids.first
    }
}

/// The system's "show captions" setting (Accessibility › Captions, and the Media Accessibility display type).
public enum SystemCaptionDisplay: Sendable, Equatable {
    /// Only captions a video forces on (foreign dialogue, signs). The app has none of these, so nothing is shown.
    case forcedOnly
    /// Captions when the audio isn't in a language you read.
    case automatic
    /// Captions always.
    case alwaysOn
}

extension CaptionPreference {
    /// On a profile that never chose captions, the track the system's setting asks for, or nil.
    /// `captionLanguages` are the languages chosen in the system's caption settings; `preferredLanguages` the Mac's.
    /// Automatic shows captions only when the spoken language is known and isn't one you read, and only in one you read:
    /// subtitles in the language already spoken are no help to someone who doesn't follow it.
    public static func systemChoice(display: SystemCaptionDisplay, ids: [String], captionLanguages: [String],
                                    preferredLanguages: [String], spokenLanguage: String?) -> String? {
        guard !ids.isEmpty else { return nil }
        var languages: [String] = []
        for language in captionLanguages + preferredLanguages where !languages.contains(language) { languages.append(language) }
        switch display {
        case .forcedOnly: return nil
        case .alwaysOn: return choose(ids: ids, languages: languages, explicit: nil)
        case .automatic:
            guard let spokenLanguage, !spokenLanguage.isEmpty else { return nil }
            let read = languages.map(base)
            guard !read.contains(base(spokenLanguage)) else { return nil }
            for wanted in read {
                let matches = ids.filter { base($0) == wanted }
                if let manual = matches.first(where: { !$0.hasPrefix("auto:") }) ?? matches.first { return manual }
            }
            return nil
        }
    }
}
