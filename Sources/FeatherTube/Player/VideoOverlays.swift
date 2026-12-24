import AppKit
import SwiftUI
import TubeCore

/// What floats over the picture, the same on the window's stage and in full screen, in one order from the bottom: the busy
/// spinner, the end screen, the bezel, the volume, the captions and a failure; then the opening pill and the notices in the top
/// corners and the transport along the bottom. Each surface brings its own captions and transport, which follow its own
/// controls' visibility, and says where the picture's corners and the way out of a failure are.
struct VideoOverlays<Captions: View, Transport: View, Info: View>: View {
    let model: PlayerModel
    /// The way out of a failure: back to where the video was opened from, or Exit Full Screen.
    var back: (title: String, action: () -> Void)?
    /// Names what's opening under the spinner, where nothing else on screen does.
    var titleSpinner = false
    var spinnerInSight = true
    /// Room for the end screen's suggestions; without it, Replay alone.
    var wideEndScreen = true
    /// From the picture's own top corners (`leading` for the opening pill, `trailing` for the notices), clear of bars beside it.
    var corners: EdgeInsets
    /// The volume's distance from the top, inside the picture rather than in a letterbox bar.
    var hudTop: CGFloat
    let captions: Captions
    let transport: Transport
    /// Development information, under the corners and the transport.
    let info: Info

    init(model: PlayerModel, back: (title: String, action: () -> Void)? = nil, titleSpinner: Bool = false, spinnerInSight: Bool = true,
         wideEndScreen: Bool = true, corners: EdgeInsets, hudTop: CGFloat,
         @ViewBuilder captions: () -> Captions, @ViewBuilder transport: () -> Transport, @ViewBuilder info: () -> Info) {
        self.model = model; self.back = back; self.titleSpinner = titleSpinner; self.spinnerInSight = spinnerInSight
        self.wideEndScreen = wideEndScreen
        self.corners = corners; self.hudTop = hudTop
        self.captions = captions(); self.transport = transport(); self.info = info()
    }

    var body: some View {
        ZStack {
            BusySpinner(playback: model, title: titleSpinner, inSight: spinnerInSight)
            if model.phase == .ended {
                EndScreen(playback: model, wide: wideEndScreen).transition(Motion.notice)
            }
            PlayerBezel(model: model)
            VolumeHUD(model: model).frame(maxHeight: .infinity, alignment: .top).padding(.top, hudTop)
            captions
            PlaybackFailureView(model: model, back: back)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.snappy, value: model.phase == .ended)
        .overlay(alignment: .bottomLeading) { info }
        .overlay(alignment: .topLeading) { OpeningPill(model: model, inset: corners) }
        .overlay(alignment: .topTrailing) { PlayerNotices(model: model).padding(.top, corners.top).padding(.trailing, corners.trailing) }
        // Stays mounted and fades (the surface's own): building the controls on each pointer move cost a 40 ms hitch.
        .overlay(alignment: .bottom) { transport }
    }
}

extension VideoOverlays where Info == EmptyView {
    init(model: PlayerModel, back: (title: String, action: () -> Void)? = nil, titleSpinner: Bool = false, spinnerInSight: Bool = true,
         wideEndScreen: Bool = true, corners: EdgeInsets, hudTop: CGFloat,
         @ViewBuilder captions: () -> Captions, @ViewBuilder transport: () -> Transport) {
        self.init(model: model, back: back, titleSpinner: titleSpinner, spinnerInSight: spinnerInSight, wideEndScreen: wideEndScreen,
                  corners: corners, hudTop: hudTop, captions: captions, transport: transport, info: { EmptyView() })
    }
}

/// Only while another video is opening behind the one still on screen (in the Floating Player, say): the title under the stage
/// still names the old one. A quality switch has the quality pill's spinner.
private struct OpeningPill: View {
    let model: PlayerModel
    let inset: EdgeInsets
    var body: some View {
        if model.loading && model.player.currentItem != nil, let pending = model.pendingTitle, pending != model.title {
            HStack(spacing: Space.s8) { ProgressView().controlSize(.small).tint(.white); Text("Opening " + pending + "…").lineLimit(1) }
                .font(TubeStyle.bodyEmphasis).foregroundStyle(.white).environment(\.colorScheme, .dark)
                .padding(.horizontal, Space.s12).frame(height: 28).background(Surface.overVideo, in: Capsule())
                .padding(.top, inset.top).padding(.leading, inset.leading)
        }
    }
}

