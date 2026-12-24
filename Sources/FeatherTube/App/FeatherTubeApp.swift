import SwiftUI
import TubeCore

public struct FeatherTubeApp: App {
    @NSApplicationDelegateAdaptor(ApplicationLifecycle.self) private var lifecycle
    @State private var app: AppModel
    @State private var initialized = false
    public init() {
        if !AppFolders.usesDevelopmentHome {
            do {
                try EarlierName.bringFolder(from: AppFolders.support.deletingLastPathComponent().appendingPathComponent(EarlierName.folder), to: AppFolders.support)
                EarlierName.bringPreferences(UserDefaults.standard.persistentDomain(forName: EarlierName.bundleID), to: .standard)
            } catch {
                let alert = NSAlert()
                alert.messageText = "\(AppFolders.name) can’t open yet"
                alert.informativeText = error.localizedDescription
                alert.runModal()
                exit(1)
            }
        }
        // Another copy already has the data folder open: bring it forward and leave, before anything here reads (and
        // later overwrites) the files it's saving.
        if let owner = AppFolders.claimSupportFolder() {
            FileHandle.standardError.write(Data("FeatherTube is already running (process \(owner)) on \(AppFolders.support.path)\n".utf8))
            NSRunningApplication(processIdentifier: owner)?.activate()
            exit(0)
        }
        // Before anything below opens a file or reads a preference.
        WatchReporter.registerDefault()
        // Development-only: benchmarks use a scratch history store instead of the real one.
        let playbackFile = PremiumSession.usesLocalSession
            ? CommandLine.arguments.first { $0.hasPrefix("--playback-file=") }.map { URL(fileURLWithPath: String($0.dropFirst(16))) } : nil
        // Read beside everything else the launch does.
        let history = playbackFile.map(HistoryStore.init(only:)) ?? HistoryStore(folder: AppFolders.support)
        #if DEBUG || DEV_HARNESS
        let library = CommandLine.arguments.contains("--sample-account") ? Library(account: SampleAccount()) : Library()
        #else
        let library = Library()
        #endif
        let model = AppModel(library: library, playback: PlayerModel(), session: PremiumSession(),
                             playbackLibrary: PlaybackLibrary(store: history), personal: PersonalLibrary(store: history))
        _app = State(initialValue: model)
        // What's still on its way to disk is waited for at quit and before sleep from the start, not only once the main window has appeared
        // (`launch`, which also stops playback first): a session that never shows it still saves. Flushing twice is harmless.
        let playbackLibrary = model.playbackLibrary
        let flush: @Sendable () -> Void = { MainActor.assumeIsolated { library.flush(); playbackLibrary.flush() } }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in flush() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in flush() }
    }

    public var body: some Scene {
        Window("FeatherTube", id: MainWindow.id) {
            RootView()
                .environment(app)
                // The system accent, as every Mac app has it: controls, selection, links. YouTube red is kept for what YouTube uses it
                // for (progress, LIVE): `TubeStyle.accent`.
                .frame(minWidth: 900, minHeight: 620)
                .onAppear(perform: launch)
                .modifier(AppLinkReceiver(lifecycle: lifecycle, app: app))
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in app.playback.saveProgress() }
        }
        .defaultSize(width: 1360, height: 900)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands { AppCommands(app: app) }

        Settings {
            SettingsView()
                .environment(app)
        }
    }

    private func launch() {
        let args = CommandLine.arguments
        if initialized {
            app.library.loadSelectedPageIfNeeded()
            return
        }
        initialized = true
        let app = app, library = app.library, playback = app.playback
        let floating = FloatingPlayer.install(on: playback, showMain: { [weak app] in app?.showPlayer() })
        _ = floating   // the player's surfaces keep it; the harness also asks for it by name
        floating.playDropped = { [weak app] video in app?.playInFloatingPlayer(video) }
        floating.resolveDropped = { [weak app] id in
            guard let app else { throw CancellationError() }
            return try await app.linkedVideo(id: id)
        }
        PlayerKeyboard.installWatchPageKeys(playback)
        app.gestures.install()
        // The one way to the queue's next video (`PlayerControls.perform(.next)`): the ⏭ discs, ⇧N, the Playback menu
        // and the media key. It plays where the current one is (the watch page, full screen, the mini picture or the
        // Floating Player), as the queue's own step at the end of a video does; with nothing open, as a click on it would.
        playback.playNextInQueue = { [weak app] in
            guard let app, !app.library.signedOut, let next = app.playbackLibrary.nextVideo else { return false }
            if app.playback.hasSelection { app.playback.openVideo(next, revealPlayer: false, trigger: .queue) }
            else { app.play(next) }
            return true
        }
        lifecycle.keepRunningWithoutWindow = { [weak playback] in playback?.continuesWithoutWindow == true }
        lifecycle.dockMenu = { MenuEntries.menu(DockMenu.entries(app)) }
        lifecycle.onQuit = {
            library.cancelRefresh()
            playback.stop()
            library.flush(); app.playbackLibrary.flush()   // the last position is written as playback stops; it must land before exit
        }
        // Sleep, whether or not the main window is open (Audio Only and the Floating Player play without it): playback pauses,
        // and what's on its way to disk is written before the Mac stops.
        lifecycle.sleepObserver = lifecycle.sleepObserver ?? NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                playback.pauseForSleep()
                library.flush(); app.playbackLibrary.flush()
            }
        }
        NSApp.servicesProvider = lifecycle
        #if DEBUG || DEV_HARNESS
        DevHarness.installCommands(app)
        DevHarness.commands["floating"] = { floating.harnessCommand($0) }
        // `link URL`: a link handed to the app from outside (the URL scheme, a browser, Services), as `onOpenURL` passes it on.
        DevHarness.commands["link"] = { args in
            guard let url = URL(string: args.joined(separator: " ")) else { return "not a URL" }
            lifecycle.receive(url); return "ok"
        }
        #endif
        if !args.contains("--stay-in-background") { NSApp.activate(ignoringOtherApps: true) }
        library.loadSelectedPageIfNeeded()
        // Repeatable layout checks; honored only with the explicit development session.
        guard PremiumSession.usesLocalSession else { return }
        // "--name=value" keeps AppKit from pairing flags and treating stray values as documents.
        func value(_ name: String) -> String? { args.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) } }
        if let size = value("--layout-size") {
            let parts = size.split(separator: "x").compactMap { Double($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard parts.count == 2, let window = MainWindow.window else { return }
                window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                window.center()
            }
        }
        // Explicit per-launch opt-in for silent automated checks; never a default.
        if args.contains("--muted") { playback.muted = true }
    }
}

