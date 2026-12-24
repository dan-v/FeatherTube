import SwiftUI
import TubeCore

/// The app's one empty and failure message: a glyph, a short title, a line or two of detail and at most two actions.
/// No box behind it. Page size centres in what it's given (at least 320 tall); compact (queue, popovers) is a glyph
/// and the detail. On the stage it's the same thing in white on black.
struct PageMessage<Actions: View>: View {
    enum Size { case page, compact }
    let symbol: String
    var title: String? = nil
    var detail: String? = nil
    var size = Size.page
    var onVideo = false
    @ViewBuilder var actions: Actions

    var body: some View {
        let secondary: Color = onVideo ? TubeStyle.onVideoSecondary : .secondary
        VStack(spacing: 0) {
            Image(systemName: symbol).font(size == .page ? Icon.message : .system(size: 20, weight: .medium))
                .foregroundStyle(secondary)
                .accessibilityHidden(true)
            if let title, size == .page {
                Text(title).tubeHeading(.sectionTitle).foregroundStyle(onVideo ? .white : .primary)
                    .multilineTextAlignment(.center)
                    .padding(.top, Space.s12)
            }
            if let detail, !detail.isEmpty {
                Text(detail).tubeFont(.body).foregroundStyle(secondary)
                    .multilineTextAlignment(.center).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)
                    .padding(.top, size == .page && title != nil ? Space.s4 : Space.s8)
            }
            HStack(spacing: Space.s8) { actions }
                .padding(.top, Space.s16)
        }
        .environment(\.colorScheme, onVideo ? .dark : colorScheme)
        .padding(Space.s24)
        .frame(maxWidth: .infinity, minHeight: size == .page && !onVideo ? 320 : nil)
        .accessibilityElement(children: .contain)
    }
    @Environment(\.colorScheme) private var colorScheme
}

extension View {
    /// Down the middle of its page rather than at the top of it, for a message with the page to itself.
    @ViewBuilder func pageCentered(_ centered: Bool = true) -> some View {
        if centered { containerRelativeFrame(.vertical) { height, _ in max(320, height - 96) } } else { self }
    }
}

extension PageMessage where Actions == EmptyView {
    init(symbol: String, title: String? = nil, detail: String? = nil, size: Size = .page, onVideo: Bool = false) {
        self.init(symbol: symbol, title: title, detail: detail, size: size, onVideo: onVideo) { EmptyView() }
    }
}

extension PageMessage {
    /// A page, or a part of one, that failed to load: what for, in `summary`'s words and with its symbol.
    init(failed title: String, _ raw: String, @ViewBuilder actions: () -> Actions) {
        let summary = FailureMessage.pageSummary(raw)
        self.init(symbol: FailureMessage.Kind(message: summary).symbol, title: title, detail: summary, actions: actions)
    }
}

/// Something failed on a page that still has content: a raised strip with the glyph, the sentence, one neutral pill and a quiet ×.
struct InlineBanner<Action: View>: View {
    var symbol = "exclamationmark.circle"
    let text: String
    var help: String? = nil
    var dismiss: (() -> Void)? = nil
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .center, spacing: Space.s12) {
            Image(systemName: symbol).font(Icon.regular).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).tubeFont(.body).lineLimit(4).help(help ?? text).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            action.pageButtons()
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(QuietButtonStyle(font: Icon.small)).help("Dismiss").accessibilityLabel("Dismiss")
            }
        }
        .padding(Space.s12)
        .background(Surface.raised, in: Radius.shape(Radius.card))
    }
}

/// Waiting on something small: a spinner and a line of meta text, on one line.
struct InlineProgress: View {
    let text: String
    var body: some View {
        HStack(spacing: Space.s8) {
            ProgressView().controlSize(.small)
            Text(text).font(TubeStyle.meta).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

extension FailureMessage.Kind {
    /// The stage's short title for this failure, and the one line under it.
    func stageText(message: String) -> (title: String, detail: String) {
        switch self {
        case .offline: ("You’re offline", "Reconnect, then try again.")
        case .privateVideo: ("This video is private", "Only people its owner invited can watch it.")
        case .membersOnly: ("This video is for channel members", "Only members of this channel can watch it.")
        case .ageRestricted: ("YouTube asks to confirm your age", "Open it on YouTube, signed in to the same account.")
        case .regionBlocked: ("Not available in your country", "YouTube doesn’t offer this video where you are.")
        case .upcoming: ("This video hasn’t started yet", "It can play once the premiere or stream begins.")
        case .justEnded: ("This live stream just ended", "YouTube is still preparing the recording. Try again later.")
        case .removed: ("This video is no longer available", "It was removed from YouTube, or its channel was closed.")
        case .sessionRejected: ("YouTube signed you out", "Sign in again to keep watching.")
        case .signInNeeded: ("YouTube wants you to sign in", "It asks that here before it plays this video.")
        case .botCheck: ("YouTube is checking this connection", "Try again in a few minutes.")
        // "This is a paid Peacock broadcast" over "FeatherTube can’t play paid channels, rentals or purchases."
        case .paid: (FailureMessage.paidHeadline(message), FailureMessage.paidTail)
        case .short: ("This is a Short", "FeatherTube doesn’t play square or vertical videos of three minutes or less.")
        case .other: ("Couldn’t play this video", message)
        }
    }
    /// What it looks like, on a page as on the stage: a broken connection only for a connection that failed.
    var symbol: String {
        switch self {
        case .offline: "wifi.slash"
        case .privateVideo: "lock"
        case .membersOnly: "star"
        case .ageRestricted: "person.badge.shield.checkmark"
        case .regionBlocked: "globe"
        case .upcoming, .justEnded: "clock"
        case .removed: "nosign"
        case .sessionRejected, .signInNeeded: "person.crop.circle.badge.exclamationmark"
        case .paid: "creditcard"
        case .short: "rectangle.portrait"
        case .botCheck, .other: "exclamationmark.triangle"
        }
    }
    /// The video's own page can do what this app can't, or at least say why.
    var offersYouTube: Bool { videoSpecific }
}

/// A page's filter field: a magnifier, the text and a clear button in a quiet capsule, a pill's height. One look for
/// Subscriptions; focus, submit and the like are the caller's modifiers on it.
struct SearchField: View {
    let prompt: String
    @Binding var text: String
    var clear: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: Space.s8) {
            Image(systemName: "magnifyingglass").font(Icon.small).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(TubeStyle.body).accessibilityLabel(prompt)
            if !text.isEmpty {
                Button { if let clear { clear() } else { text = "" } } label: { Image(systemName: "xmark.circle.fill").frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).help("Clear").accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, Space.s12).frame(height: TubeStyle.controlHeight)
        .background(Fill.hover, in: Capsule())
    }
}