/// The mark that confirms a key or click, like the system volume bezel: appears, holds briefly, leaves.
struct PlayerBezel: View {
    let model: PlayerModel
    @State private var shown: PlayerBezelEvent?
    var body: some View {
        ZStack {
            if let shown {
                VStack(spacing: 2) {
                    Image(systemName: shown.symbol).font(Icon.message)
                    if let text = shown.text { Text(text).font(TubeStyle.metaEmphasis.monospacedDigit()) }
                }
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .environment(\.colorScheme, .dark)
                .background(Surface.overVideo, in: Circle())
                .transition(Motion.notice)
                .id(shown.id)
                .frame(maxWidth: .infinity, alignment: shown.edge == .leading ? .leading : shown.edge == .trailing ? .trailing : .center)
                .padding(.horizontal, 80)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .onChange(of: model.bezel) { _, event in
            withAnimation(Motion.hover) { shown = event }
        }
        .task(id: model.bezel?.id) {
            guard model.bezel != nil else { return }
            try? await Task.sleep(for: .milliseconds(550))
            if !Task.isCancelled { withAnimation(Motion.fade) { shown = nil } }
        }
    }
}

/// The volume after a scroll, an arrow key or M: a slim level on a quiet capsule at the top of the picture, like the system's
/// own, that leaves a moment after the last change. Opacity only under Reduce Motion (`Motion.notice`).
struct VolumeHUD: View {
    let model: PlayerModel
    @State private var shown = false
    var body: some View {
        let level = CGFloat(model.muted ? 0 : model.volume)
        ZStack {
            if shown {
                HStack(spacing: Space.s8) {
                    Image(systemName: level == 0 ? "speaker.slash.fill" : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill")
                        .font(Icon.small).frame(width: 18, alignment: .leading)
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.28))
                        Capsule().fill(.white).frame(width: max(0, level) * 112)
                    }.frame(width: 112, height: 4)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, Space.s12).frame(height: 28)
                .background(Surface.overVideo, in: Capsule())
                .environment(\.colorScheme, .dark)
                .transition(Motion.notice)
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int((level * 100).rounded())) percent")
        .accessibilityHidden(!shown)
        .task(id: model.volumeHUD) {
            guard model.volumeHUD != nil else { return }
            if !shown { withAnimation(Motion.hover) { shown = true } }
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { withAnimation(Motion.fade) { shown = false } }
        }
    }
}

/// Loading or stalled for longer than an ordinary start takes, over the picture: the stage's and full screen's. `title` names what's
/// opening where nothing else on screen does.
struct BusySpinner: View {
    let playback: PlayerModel
    var title = false
    /// The watch page stays mounted, faded out, while you browse: a spinner there would turn unseen through a long stall.
    var inSight = true
    @State private var due = false
    var body: some View {
        ZStack {
            if due && inSight && playback.waitsForPicture {
                VStack(spacing: Space.s12) {
                    ProgressView().controlSize(.regular).tint(.white)
                        .frame(width: 72, height: 72).background(Surface.overVideo, in: Circle())
                    if title, playback.player.currentItem == nil, let pending = playback.pendingTitle {
                        Text(pending).font(TubeStyle.bodyEmphasis).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                            .padding(.horizontal, Space.s12).frame(height: 28).background(Surface.overVideo, in: Capsule()).frame(maxWidth: 520)
                    }
                }
                .environment(\.colorScheme, .dark).transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(Motion.fast, value: due)
        .task(id: playback.isBusy) {
            due = false
            guard playback.isBusy else { return }
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            if !Task.isCancelled { due = true }
        }
    }
}

/// When a video ends and nothing goes on by itself (nothing queued, Continue off, or Stop After This Video): what's queued,
/// or with nothing queued suggestions (filtered as "More to watch" is), a click away; or watch it again.
private struct EndScreen: View {
    let playback: PlayerModel
    let wide: Bool
    @Environment(AppModel.self) private var app
    private static let cardWidth: CGFloat = 240

    var body: some View {
        VStack(spacing: Space.s24) {
            if wide, !offers.isEmpty {
                VStack(alignment: .leading, spacing: Space.s12) {
                    Text(queued.isEmpty ? "More to watch" : "Up next").tubeHeading(.sectionTitle)
                    HStack(alignment: .top, spacing: Space.s16) {
                        ForEach(offers, id: \.id) { video in
                            Button { app.play(video) } label: { EndCard(video: video, width: Self.cardWidth) }
                                .buttonStyle(CardPressStyle())
                                .accessibilityLabel("Play \(video.title)")
                        }
                    }
                }
            }
            Button(action: playback.togglePlayback) {
                Label("Replay", systemImage: "arrow.counterclockwise")
            }.pageButtons()
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .padding(Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.6))
    }

    private var queued: [FeedVideo] { app.playbackLibrary.queue.filter { $0.id != playback.currentVideo?.id } }
    private var offers: [FeedVideo] { Array((queued.isEmpty ? app.relatedToOffer.map(\.video) : queued).prefix(3)) }
}

/// A suggestion on the end screen: the card's picture at 240, its title in white. Under the pointer, only the light edge.
private struct EndCard: View {
    let video: FeedVideo
    let width: CGFloat
    @State private var hovering = false
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            Thumbnail(videoID: video.id, url: video.thumbnailURL, pixels: 480)
                .frame(width: width, height: (width * 9 / 16).rounded()).clipShape(Radius.shape(Radius.card))   // over 160 pt: a card's radius
                .overlay(alignment: .bottomTrailing) {
                    if let duration = video.duration { Chip(text: PlaybackTime.format(duration)).padding(Space.chipInset) }
                }
                .overlay { Radius.shape(Radius.card).strokeBorder(.white.opacity(hovering ? 0.22 : 0), lineWidth: 0.5) }
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(video.title).font(TubeStyle.cardTitle).lineLimit(2).multilineTextAlignment(.leading)
                Text(video.channelTitle).font(TubeStyle.meta).foregroundStyle(TubeStyle.onVideoSecondary).lineLimit(1)
            }.frame(width: width, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
