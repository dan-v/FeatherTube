import AVFoundation

/// Everything `PlayerModel` watches on one installed item: its status and picture size, its end, a failure and time jumps, the
/// player's boundary times kept for it (progress checkpoints, the queue's preparation) and its buffer widening. Made in
/// `install` before the item goes in; `cancel()` lets go of all of it when another item goes in or none does.
///
/// An event reaches the model only while its item is still the player's (`isCurrent`): one check, here, instead of one in
/// every callback. A notification that comes late for an item already replaced (AVFoundation posts them asynchronously)
/// does nothing.
@MainActor final class PlayerItemObservers {
    enum Event {
        /// The status changed; the model reads it from the item, which may have moved on since.
        case status
        /// The picture's size, once it has one.
        case presentationSize(CGSize)
        case reachedEnd
        case failedToPlayToEnd(message: String, error: Error?)
        case timeJumped
        /// Another two minutes into the video (`addCheckpoints`).
        case checkpoint
        /// Close enough to the end to prepare the queue's next video (`setQueuePreparation`).
        case queuePreparation
    }

    private(set) weak var item: AVPlayerItem?
    private let player: AVPlayer
    private let deliver: (Event, AVPlayerItem) -> Void
    private var keyValueObservations: [NSKeyValueObservation] = []
    private var notifications: [NSObjectProtocol] = []
    private var checkpoints: Any?
    private var queuePreparation: Any?
    private var cancelled = false
    /// Widens the buffer once the item has played a while (`PlayerModel.scheduleBufferWidening`); a new one replaces it.
    var bufferWidening: Task<Void, Never>? { didSet { oldValue?.cancel() } }

    init(item: AVPlayerItem, player: AVPlayer, deliver: @escaping (Event, AVPlayerItem) -> Void) {
        self.item = item; self.player = player; self.deliver = deliver
        keyValueObservations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in self?.receive(.status, from: item) }
        })
        keyValueObservations.append(item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
            let size = item.presentationSize
            guard size.width > 0, size.height > 0 else { return }
            Task { @MainActor [weak self] in self?.receive(.presentationSize(size), from: item) }
        })
        let center = NotificationCenter.default
        notifications.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let item else { return }
                self?.receive(.reachedEnd, from: item)
            }
        })
        notifications.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak item] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = error?.localizedDescription ?? "Playback was interrupted. Try opening the video again."
            Task { @MainActor in
                guard let item else { return }
                self?.receive(.failedToPlayToEnd(message: message, error: error), from: item)
            }
        })
        notifications.append(center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let item else { return }
                self?.receive(.timeJumped, from: item)
            }
        })
    }

    /// Its item is still the player's, and nothing has let go of these observers.
    var isCurrent: Bool { !cancelled && item != nil && player.currentItem === item }

    private func receive(_ event: Event, from item: AVPlayerItem) {
        guard !cancelled, self.item === item, player.currentItem === item else { return }
        deliver(event, item)
    }

    var hasCheckpoints: Bool { checkpoints != nil }

    /// Progress checkpoints at these times of the item, once.
    func addCheckpoints(at times: [CMTime]) {
        guard checkpoints == nil, !times.isEmpty, let item else { return }
        checkpoints = player.addBoundaryTimeObserver(forTimes: times.map { NSValue(time: $0) }, queue: .main) { [weak self, weak item] in
            MainActor.assumeIsolated {
                guard let item else { return }
                self?.receive(.checkpoint, from: item)
            }
        }
    }

    /// The moment to prepare the queue's next video, replacing any earlier one; nil only removes it.
    func setQueuePreparation(at time: CMTime?) {
        if let queuePreparation { player.removeTimeObserver(queuePreparation); self.queuePreparation = nil }
        guard let time, let item else { return }
        queuePreparation = player.addBoundaryTimeObserver(forTimes: [NSValue(time: time)], queue: .main) { [weak self, weak item] in
            MainActor.assumeIsolated {
                guard let item else { return }
                self?.receive(.queuePreparation, from: item)
            }
        }
    }

    /// Lets go of everything: KVO, notifications, the player's boundary times and the buffer widening. Events already on
    /// their way are dropped by `receive`.
    func cancel() {
        cancelled = true
        if let checkpoints { player.removeTimeObserver(checkpoints); self.checkpoints = nil }
        if let queuePreparation { player.removeTimeObserver(queuePreparation); self.queuePreparation = nil }
        bufferWidening = nil
        keyValueObservations.forEach { $0.invalidate() }
        keyValueObservations = []
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        notifications = []
    }
}
