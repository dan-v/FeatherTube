import Observation
import TubeCore

/// Channels hidden from recommendations, saved in `HistoryStore` as they change; exporting and restoring everything is in Backup.swift.
@MainActor @Observable final class PersonalLibrary {
    private(set) var state: PersonalState
    var error: String?
    @ObservationIgnored let store: HistoryStore

    init(store: HistoryStore) {
        self.store = store
        state = store.load().contents.personal
    }
    func adopt(_ replacement: PersonalState) { state = replacement }

    /// Tried again when the app comes back: once a file that couldn't be read can be, what was watched and saved meanwhile joins it.
    func retryLoading(with playback: PlaybackLibrary) {
        guard let found = store.retry(mine: .init(playback: playback.state, personal: state)) else { return }
        playback.adopt(found.contents.playback, found.condition)
        state = found.contents.personal
    }

    func isHidden(_ id: String) -> Bool { state.hiddenChannels.contains { $0.id == id } }
    func setHidden(_ channel: Channel, hidden: Bool) {
        state.hiddenChannels.removeAll { $0.id == channel.id }
        if hidden { state.hiddenChannels.append(channel) }
        state.validate()
        store.save(isHidden(channel.id) ? .hidden(channel) : .shown(id: channel.id))
    }
}
