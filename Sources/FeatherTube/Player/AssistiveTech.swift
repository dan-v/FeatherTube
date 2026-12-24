import AppKit

/// Whether VoiceOver or Switch Control is on. Controls that come and go with the pointer stay up for them: away, they'd be out of
/// their reach.
@MainActor final class AssistiveTech {
    /// Set by the checks too, which can't turn them on.
    var on: Bool { didSet { if on != oldValue { changed() } } }
    private let changed: () -> Void
    private var observations: [NSKeyValueObservation] = []

    init(changed: @escaping () -> Void) {
        self.changed = changed
        on = Self.running
        observations = [\NSWorkspace.isVoiceOverEnabled, \.isSwitchControlEnabled].map { setting in
            NSWorkspace.shared.observe(setting) { [weak self] _, _ in Task { @MainActor in self?.on = Self.running } }
        }
    }

    private static var running: Bool { NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled }
}
