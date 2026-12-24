import AppKit
import SwiftUI
import TubeCore

/// Standard macOS settings: one small pane per subject, under a toolbar of tabs.
struct SettingsView: View {
    enum Tab: String { case playback, channels, data, account }
    static let tabKey = "settingsTab"
    @AppStorage(SettingsView.tabKey) private var tab = Tab.playback

    var body: some View {
        TabView(selection: $tab) {
            PlaybackSettings().tabItem { Label("Playback", systemImage: "play.rectangle") }.tag(Tab.playback)
            ChannelSettings().tabItem { Label("Channels", systemImage: "slider.horizontal.3") }.tag(Tab.channels)
            DataSettings().tabItem { Label("Your Data", systemImage: "externaldrive") }.tag(Tab.data)
            AccountSettings().tabItem { Label("Account", systemImage: "person.crop.circle") }.tag(Tab.account)
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PlaybackSettings: View {
    private static let extraSkips = [(category: "selfpromo", title: "Self-promotion"), (category: "interaction", title: "Subscribe reminders"),
                                     (category: "intro", title: "Intros"), (category: "outro", title: "End cards"), (category: "preview", title: "Previews and recaps")]
    @Environment(AppModel.self) private var app
    @AppStorage(PreferenceKey.preferredAudioLanguage) private var preferredAudioLanguage = "original"
    @AppStorage(CaptionPreference.rewindKey) private var captionRewindSeconds = CaptionPreference.defaultRewindSeconds
    @AppStorage(HoverPreview.settingKey) private var previewsEnabled = true
    @AppStorage(PreferenceKey.evenVolume) private var evenVolume = false
    @AppStorage(AmbientSampler.settingKey) private var ambientEnabled = true
    @AppStorage(PlayerModel.continueWhenLeavingKey) private var continueWhenLeaving = false

    private static func alsoSkipping(_ categories: Set<String>) -> String {
        let names = extraSkips.filter { categories.contains($0.category) }.map(\.title)
        return names.isEmpty ? "Nothing else" : names.count > 2 ? "\(names.count) kinds" : names.joined(separator: ", ")
    }

    var body: some View {
        @Bindable var playback = app.playback
        Form {
            Section {
                Picker("Maximum quality", selection: $playback.maxHeight) {
                    Text("720p").tag(720); Text("1080p").tag(1080)
                    // YouTube sends above 1080p only as AV1 or VP9; AV1 plays where this Mac decodes it in hardware.
                    if Resolver.hardwareAV1 { Text("1440p").tag(1440); Text("4K").tag(2160) }
                }
            } footer: {
                Text("Playback adjusts itself up to this. In Low Power Mode, 60 fps videos play at 30.")
                    .font(TubeStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Picker("Audio language", selection: $preferredAudioLanguage) {
                    Text("Original").tag("original")
                    // The language's own code (fil, yue), not its first two letters (fil read as Finnish); a saved choice this Mac
                    // doesn't list (restored from another) stays shown rather than leaving the picker blank.
                    let codes = Set(Locale.preferredLanguages.compactMap { Locale.Language(identifier: $0).languageCode?.identifier })
                        .union(preferredAudioLanguage == "original" ? [] : [preferredAudioLanguage])
                    ForEach(codes.sorted(), id: \.self) { language in Text(Locale.current.localizedString(forLanguageCode: language) ?? language).tag(language) }
                }
                Toggle("Even out volume", isOn: $evenVolume)
            } footer: {
                Text("Both apply from the next video you open. Evened-out audio can have a lower bitrate than Premium’s.")
                    .font(TubeStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Play muted previews on hover", isOn: $previewsEnabled)
                Toggle("Ambient glow around the video", isOn: $ambientEnabled)
                Toggle("Keep playing in the mini player", isOn: $continueWhenLeaving)
                    .help("Going back to browse keeps the video playing instead of pausing it")
                Picker("Rewind with captions", selection: $captionRewindSeconds) {
                    ForEach(CaptionPreference.rewindOptions, id: \.self) { seconds in
                        Text("\(seconds) seconds").tag(seconds)
                    }
                }
            }
            Section {
                Toggle("Skip sponsorships", isOn: $playback.sponsorBlockEnabled)
                if playback.sponsorBlockEnabled {
                    // One row: most people want the first toggle and nothing else.
                    LabeledContent("Also skip") {
                        Menu(Self.alsoSkipping(playback.skipCategories)) {
                            ForEach(Self.extraSkips, id: \.category) { skip in
                                Toggle(skip.title, isOn: Binding(get: { playback.skipCategories.contains(skip.category) }, set: { on in
                                    if on { playback.skipCategories.insert(skip.category) } else { playback.skipCategories.remove(skip.category) }
                                }))
                            }
                        }.fixedSize()
                    }
                }
            } footer: {
                Text("Uses [SponsorBlock](https://sponsor.ajay.app)’s community data. Lookups send part of a hash of the video’s ID, never your account.")
                    .font(TubeStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.formStyle(.grouped).settingsPaneHeight()
    }
}

/// Every channel with a speed of its own. Each row edits with the same menu the channel page and a card's context menu have.
private struct ChannelSettings: View {
    @Environment(AppModel.self) private var app
    /// Channels picked with Add a Channel this time, listed while they have no speed yet.
    @State private var added: [Channel] = []

    private var listed: [Channel] {
        let ids = Set(app.playback.channelsWithRates.filter(Channel.isValidID))
        let known = ids.map { id in app.library.channel(forID: id) ?? Channel(id: id, title: id) }
        return (known + added.filter { !ids.contains($0.id) }).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        let channels = listed, ids = Set(channels.map(\.id)), playback = app.playback
        Form {
            Section {
                if channels.isEmpty {
                    Text("No channel has a speed of its own. Set one from a channel’s page or a video’s context menu, or add a channel below.")
                        .foregroundStyle(.secondary)
                }
                ForEach(channels) { channel in
                    let rate = playback.channelRate(for: channel.id)
                    LabeledContent {
                        Menu(rate.map(SpeedMenu.label) ?? "Usual Speed") { MenuEntries(entries: ChannelSpeedMenu.entries(for: channel.id, playback: playback)) }
                            .fixedSize().accessibilityLabel("Playback speed for \(channel.title)")
                    } label: {
                        HStack(spacing: Space.s8) {
                            ChannelAvatar(size: 20, url: channel.avatarURL)
                            Text(channel.title).lineLimit(1)
                        }
                    }
                }
                let addable = app.library.channels.filter { !ids.contains($0.id) && Channel.isValidID($0.id) }
                if !addable.isEmpty {
                    // A row like the others: what it does on the left, the menu at the trailing edge where every row's control is.
                    LabeledContent("Add a channel") {
                        Menu("Choose") {
                            ForEach(addable) { channel in Button(channel.title) { added.append(channel) } }
                        }.fixedSize()
                    }
                }
            } header: {
                Text("Channel speeds")
            } footer: {
                Text("Applies whenever one of the channel’s videos starts.")
                    .font(TubeStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.formStyle(.grouped).settingsPaneHeight()
    }
}

private struct DataSettings: View {
    @Environment(AppModel.self) private var app
    @State private var mergeBackup = true
    @State private var confirmingReplace = false
    @State private var outcome: PersonalLibrary.BackupOutcome?
    @State private var dailyCopyTrouble: String?

    private func restore() {
        outcome = app.personal.importBackup(playback: app.playbackLibrary, library: app.library, merge: mergeBackup, beforeRestore: app.playback.stop) ?? outcome
        app.playback.reloadPreferences()
    }

    var body: some View {
        let personal = app.personal
        Form {
            Section {
                LabeledContent("Backup") { Button("Export…") { outcome = personal.exportBackup(playback: app.playbackLibrary, library: app.library) ?? outcome } }
                Picker("When restoring", selection: $mergeBackup) { Text("Merge with this Mac").tag(true); Text("Replace local data").tag(false) }
                LabeledContent("Restore") {
                    // Replacing swaps out history and the queue: asked first.
                    Button("Restore…") { if mergeBackup { restore() } else { confirmingReplace = true } }
                        .confirmationDialog("Replace this Mac’s history and Up Next with the backup’s?", isPresented: $confirmingReplace) {
                            Button("Choose Backup and Replace…", role: .destructive, action: restore)
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("The files it replaces are kept, under Earlier Copies ▸ Files Replaced by a Restore.") }
                }
                switch outcome {
                case .done(let text): Label(text, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                case .failed(let text): Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(TubeStyle.warning)
                case nil: EmptyView()
                }
                // The two folders, as one row: a pair of buttons wrapped under the label when they sat beside Restore.
                LabeledContent("Earlier copies") {
                    Menu("Show in Finder") {
                        Button("Daily Backups") { NSWorkspace.shared.open(AutomaticBackup.folder) }
                            .help("One copy for each of the last seven days")
                        Button("Files Replaced by a Restore", action: personal.revealRestoreBackups)
                    }.fixedSize()
                }
                if let dailyCopyTrouble { Label(dailyCopyTrouble, systemImage: "exclamationmark.triangle").foregroundStyle(TubeStyle.warning) }
            } footer: {
                Text("A backup holds this Mac’s history, Up Next, hidden channels, channel speeds and preferences, never your account. Restore also takes one of the earlier copies, which have no speeds or preferences.")
                    .font(TubeStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !personal.state.hiddenChannels.isEmpty {
                Section("Hidden from recommendations") {
                    ForEach(personal.state.hiddenChannels) { channel in
                        LabeledContent(channel.title) { Button("Show") { personal.setHidden(channel, hidden: false) } }
                    }
                }
            }
        }.formStyle(.grouped).settingsPaneHeight()
        .task { dailyCopyTrouble = await AutomaticBackup.trouble() }
    }
}

private struct AccountSettings: View {
    /// The sheet is the main window's: brought forward (or back, if it was closed) first, so it isn't left behind Settings,
    /// with its Return and Escape going to Settings.
    static func signInFromSettings(_ app: AppModel) {
        bringForward()
        app.session.beginSignIn(expired: app.library.pageNeedsAccount)
    }
    private static func bringForward() {
        MainWindow.show()
        NSApp.activate(ignoringOtherApps: true)
        MainWindow.window?.makeKeyAndOrderFront(nil)
    }
    static func signInFromFolder(_ app: AppModel) {
        guard let profile = app.session.chooseProfileFolder() else { return }
        bringForward()
        app.session.error = nil
        app.session.signIn.read(profile)
    }
    @AppStorage(SearchSuggester.settingKey) private var searchSuggestions = true
    @Environment(AppModel.self) private var app
    @AppStorage(WatchReporter.settingKey) private var addsToHistory = true
    @State private var historyPaused = YouTubeAccount.knownHistoryPaused

    private func historyFooter(connected: Bool) -> String {
        guard connected else { return "Signed out, nothing is sent." }
        if addsToHistory && historyPaused == true {
            return "Your YouTube watch history is paused, so nothing is sent. Turn it back on at youtube.com/feed/history and this follows."
        }
        return "Tells YouTube what you watch here and how far you got, as its own apps do, so your history and recommendations stay current. Off, nothing is reported."
    }
    @AppStorage(WatchLaterCleaner.settingKey) private var cleansWatchLater = false
    var body: some View {
        let session = app.session, signedIn = !app.library.signedOut
        Form {
            Section {
                // The account and its one action on one row, as System Settings lays out an account: who, from where, then the button.
                LabeledContent {
                    if signedIn {
                        HStack(spacing: Space.s8) {
                            if let report = session.signIn.report {
                                Button("Copy Details") { report.copy() }.help("Copies how the last sign-in went as text, without your account, passwords or cookies")
                            }
                            Button("Sign Out") { app.playback.stop(); session.disconnect() }.disabled(session.connecting)
                        }
                    } else {
                        Button(session.connecting ? "Signing In…" : "Sign In…") { Self.signInFromSettings(app) }
                            .disabled(session.connecting)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(session.accountName ?? "YouTube")
                        Text(accountStatus(session)).font(TubeStyle.meta).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Session") {
                    HStack(spacing: Space.s8) {
                        if signedIn {
                            Button("Sign In Again…") { Self.signInFromSettings(app) }.disabled(session.connecting)
                        }
                        Button("Choose Folder…") { Self.signInFromFolder(app) }.disabled(session.connecting)
                            .help("Sign in from a browser profile kept somewhere unusual")
                        Button("Import File…", action: session.importSession).disabled(session.connecting)
                            .help("Import a session file exported from another Mac")
                    }
                }
                if let error = session.error {
                    Label { Text(error).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.circle") }
                        .font(TubeStyle.meta).foregroundStyle(.secondary)
                }
                // The one outage that otherwise goes unseen: playback works, just without the account's Premium formats.
                if session.connected, let since = NativePremium.unreadablePlayerSince {
                    Label {
                        Text("YouTube changed its player on \(since.formatted(date: .abbreviated, time: .omitted)). Videos still play, without Premium’s formats, until the app is updated.")
                            .textSelection(.enabled)
                    } icon: { Image(systemName: "exclamationmark.triangle") }
                        .font(TubeStyle.meta).foregroundStyle(.secondary)
                } else if session.connected, let broken = NativePremium.health.warning(now: Date()) {
                    // Any other break of the account's path, seen several videos running: said once it's clear, cleared by the next
                    // video that gets Premium's formats.
                    Label {
                        Text("The last \(broken.count) videos played without Premium’s formats since \(broken.since.formatted(date: .abbreviated, time: .shortened)): \(PremiumHealth.describe(broken.reason)). The app keeps asking, and this goes away once a video gets them again.")
                            .textSelection(.enabled)
                    } icon: { Image(systemName: "exclamationmark.triangle") }
                        .font(TubeStyle.meta).foregroundStyle(.secondary)
                }
            }
            Section {
                // Signed out it reads as off, since nothing can be sent.
                Toggle("Add videos I watch to my YouTube history", isOn: Binding(get: { signedIn && addsToHistory }, set: { addsToHistory = $0 }))
                    .disabled(!signedIn)
            } footer: {
                Text(historyFooter(connected: signedIn))
                    .font(TubeStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Watch Later cleans itself", isOn: $cleansWatchLater).disabled(!signedIn)
            } footer: {
                Text("A video you finish here, or stop in its outro, leaves your Watch Later on YouTube. ⌘Z puts it back.")
                    .font(TubeStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Suggest searches as you type", isOn: $searchSuggestions)
                LabeledContent("Recent searches") {
                    Button("Clear") { app.suggester.clearRecent() }.disabled(app.suggester.recent.isEmpty)
                        .accessibilityLabel("Clear recent searches")
                }
            } footer: {
                Text("Suggestions come from YouTube, asked without your account. Recent searches stay on this Mac.")
                    .font(TubeStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.formStyle(.grouped).settingsPaneHeight()
        // The paused state as last read (at most every six hours, the read reporting makes anyway).
        .task(id: session.connected) {
            guard session.connected, addsToHistory else { return }
            historyPaused = await YouTubeAccount.watchHistoryPaused() ?? YouTubeAccount.knownHistoryPaused
        }
    }

    private func accountStatus(_ session: PremiumSession) -> String {
        if session.connecting { return "Signing in…" }
        if app.library.pageNeedsAccount { return "Session expired: sign in again" }
        guard !app.library.signedOut else { return "Signed out" }
        if PremiumSession.unreadable != nil { return "The Keychain didn’t answer" }
        return session.rememberedProfileLabel.map { "Signed in from \($0)" } ?? "Signed in"
    }
}

private extension View {
    /// A pane as tall as what it holds, up to what the screen has room for (less the window's title and tabs); past that, a long
    /// list of channel speeds or hidden channels scrolls inside the pane instead of pushing the window off the screen.
    func settingsPaneHeight() -> some View {
        let room = (NSScreen.main?.visibleFrame.height ?? 800) - 120
        return frame(maxHeight: max(320, room)).fixedSize(horizontal: false, vertical: true)
    }
}
