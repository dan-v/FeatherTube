import SwiftUI
import TubeCore

/// A box the transport keeps, so that fading it doesn't rebuild it: only the clock looks inside.
@MainActor @Observable
final class TransportVisibility {
    var shown: Bool
    init(shown: Bool = true) { self.shown = shown }
}

/// The clock rests unless the transport is on screen. Apart, so that the transport's body doesn't depend on this.
private struct ClockFollowsVisibility: ViewModifier {
    let clock: PlaybackClock
    let model: PlayerModel
    let fullscreen: Bool
    let visibility: TransportVisibility
    private var visible: Bool {
        visibility.shown && (model.fullScreenMode ? fullscreen : !fullscreen && model.showingPlayer && model.playerWindowVisible)
    }
    func body(content: Content) -> some View {
        content.onChange(of: visible, initial: true) { _, visible in clock.setVisible(visible) }
    }
}

/// The bottom of the player: a full-width scrubber; below it sound, time and chapter on the left,
/// back 10 · play · forward 10 in the centre at a size you can hit, and the few settings on the right.
@MainActor
struct TransportControls: View {
    let model: PlayerModel
    var fullscreen = false
    /// False while faded out: the clock rests.
    var visibility = TransportVisibility()

    var body: some View {
        let controls = PlayerControls(model: model, surface: fullscreen ? .fullScreen : .stage)
        PlaybackProgress(model: model, fullscreen: fullscreen, visibility: visibility, center: { CenterTransport(model: model, fullscreen: fullscreen, visibility: visibility) }) {
            MuteButton(controls: controls)
            VolumeSlider(model: model)
        } trailing: {
            SpeedPill(controls: controls)
            QualityMenu(model: model)
            if model.audioChoices.count > 1 {
                Menu {
                    ForEach(model.audioChoices) { choice in
                        Button { model.setAudio(choice.id) } label: {
                            if model.playingAudioID == choice.id { Label(choice.label, systemImage: "checkmark") } else { Text(choice.label) }
                        }
                    }
                } label: { Image(systemName: "waveform").accessibilityLabel("Audio language") }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(PlayerIconStyle()).help("Audio language")
            }
            CaptionButton(captions: model.captions)
            Button { model.toggleFloatingPlayer() } label: {
                Image(systemName: "macwindow")
            }
            .disabled(model.audioOnlyInstalled)
            .help("Open Floating Player (I)")
            .accessibilityLabel("Open Floating Player")
            Button { model.toggleFullScreen() } label: {
                Image(systemName: model.fullScreenMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .disabled(model.audioOnlyInstalled)
            .help(model.fullScreenMode ? "Exit full screen (F)" : "Full screen (F)")
            .accessibilityLabel(model.fullScreenMode ? "Exit full screen" : "Full screen")
        }
        .buttonStyle(PlayerIconStyle())
        .foregroundStyle(.white)
        .padding(.horizontal, 20).padding(.bottom, Space.s12)
        .environment(\.colorScheme, .dark)
    }
}

// Views of their own, so that a step of the volume or the speed doesn't have the whole transport built again.

private struct MuteButton: View {
    let controls: PlayerControls
    var body: some View {
        let mute = controls.mute
        Button(action: mute.perform) {
            Image(systemName: mute.symbol).contentTransition(.symbolEffect(.replace))
                .frame(width: 20, alignment: .leading)   // the waves change width; the slider shouldn't move
        }
        .help(mute.help)
        .accessibilityLabel(mute.label).accessibilityValue(mute.value ?? "")
    }
}

private struct SpeedPill: View {
    let controls: PlayerControls
    var body: some View {
        let speed = controls.speed
        Menu {
            MenuEntries(entries: speed.menu?() ?? [])
        } label: {
            Text(speed.value ?? "").font(TubeStyle.control)
                .padding(.horizontal, Space.s8).frame(height: 24)
                .background(controls.model.playbackRate == 1 ? Fill.onVideoPill : Fill.onVideoPillOverridden, in: Capsule())
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .help(speed.help).accessibilityLabel(speed.label).accessibilityValue(speed.value ?? "")
    }
}

extension PlayerModel {
    /// The speaker for the app's level: struck through when muted or at zero, then one to three waves.
    var speakerSymbol: String {
        if muted || volume == 0 { return "speaker.slash.fill" }
        return volume < 0.34 ? "speaker.wave.1.fill" : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// The speed menu, described once: the transport's pill and the Floating Player's draw it.
@MainActor
enum SpeedMenu {
    static func label(_ rate: Float) -> String { "\(rate.formatted())×" }

    static func entries(_ model: PlayerModel) -> [MenuEntry] {
        var entries: [MenuEntry] = PlayerModel.playbackRates.map { rate in
            .check(label(rate), on: model.playbackRate == rate) { model.playbackRate = rate }
        }
        if let video = model.currentVideo, !video.channelID.isEmpty {
            let remembers = model.remembersRateForChannel
            entries += [.divider, .check("Remember for \(video.channelTitle)", on: remembers) { model.setRemembersRateForChannel(!remembers) }]
        }
        return entries
    }
}

/// Back 10 · play/pause · forward 10 on glass circles, centred in the control bar. What each does and says is `PlayerControls`'.
@MainActor
private struct CenterTransport: View {
    let model: PlayerModel
    let fullscreen: Bool
    let visibility: TransportVisibility
    var body: some View {
        let controls = PlayerControls(model: model, surface: fullscreen ? .fullScreen : .stage)
        let back = controls.back, play = controls.playPause, forward = controls.forward
        HStack(spacing: 14) {
            Button(action: back.perform) { Image(systemName: back.symbol).font(Icon.skip) }
                .buttonStyle(GlassCircleStyle(diameter: 40))
                .help(back.help).accessibilityLabel(back.label).disabled(!back.enabled)
            Button(action: play.perform) {
                Image(systemName: play.symbol)
                    .font(Icon.play)
                    // Only for a press you can see: pausing on leaving the page, and playing on coming back, ran it at 5 ms a frame with nobody looking.
                    .contentTransition(visibility.shown && model.showingPlayer ? .symbolEffect(.replace) : .identity)
                    .offset(x: play.symbol == "play.fill" ? 1.5 : 0)   // optical centring of the triangle
            }
            .buttonStyle(GlassCircleStyle(diameter: 48))
            .help(play.help).accessibilityLabel(play.label)
            Button(action: forward.perform) { Image(systemName: forward.symbol).font(Icon.skip) }
                .buttonStyle(GlassCircleStyle(diameter: 40))
                .help(forward.help).accessibilityLabel(forward.label).disabled(!forward.enabled)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

/// Clock invalidations stay inside the changing scrubber/time/chapter group.
@MainActor
private struct PlaybackProgress<Center: View, Leading: View, Trailing: View>: View {
    let model: PlayerModel
    let center: Center
    let fullscreen: Bool
    let visibility: TransportVisibility
    let leading: Leading
    let trailing: Trailing
    @State private var clock: PlaybackClock
    @State private var scrub: ScrubSession

    init(model: PlayerModel, fullscreen: Bool = false, visibility: TransportVisibility, @ViewBuilder center: () -> Center, @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.model = model; self.fullscreen = fullscreen; self.visibility = visibility
        self.center = center(); self.leading = leading(); self.trailing = trailing()
        _clock = State(initialValue: PlaybackClock(model: model))
        _scrub = State(initialValue: ScrubSession(model: model))
    }

    var body: some View {
        VStack(spacing: 2) {
            Scrubber(clock: clock, override: override, chapters: chapters,
                     heatmap: model.info?.heatmap, storyboard: model.info?.storyboard, sponsors: model.sponsorSpans, highlight: model.communityMarks.highlight,
                     // Kept in the stream's own times; drawn on the track's, which on live starts at the window's start.
                     loop: model.loop.isOff ? model.loop : model.loop.shifted(by: -model.timelineStart),
                     loopActions: .init(start: { model.setLoopStart(model.timelineStart + $0) }, end: { model.setLoopEnd(model.timelineStart + $0) }, clear: model.clearLoop),
                     onScrub: { value in if let value { scrub.move(to: value) } else { scrub.release() } },
                     onCommit: { target in scrub.commit(target, from: clock.position) { clock.refresh() } },
                     gesture: model.gestureScrub)
            // Sides take what they need; the centre cluster stays exactly centred under the picture.
            ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    leading
                    if clock.isLive { LivePill(clock: clock, goLive: model.goToEnd).fixedSize().padding(.leading, 4) }
                    ClockLabel(clock: clock, override: override, besideLivePill: clock.isLive).fixedSize().padding(.leading, clock.isLive ? 0 : 4)
                    LoopBadge(model: model)
                    if let index = scrub.draft.map({ chapters.index(at: $0) }) ?? model.gestureScrub.map({ chapters.index(at: $0.target) }) ?? clock.chapterIndex,
                       index < chapters.chapters.count {
                        let chapter = chapters.chapters[index].title
                        Text("·").foregroundStyle(.tertiary)
                        Text(chapter).font(TubeStyle.control).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail).help(chapter)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                center.padding(.horizontal, 16)
                HStack(spacing: 4) { trailing }.fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
            }.frame(minWidth: 760)
            VStack(spacing: 6) {
                center.frame(maxWidth: .infinity)
                HStack(spacing: 8) {
                    leading
                    if clock.isLive { LivePill(clock: clock, goLive: model.goToEnd).fixedSize() }
                    ClockLabel(clock: clock, override: override, besideLivePill: clock.isLive).fixedSize()
                    LoopBadge(model: model)
                    Spacer(minLength: 4)
                    HStack(spacing: 2) { trailing }.fixedSize()
                }
            }
            }
        }
            .onAppear { clock.chapters = chapters }
            .onChange(of: chapters) { _, _ in clock.chapters = chapters }
            .modifier(ClockFollowsVisibility(clock: clock, model: model, fullscreen: fullscreen, visibility: visibility))
            .onAppear { clock.start() }.onDisappear { clock.stop(); scrub.reset() }
            .onChange(of: model.selectionID) { _, _ in scrub.reset(); clock.refresh() }
    }

    private var chapters: VideoChapters { model.chapters }
    private var override: Double? { scrub.override.map { min($0, max(0, clock.duration)) } }
}

/// A section is repeating: one small mark beside the time, which turns it off. The range itself is on the track.
private struct LoopBadge: View {
    let model: PlayerModel
    var body: some View {
        if !model.loop.isOff {
            Button(action: model.clearLoop) {
                Image(systemName: "repeat").font(Icon.small).foregroundStyle(.secondary)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Looping. Click to stop (R)").accessibilityLabel("Stop looping")
        }
    }
}

/// Auto lets AVPlayer adapt below the Settings ceiling; an explicit tier pins this video only.
private struct QualityMenu: View {
    let model: PlayerModel

    var body: some View {
        if model.audioOnlyInstalled {
            EmptyView()
        } else if let playing = model.playingTier, let top = model.qualityTiers.first {
            menu(playing: playing, top: top)
        } else if model.qualityTiers.isEmpty, model.installed?.stream.isLiveManifest == true, let playing = model.playingTier {
            // Live from YouTube's own manifest: the player picks among its renditions, so this only says which is playing.
            Text(VideoQuality.label(playing))
                .font(TubeStyle.control).foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, Space.s8).frame(height: 24)
                .background(Fill.onVideoPill, in: Capsule())
                .help("Live: the player chooses the quality to keep up with the stream.")
                .accessibilityLabel("Quality").accessibilityValue("Auto, " + VideoQuality.label(playing))
        }
    }

    private func menu(playing: Int, top: Int) -> some View {
        let premium = showsPremium(playing), fixed = model.qualityOverride != nil
        let help = (premium ? "Playing Premium quality. " : "")
            + "Auto adjusts quality to keep playback smooth, up to the maximum in Settings. Choose a resolution to keep it fixed for this video."
        let value = (fixed ? "Fixed, " : "Auto, ") + VideoQuality.label(playing) + (premium ? " Premium" : "")
        return Menu {
            QualityChoices(model: model, top: top)
        } label: {
            QualityPill(label: VideoQuality.label(model.switchingQuality ? asked(top: top) : playing), premium: premium, fixed: fixed,
                        busy: model.switchingQuality || model.frameHeld)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .help(help).accessibilityLabel("Quality").accessibilityValue(value)
    }

    /// The tier a switch is going to.
    private func asked(top: Int) -> Int { VideoQuality.tier(for: min(model.qualityOverride ?? model.maxHeight, top)) ?? top }

    /// The Premium video encoding is what plays at the pill's tier (not mid-switch, not a lower rung the ladder fell to).
    private func showsPremium(_ playing: Int) -> Bool {
        model.playingPremium && model.premiumTiers.contains(playing) && !model.switchingQuality
    }
}

/// Auto and each tier, with what Premium is doing for this video in words: the one place that says it.
private struct QualityChoices: View {
    let model: PlayerModel
    let top: Int

    var body: some View {
        let highest = VideoQuality.label(VideoQuality.tier(for: min(model.maxHeight, top)) ?? top)
        Picker("Quality", selection: Binding(get: { model.qualityOverride ?? 0 }, set: { model.setQuality($0 == 0 ? nil : $0) })) {
            Text("Auto (up to \(highest))").tag(0)
            Divider()
            ForEach(model.qualityTiers, id: \.self) { tier in Text(name(tier)).tag(tier) }
        }
        .pickerStyle(.inline)
        if let premium = model.premiumSummary {
            Divider()
            Label("Premium: " + premium, systemImage: "sparkle")
        }
        if model.qualityOverride == nil && model.adaptiveVariantCount == 1 {
            Text("No compatible lower qualities for this stream")
        }
    }

    /// Signed in, YouTube's own menu lists the account's richer encoding as "1080p Premium"; so does this one.
    private func name(_ tier: Int) -> String { VideoQuality.label(tier) + (model.premiumTiers.contains(tier) ? " Premium" : "") }
}

/// What's playing. Whether it's Auto or fixed is the pill's fill, and the menu says so in words.
private struct QualityPill: View {
    let label: String
    let premium: Bool
    let fixed: Bool
    let busy: Bool

    var body: some View {
        HStack(spacing: Space.s4) {
            // The switch to the helper's answer after a native start is the app's own business: no spinner.
            if busy { ProgressView().controlSize(.mini).tint(.white) }
            Text(label)
            // Premium, quietly: a small sparkle after the label while the account's own encoding plays at this tier.
            if premium {
                Image(systemName: "sparkle").font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                    .accessibilityHidden(true)
            }
        }
        .font(TubeStyle.control)
        .padding(.horizontal, Space.s8).frame(height: 24)
        .background(fixed ? Fill.onVideoPillOverridden : Fill.onVideoPill, in: Capsule())
        .animation(Motion.fast, value: busy)
    }
}

/// The app's volume: a slim track like the scrubber's, with a knob while the pointer is on it. ↑/↓ on the video step it.
private struct VolumeSlider: View {
    let model: PlayerModel
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        let level = CGFloat(model.muted ? 0 : model.volume), active = hovering || dragging
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28)).frame(height: active ? 5 : 4)
                Capsule().fill(.white).frame(width: level * width, height: active ? 5 : 4)
                Circle().fill(.white).frame(width: 11, height: 11).shadow(color: .black.opacity(0.25), radius: 2)
                    .offset(x: level * width - 5.5).opacity(active ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                dragging = true
                model.volume = Float(min(1, max(0, value.location.x / width)))
            }.onEnded { _ in dragging = false })
        }
        .frame(width: 64, height: 24)
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: active)
        .help("Volume (↑ and ↓ on the video)")
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int((model.muted ? 0 : model.volume) * 100)) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.changeVolume(by: 0.1)
            case .decrement: model.changeVolume(by: -0.1)
            @unknown default: break
            }
        }
    }
}
