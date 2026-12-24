import AppKit
import CoreSpotlight
import TubeCore

@MainActor
final class ApplicationLifecycle: NSObject, NSApplicationDelegate {
    private var pendingLinks: [URL] = []
    private var lastLink: (String, Date)?
    var openVideoLink: ((URL) -> Void)? {
        didSet { if let openVideoLink { let pending = pendingLinks; pendingLinks = []; pending.forEach(openVideoLink) } }
    }
    /// A page's link (a channel, a playlist, a search) handed to the app: the window opens there.
    var openPage: ((Route) -> Void)? {
        didSet { if let openPage { let pending = pendingPages; pendingPages = []; pending.forEach(openPage) } }
    }
    private var pendingPages: [Route] = []
    /// A link handed to the app (`Route(deepLink:)`, from the URL scheme, a link router such as Velja or Finicky, Services): a video
    /// plays, any other YouTube page opens in the window, as a dropped link does.
    func receive(_ url: URL) {
        guard let route = Route(deepLink: url) else { return }
        let input = route.watchURL?.absoluteString ?? route.pageKey
        if let lastLink, lastLink.0 == input, Date().timeIntervalSince(lastLink.1) < 1 { return }
        lastLink = (input, Date())
        guard let videoURL = route.watchURL else {
            if let openPage { openPage(route) } else { pendingPages.append(route) }
            return
        }
        if let openVideoLink { openVideoLink(videoURL) } else { pendingLinks.append(videoURL) }
    }
    func application(_ application: NSApplication, open urls: [URL]) { urls.forEach(receive) }
    @objc func openYouTubeVideo(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        // A link anywhere in the selection (a sentence, a list), or a URL itself: the first YouTube one.
        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        guard let url = DroppedLinks.firstLink(urls: urls, text: pasteboard.string(forType: .string)) else { error.pointee = "Select a YouTube link."; return }
        receive(url)
    }
    /// Once the main window is up. Before that there's nothing playing to show, pause or stop.
    var app: AppModel?
    /// The Dock icon's menu: what's playing, and the queue.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { app.map { MenuEntries.menu(DockMenu.entries($0)) } }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { app?.playback.continuesWithoutWindow != true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard app?.quit(done: { sender.reply(toApplicationShouldTerminate: true) }) == true else { return .terminateNow }
        sender.hide(nil)   // gone at once, as far as anyone can see
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) { Resolver.quit(); app?.stop() }
    /// Coming back to the app is the moment a click is likely: have the helper warm before it arrives.
    func applicationDidBecomeActive(_ notification: Notification) { WarmResolver.shared.warm(); AutomaticBackup.runSoon() }
    @objc private func macWillSleep(_ notification: Notification) { app?.prepareForSleep() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Here, not when the window appears: a Services request that launched the app can arrive before it.
        NSApp.servicesProvider = self
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(macWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        Task { await Resolver.restorePersistedPlayback() }
        removeLegacySpotlightEntries()
        DispatchQueue.global(qos: .utility).async {
            PrivateScratch.sweep()
            AutomaticBackup.runSoon()
            Self.removeLeftovers(from: AppFolders.caches)
        }
        NSApp.setActivationPolicy(.regular)   // `swift run` starts without one; a window can't appear until it's set
        #if DEBUG || DEV_HARNESS
        DevHarness.start()
        #endif
    }

    /// Caches of what has been removed from the app, the helper's earlier versions among them. Each is gone after the first launch.
    nonisolated static func removeLeftovers(from caches: URL) {
        let leftovers = [
            "OpeningFragments-v1",   // "Preload subscription videos" (2026-11-14)
            "dearrow.json",          // DeArrow titles (2026-11-14)
            "LatestFeeds.json",      // the RSS-first signed-out Latest (2026-11-16)
            "LocalHome",             // the suggestions' lists, kept in FreshPicks since
        ]
        for name in leftovers { try? FileManager.default.removeItem(at: caches.appendingPathComponent(name)) }
        let helpers = Resolver.helperCache(in: caches).deletingLastPathComponent()
        for version in (try? FileManager.default.contentsOfDirectory(atPath: helpers.path)) ?? [] where version != Resolver.helperVersion {
            try? FileManager.default.removeItem(at: helpers.appendingPathComponent(version))
        }
    }

    private func removeLegacySpotlightEntries() {
        let defaults = UserDefaults.standard
        let migrationKey = "removedLegacySpotlightEntries"
        guard !AppFolders.usesDevelopmentHome, !defaults.bool(forKey: migrationKey),
              CSSearchableIndex.isIndexingAvailable() else { return }
        Task {
            do {
                try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: ["saved-library"])
                defaults.removeObject(forKey: "showSavedItemsInSpotlight")
                defaults.set(true, forKey: migrationKey)
            } catch {
                NSLog("FeatherTube could not remove old Spotlight entries (%ld)", (error as NSError).code)
            }
        }
    }
}
