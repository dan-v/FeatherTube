/// The names of the preferences that more than one file reads or writes, each said once. One that belongs to a single type
/// stays with it (`CaptionPreference.rewindKey`, `HoverPreview.settingKey`). Changing a name loses what people have saved.
public enum PreferenceKey {
    // Playback. A backup carries these (`BackupPreferences`).
    public static let maxHeight = "maxHeight"
    public static let playbackRate = "playbackRate"
    public static let channelRates = "channelRates"
    public static let volume = "volume"
    public static let evenVolume = "evenVolume"
    public static let preferredAudioLanguage = "preferredAudioLanguage"
    public static let captionsOn = "captionsOn"
    public static let captionsTrack = "captionsTrack"
    public static let continuesQueue = "continuesQueue"
    public static let sponsorBlockEnabled = "sponsorBlockEnabled"
    public static let skipCategories = "skipCategories"
    public static let cardWidth = "cardWidth"

    // The session, kept in `PremiumSession.preferences`. Nothing secret: the cookies are in the Keychain.
    public static let sessionDisconnected = "sessionDisconnected"
    public static let accountName = "accountName"
    public static let accountHandle = "accountHandle"
    /// The browser profile the session came from. It says Chrome because that was the only browser at first.
    public static let browserProfileBookmark = "chromeProfileBookmark"
    public static let browserProfileKind = "browserProfileKind"
    /// Whether the app read that browser itself, or the helper did: the same one refreshes the session.
    public static let browserReadByApp = "browserReadByApp"
    public static let browserSessionRefreshedAt = "browserSessionRefreshedAt"
}
