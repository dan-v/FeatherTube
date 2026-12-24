import AppKit
import SwiftUI
import TubeCore

/// One pill on the picture: a message and, usually, the action that undoes or answers it. `overVideo`, 28 high; the action is an
/// inner `Fill.onVideoPill` capsule.
struct NoticePill: View {
    let text: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: Space.s8) {
            Text(text).font(TubeStyle.bodyEmphasis)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.plain).font(TubeStyle.bodyEmphasis).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 20)
                    .background(Fill.onVideoPill, in: Capsule())
                    .contentShape(Capsule())
            }
        }
        .foregroundStyle(.white.opacity(0.92))
        .padding(.leading, Space.s12).padding(.trailing, actionTitle == nil ? Space.s12 : Space.s4).frame(height: 28)
        .environment(\.colorScheme, .dark)
        .background(Surface.overVideo, in: Capsule())
        .transition(Motion.notice)
    }
}

/// One thing just happened to playback, said over the picture with the action that undoes or answers it. Listed once here so
/// the window's stage, fullscreen and the Floating Player say the same things.
struct PlayerNotice: Identifiable {
    let id: String
    let text: String
    let actionTitle: String
    let action: () -> Void

    @MainActor static func current(_ model: PlayerModel) -> [PlayerNotice] {
        var notices: [PlayerNotice] = []
        if let message = model.captions.error {
            notices.append(PlayerNotice(id: "captions", text: message, actionTitle: "Dismiss") { model.captions.dismissError() })
        }
        if model.audioOnlyInstalled {
            notices.append(PlayerNotice(id: "audio", text: "Audio Only", actionTitle: "Show Video") { model.setAudioOnly(false) })
        }
        if model.skippedSponsor {
            notices.append(PlayerNotice(id: "sponsor", text: "Skipped " + model.skippedLabel, actionTitle: "Undo", action: model.undoSponsorSkip))
        } else if let resumed = model.resumedAt {
            let lead = model.resumedFromAccount ? "Resumed from YouTube at " : "Resumed at "
            notices.append(PlayerNotice(id: "resumed", text: lead + PlaybackTime.format(resumed),
                                        actionTitle: "Start Over", action: model.startOver))
        }
        return notices
    }
}

/// The notices that sit over the picture, the same inline and in fullscreen: what just happened and how to undo it.
struct PlayerNotices: View {
    let model: PlayerModel
    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(PlayerNotice.current(model)) { notice in
                NoticePill(text: notice.text, actionTitle: notice.actionTitle, action: notice.action)
            }
        }
        .animation(Motion.snappy, value: model.skippedSponsor)
        .animation(Motion.snappy, value: model.resumedAt)
        .animation(Motion.snappy, value: model.audioOnlyInstalled)
    }
}

/// What a failure offers, in order: only the actions that can help. The stage and the Floating Player draw the same list.
enum PlaybackFailureAction: Hashable {
    case openOnYouTube(URL), signIn, signInAgain, tryAgain

    var title: String {
        switch self {
        case .openOnYouTube: "Open on YouTube"
        case .signIn: "Sign In…"
        case .signInAgain: "Sign In Again…"
        case .tryAgain: "Try Again"
        }
    }

    static func available(for kind: FailureMessage.Kind, url: URL?) -> [PlaybackFailureAction] {
        var actions: [PlaybackFailureAction] = []
        if kind.offersYouTube, let url { actions.append(.openOnYouTube(url)) }
        if kind == .signInNeeded { actions.append(.signIn) }
        if kind == .sessionRejected { actions.append(.signInAgain) }
        if kind.retryable { actions.append(.tryAgain) }   // only when trying again might
        return actions
    }

    /// Does it, the same from the stage, full screen and the Floating Player. `activating` brings the app forward first, for a
    /// pill pressed in the Floating Player while another app is in front, since the sign-in opens in this one.
    @MainActor func perform(model: PlayerModel, activating: Bool = false) {
        switch self {
        case .openOnYouTube(let url): NSWorkspace.shared.open(url)
        case .tryAgain: model.retry()
        case .signIn, .signInAgain:
            #if !DEV_HARNESS
            if activating { NSApp.activate(ignoringOtherApps: true) }
            #endif
            model.signIn()
        }
    }
}

/// The way out of a failure: back to where the video was opened from, with that place's name, or Exit Full Screen in full screen.
typealias WayOut = (title: String, action: () -> Void)

/// "This couldn't play" over the picture, with the way out.
struct PlaybackFailureView: View {
    let model: PlayerModel

    var back: (() -> WayOut)? = nil

    var body: some View {
        if let failure = model.playbackFailure {
            let kind = FailureMessage.Kind(message: failure), text = kind.stageText(message: failure)
            // Said once, here, with only the actions that can help: Try Again only when trying again might.
            PageMessage(symbol: kind.symbol, title: text.title, detail: text.detail, onVideo: true) {
                ForEach(PlaybackFailureAction.available(for: kind, url: model.currentURL), id: \.self) { action in
                    Button(action.title) { action.perform(model: model) }
                }
                if let back = back?() { Button(back.title, action: back.action) }
            }
            .pageButtons()
            .help(failure)
            .frame(maxWidth: 480)
            .transition(.opacity)
        }
    }
}

/// What VoiceOver should hear of the notices over the picture and a failed start, said once each, wherever they're drawn
/// (the stage, full screen and the Floating Player show the same ones, and the error toast stays quiet over a failure the
/// stage shows). A view of its own, so only it redraws when they change.
struct PlaybackAnnouncer: View {
    let model: PlayerModel
    var body: some View {
        let notices = PlayerNotice.current(model).map { $0.id + "\u{1F}" + $0.text }
        let failure = model.playbackFailure
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .onChange(of: notices) { old, new in
                for notice in new where !old.contains(notice) {
                    Self.say(String(notice.split(separator: "\u{1F}", maxSplits: 1).last ?? ""))
                }
            }
            .onChange(of: failure) { _, failure in
                guard let failure else { return }
                let text = FailureMessage.Kind(message: failure).stageText(message: failure)
                Self.say(text.detail.isEmpty ? text.title : text.title + ". " + text.detail)
            }
    }
    private static func say(_ text: String) {
        guard !text.isEmpty else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