/// The menu bar: where each of `AppCommand`'s commands goes, and the few items that aren't commands.
private struct AppCommands: Commands {
    let app: AppModel
    var body: some Commands {
        SidebarCommands()
        CommandGroup(replacing: .help) { items(.shortcuts) }
        CommandGroup(after: .newItem) { items(.openLink); Divider(); items(.refresh, .subscriptions) }
        CommandGroup(after: .sidebar) { items(.largerCards, .smallerCards, .standardCards); Divider() }
        CommandGroup(after: .textEditing) { items(.search) }
        CommandGroup(after: .pasteboard) { Divider(); items(.selectVideos) }
        CommandMenu("Go") {
            items(.palette, .back, .forward)
            Divider()
            ForEach(Route.goPages, id: \.key) { page, key in
                Button(page.name ?? "") { MainWindow.front { app.navigator.selectPage(page) } }.keyboardShortcut(KeyEquivalent(key))
            }
            .disabled(app.library.signedOut)
        }
        CommandMenu("Playback") {
            items(.playPause, .back10, .rewindWithCaptions, .forward10, .highlight, .previousChapter, .nextChapter, .nextInQueue, .stopAfter)
            Divider()
            items(.copyFrame, .saveFrame)
            Divider()
            SpeedPicker(playback: app.playback)
            items(.captions, .loop)
            Divider()
            items(.mute, .fullScreen, .floatingPlayer, .audioOnly)
            Divider()
            items(.showPlayer, .upNext, .closeVideo)
        }
    }

    private func items(_ commands: AppCommand...) -> some View { ForEach(commands, id: \.self) { CommandItem($0, app) } }
}

private struct SpeedPicker: View {
    @Bindable var playback: PlayerModel
    var body: some View {
        Picker("Speed", selection: $playback.playbackRate) {
            ForEach(PlayerModel.playbackRates, id: \.self) { rate in Text(rate == 1 ? "Normal" : "\(rate.formatted())×").tag(rate) }
        }.disabled(!playback.hasSelection)
    }
}

private struct AppLinkReceiver: ViewModifier {
    let lifecycle: ApplicationLifecycle
    let app: AppModel
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear { MainWindow.open = { openWindow(id: MainWindow.id) } }
            .onChange(of: app.library.signedOut, initial: true) { _, signedOut in
                // Kept until there's an account to open them with. Then a moment later: the new session stops what's playing first.
                lifecycle.openVideoLink = nil; lifecycle.openPage = nil
                if !signedOut { Task { receiveLinks() } }
            }
            .onOpenURL { lifecycle.receive($0) }
    }

    private func receiveLinks() {
        guard !app.library.signedOut else { return }
        lifecycle.openVideoLink = { url in
            openWindow(id: MainWindow.id)
            app.playback.open(url.absoluteString)
        }
        lifecycle.openPage = { route in
            openWindow(id: MainWindow.id)
            app.open(route)
        }
    }
}
