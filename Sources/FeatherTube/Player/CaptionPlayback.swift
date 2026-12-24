import AVFoundation
import Observation
import TubeCore

struct CaptionTrack: Identifiable, Hashable {
    let id: String
    let label: String
    let url: URL
}

/// Captions on their own observable object: only the overlay and the CC button watch it, so a cue
/// change never re-renders the page. The player reports the next change and each seek; nothing
/// polls. Caption files are fetched without cookies, only when shown.
@MainActor @Observable
final class CaptionPlayback {
    private(set) var text: String?
    private(set) var tracks: [CaptionTrack] = []
    private(set) var selected: String?
    private(set) var error: String?
    /// The system's caption style where you changed it, the app's own look elsewhere.
    private(set) var appearance: CaptionAppearance
    @ObservationIgnored var settings: SystemCaptionSettings {
        didSet { refreshAppearance() }
    }
    /// A profile that never chose captions, on a Mac whose caption setting asks for them: the track to turn on once the video is
    /// playing. Not before: the first frame never waits on a caption file.
    @ObservationIgnored private var systemTrack: String?
    @ObservationIgnored private var settingsObserver: NSObjectProtocol?
    private let player: AVPlayer
    private let defaults: UserDefaults
    private var cues: [CaptionCue] = []
    /// The last file read, for turning captions off and on. By track, not address: a recovery brings new addresses.
    @ObservationIgnored private var cached: (track: CaptionTrack, cues: [CaptionCue])?
    @ObservationIgnored private var boundary: Any?
    @ObservationIgnored private var nextChange: Double?
    @ObservationIgnored private var rewindBoundary: Any?
    @ObservationIgnored private var rewindID: UUID?
    @ObservationIgnored private var rewindReturnTime: CMTime = .invalid
    /// Where the video ended, until it's somewhere else: a jump or a file that arrives after the end mustn't bring its cue back.
    @ObservationIgnored private var endedAt: Double?
    private var jump: NSObjectProtocol?
    private var load: Task<Void, Never>?
    private static let session: ReplaceableSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        return ReplaceableSession(configuration)
    }()

    init(player: AVPlayer, settings: SystemCaptionSettings = .live, defaults: UserDefaults = .standard) {
        self.player = player
        self.defaults = defaults
        self.settings = settings
        appearance = settings.appearance()
        settingsObserver = NotificationCenter.default.addObserver(forName: SystemCaptionSettings.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAppearance() }
        }
    }

    private func refreshAppearance() {
        let next = settings.appearance()
        if appearance != next { appearance = next }
    }

    /// A new video: offer its tracks and, if captions were on last time, pick up the preferred one. With no choice ever made,
    /// the system's caption setting decides, once playback has started (`playbackStarted`).
    func setTracks(_ tracks: [CaptionTrack], spokenLanguage: String? = nil) {
        refreshAppearance()
        systemTrack = nil
        endedAt = nil
        endRewindCaptions()
        stopShowing()
        if let cached, !tracks.contains(cached.track) { self.cached = nil }   // another video's "en" is another file
        self.tracks = tracks
        selected = nil; error = nil
        if defaults.bool(forKey: PreferenceKey.captionsOn), let track = preferredTrack {
            show(track, remember: false)
        } else if defaults.object(forKey: PreferenceKey.captionsOn) == nil {
            systemTrack = CaptionPreference.systemChoice(display: settings.display(), ids: tracks.map(\.id), captionLanguages: settings.languages(),
                                                         preferredLanguages: Locale.preferredLanguages, spokenLanguage: spokenLanguage)
        }
    }

    /// The same video from a new stream (a recovery, another quality): its tracks at their new addresses. The old ones expire, so
    /// turning captions on after a long pause failed every time. What's showing stays as it is.
    func renewTracks(_ renewed: [CaptionTrack]) {
        guard !renewed.isEmpty, renewed != tracks else { return }
        let showing = tracks.first { $0.id == selected }
        tracks = renewed
        if let showing, !renewed.contains(where: { $0.id == showing.id }) { tracks.append(showing) }
        if let cached, let track = tracks.first(where: { $0.id == cached.track.id }) { self.cached = (track, cached.cues) }
        error = nil
    }

    /// The first frame is up: now the system's caption setting can turn captions on, without the start ever waiting for them.
    /// Unless you already chose since setTracks.
    func playbackStarted() {
        guard let id = systemTrack else { return }
        systemTrack = nil
        guard selected == nil, rewindID == nil, defaults.object(forKey: PreferenceKey.captionsOn) == nil, tracks.contains(where: { $0.id == id }) else { return }
        applySelection(id, remember: false, updatePreference: false)
    }

    func select(_ id: String?, remember: Bool = true) {
        systemTrack = nil
        clearRewindBoundary()
        applySelection(id, remember: remember, updatePreference: true)
    }

    private func applySelection(_ id: String?, remember: Bool, updatePreference: Bool) {
        error = nil
        if updatePreference { defaults.set(id != nil, forKey: PreferenceKey.captionsOn) }
        guard let id, let track = tracks.first(where: { $0.id == id }) else { stopShowing(); selected = nil; return }
        show(track, remember: remember)
    }

    /// If captions are already on, leave that track alone. Repeated rewinds keep the original return point.
    func beginRewindCaptions(until seconds: Double) -> UUID? {
        if let rewindID {
            if let rewindBoundary { player.removeTimeObserver(rewindBoundary); self.rewindBoundary = nil }
            return rewindID
        }
        guard selected == nil, let preferred = preferredTrack?.id else { return nil }
        let id = UUID()
        rewindID = id
        applySelection(preferred, remember: false, updatePreference: false)
        rewindReturnTime = CMTime(seconds: seconds, preferredTimescale: 600)
        return id
    }

    func finishRewindSeek(id: UUID, succeeded: Bool) {
        guard rewindID == id else { return }
        let time = rewindReturnTime
        guard succeeded, player.currentTime() < time else { endRewindCaptions(id: id); return }
        rewindBoundary = player.addBoundaryTimeObserver(forTimes: [NSValue(time: time)], queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                self?.endRewindCaptions(id: id)
            }
        }
    }

    /// A segment skipped on the way back to where the rewind began doesn't end its captions.
    func rewindLasts(to seconds: Double) -> Bool { rewindID != nil && seconds < rewindReturnTime.seconds }

    func endRewindCaptions(id: UUID? = nil) {
        guard let active = rewindID, id == nil || id == active else { return }
        clearRewindBoundary()
        applySelection(nil, remember: false, updatePreference: false)
    }

    private func clearRewindBoundary() {
        if let rewindBoundary { player.removeTimeObserver(rewindBoundary) }
        rewindBoundary = nil
        rewindID = nil
        rewindReturnTime = .invalid
    }

    func dismissError() { error = nil }
    /// A cue can run past the video's end, where no boundary fires, and would sit over Replay. Seeking back brings it again.
    func videoEnded() {
        endedAt = player.currentTime().seconds
        if text != nil { text = nil }
    }

    func toggle() {
        let preferred = preferredTrack?.id
        // Nothing to turn on: the preference for later videos stays as it was.
        guard selected != nil || preferred != nil else { return }
        select(selected == nil ? preferred : nil, remember: false)
    }

    var preferredTrack: CaptionTrack? {
        let id = CaptionPreference.choose(ids: tracks.map(\.id), languages: Locale.preferredLanguages,
                                          explicit: defaults.string(forKey: PreferenceKey.captionsTrack))
        return tracks.first { $0.id == id }
    }

    private func show(_ track: CaptionTrack, remember: Bool) {
        if remember { defaults.set(track.id, forKey: PreferenceKey.captionsTrack) }
        stopShowing()
        selected = track.id
        load = Task { [weak self] in
            do {
                guard let self else { return }
                let cues = try await self.loadCues(for: track)
                guard !Task.isCancelled, self.selected == track.id else { return }
                self.install(cues)
            } catch {
                guard let self, !Task.isCancelled, self.selected == track.id else { return }
                self.stopShowing(); self.selected = nil
                self.error = "Captions couldn’t be loaded. Turn them on to try again."
            }
        }
    }

    func loadCues(for track: CaptionTrack) async throws -> [CaptionCue] {
        if let cached, cached.track.id == track.id { return cached.cues }
        var source = track, cues: [CaptionCue]
        while true {
            do { cues = try await Self.fetchCues(for: source); break }
            catch {
                // The address was renewed while the old one was being read.
                try Task.checkCancellation()
                guard let renewed = tracks.first(where: { $0.id == track.id }), renewed != source else { throw error }
                source = renewed
            }
        }
        try Task.checkCancellation()
        cached = (tracks.first { $0.id == track.id } ?? source, cues)
        return cues
    }

    struct HTTPFailure: LocalizedError {
        let status: Int
        var errorDescription: String? { "The caption server returned HTTP \(status)." }
    }

    static func fetchCues(for track: CaptionTrack) async throws -> [CaptionCue] {
        let (data, response) = try await Self.session.data(for: URLRequest(url: track.url))
        if let response = response as? HTTPURLResponse, response.statusCode != 200 { throw HTTPFailure(status: response.statusCode) }
        try Task.checkCancellation()
        let cues = await Task.detached(priority: .userInitiated) { WebVTT.parse(String(decoding: data, as: UTF8.self)) }.value
        try Task.checkCancellation()
        guard !cues.isEmpty else { throw URLError(.cannotParseResponse) }
        return cues
    }

    private func install(_ cues: [CaptionCue]) {
        self.cues = cues
        observeJumps()
        refresh()
    }

    private func observeJumps() {
        guard jump == nil else { return }
        jump = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Shows the cue for where the player is and waits for the next change. `reached` is the change that just came: the clock can
    /// read a moment short of it.
    private func refresh(reached: Double? = nil) {
        while true {
            let now = player.currentTime().seconds
            var at = now.isFinite ? now : 0
            if let reached, reached > at, reached - at < 0.25 { at = reached }
            if let endedAt {
                guard at < endedAt - 0.1 else { return stopWaiting() }
                self.endedAt = nil
            }
            let next = WebVTT.active(in: cues, at: at)?.text
            if text != next { text = next }
            guard waitForChange(after: at) else { return }
            // One that passed while the observer was being added would never be reported: look again.
            guard let change = nextChange, player.currentTime().seconds >= change else { return }
        }
    }

    /// Asks the player for the one time the caption changes next. False when it's already waiting for it, or there is none.
    private func waitForChange(after time: Double) -> Bool {
        let change = WebVTT.nextChange(in: cues, after: time)
        if let change, change == nextChange { return false }
        stopWaiting()
        guard let change else { return false }
        nextChange = change
        boundary = player.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: change, preferredTimescale: 1000))], queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                // One already on its way when a seek asked for another is out of date.
                if let self, self.nextChange == change { self.refresh(reached: change) }
            }
        }
        return true
    }

    private func stopWaiting() {
        if let boundary { player.removeTimeObserver(boundary) }
        boundary = nil; nextChange = nil
    }

    private func stopShowing() {
        load?.cancel(); load = nil
        stopWaiting()
        if let jump { NotificationCenter.default.removeObserver(jump); self.jump = nil }
        cues = []
        if text != nil { text = nil }
    }
}
