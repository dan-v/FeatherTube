import AVFoundation
import Foundation
import MediaFixtures
import Synchronization
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// A source in this process that answers with the helper's three lines for the videos it's given, and misses the rest.
private struct Canned: MediaSource {
    let name: String, asksAccount: Bool, replies: [String: Data]
    func wanted(_ ask: MediaAsk, after failures: [SourceFailure]) -> Bool { true }
    func answer(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer {
        guard let reply = ask.videoID.flatMap({ replies[$0] }) else { throw SourceFailure(.video("test")) }
        var stream = try Resolver.decodeStream(reply)
        stream.lean = true; stream.answeredInProcess = true; stream.withoutAccount = !asksAccount; stream.source = name
        return MediaAnswer(reply: reply, stream: stream)
    }
}

/// YouTube says why this one can't be played.
private struct Refusing: MediaSource {
    let name = "refusing", asksAccount = false, message: String
    func wanted(_ ask: MediaAsk, after failures: [SourceFailure]) -> Bool { true }
    func answer(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer { throw Unplayable(message: message) }
}

/// What the whole app shares: the session, the helper's runs, look-ahead, and the streams and indexes kept for a click.
/// One at a time, each from a clean start, signed in with made-up cookies. Not run beside the real playback tests, whose
/// indexes a session change would drop.
@MainActor @Suite(.serialized, .enabled(if: !RealPlayback.wanted)) final class SharedStateTests {
    static func cookies(_ value: String) -> Data { Data("# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tTRUE\t0\tSAPISID\t\(value)\n".utf8) }
    let cookies = SharedStateTests.cookies("made-up-cookie"), preferences = FakePreferences(), helper = StandInHelper.shared
    let session: PremiumSession

    init() throws {
        helper.reset()
        helper.answer = Self.minute
        PremiumSession.preferences = preferences
        session = PremiumSession()
        try session.save(cookies)
    }
    func finish(_ models: PlayerModel...) async {
        models.forEach { $0.stop() }
        helper.holds = false
        Resolver.standIns = nil
        PlaybackPrefetch.cancelAll()
        await until({ Resolver.outstandingHelpers == 0 }, "no helper is left")
        Resolver.clearPlaybackCache()
    }

    /// The helper's answer: a minute of silence.
    static let minute: Data = {
        let stream: [String: Any] = ["title": "A minute", "duration": 60, "url": TestMedia.minute.absoluteString]
        return try! JSONSerialization.data(withJSONObject: stream) + Data("\n[]\n[]\n".utf8)
    }()
    /// And for a Short no list said was one: upright, and half a minute long.
    static let short = Data(#"{"title":"A Short","duration":30,"width":360,"height":640,"requested_formats":[{"url":"https://example.invalid/v","vcodec":"avc1"},{"url":"https://example.invalid/a","vcodec":"none"}]}"#.utf8) + Data("\n[]\n[]\n".utf8)
    func url(_ n: Int) -> URL { FeedVideo.sample(n).url }
    func key(_ n: Int, height: Int = 720) -> String { Resolver.playbackCacheKey(url(n), height: height, av1: false) }
    /// A server with files that are all index: enough to prepare a stream, not to play it.
    func indexes() -> DistantServer {
        let file = FragmentedMedia.header(segments: 60)
        return .trusted(["high.mp4": file, "low.mp4": file, "audio.m4a": file])
    }

    // MARK: A card's preview

    /// VoiceOver pressed one card while the pointer rested on another: it opened from where the other's preview was, with its picture.
    @Test func aPreviewGoesOnlyWithItsOwnCard() async throws {
        let server = DistantServer.trusted(["v.mp4": try await FragmentedMedia.video(width: 320, height: 180, seconds: 10, bitRate: 200_000, frameRate: 10).data,
                                            "a.m4a": try await FragmentedMedia.audio(seconds: 10).data])
        let video: [String: Any] = ["format_id": "v", "url": server.url("v.mp4").absoluteString, "width": 320, "height": 180, "fps": 10,
                                    "vcodec": "avc1.64001e", "acodec": "none", "ext": "mp4", "protocol": "http", "tbr": 200]
        let audio: [String: Any] = ["format_id": "a", "url": server.url("a.m4a").absoluteString, "vcodec": "none", "acodec": "mp4a.40.2", "ext": "m4a", "protocol": "http", "tbr": 128]
        var stream = try Resolver.decodeStream(JSONSerialization.data(withJSONObject: ["title": "Ten seconds", "duration": 10, "requested_formats": [video, audio]]))
        stream.formatSummaries = try JSONDecoder().decode([AdaptiveVideoFormat].self, from: JSONSerialization.data(withJSONObject: [video, audio]))
        let app = AppModel.quiet(), preview = app.hoverPreview, hovered = FeedVideo.sample(1), pressed = FeedVideo.sample(2)
        let grid = GridView(app: app, page: nil, drawings: CardDrawings(), pictures: GridPictures(cached: { _, _ in nil }, load: { _, _, _ in nil }, prefetch: { _, _ in }))
        let pointer = try #require(grid.pointer), owner = pointer.intent.owner
        pointer.intent.enter(hovered, plays: false)
        preview.start(owner: owner, cachedStream: stream, cacheKey: "")
        await until({ preview.handoff(owner: owner, capturePicture: false) != nil }, "there's one to hand over")
        pointer.play(pressed)
        #expect(app.playback.currentVideo == pressed && app.playback.startup.details["hover_preview_position"] == nil)
        #expect(preview.owner == nil, "it's over")
        await finish(app.playback)
    }

    // MARK: The session

    @Test func whatsSavedHoldsNoOtherSitesCookies() async throws {
        try session.save(cookies + Data(".google.com\tTRUE\t/\tTRUE\t0\tSID\tanother-sites\n".utf8))
        #expect(PremiumSession.read() == cookies)
        #expect(try Data(contentsOf: PremiumSession.localSessionURL) == cookies)
        await finish()
    }

    @Test func aRemovedSessionIsGoneBeforeAnyoneHears() {
        #expect(session.connected && PremiumSession.read() == cookies && PremiumSession.usesLocalSession)
        final class Heard: @unchecked Sendable { var read: Data? = Data() }
        let heard = Heard()
        let observer = NotificationCenter.default.addObserver(forName: .sessionChanged, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { heard.read = PremiumSession.read() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        session.disconnect()
        #expect(heard.read == nil && !session.connected && session.error == nil && PremiumSession.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: PremiumSession.localSessionURL.path))
        session.disconnect()
        #expect(session.error == nil, "removing one that's gone isn't an error")
    }

    /// What's kept is kept for the account, by its handle: the cookies of each of its sign-ins are new.
    @Test func theListsFollowWhoeverSignsIn() async throws {
        #expect(YouTubeAccount.accountKey == YouTubeAccount.sessionFingerprint && YouTubeAccount.accountKey != nil, "without a handle, the sign-in")
        preferences.set("@somebody", forKey: PreferenceKey.accountHandle)
        let feeds = FakeFeeds(), library = Library(cacheURL: TestMedia.folder.appending(path: "\(UUID()).sqlite"), makeResolver: { feeds })
        library.syncSubscriptions()
        await until({ feeds.subscriptions.isWaiting })
        feeds.subscriptions.give([.sample(1)])
        await until({ !library.syncingSubscriptions })
        let key = YouTubeAccount.accountKey
        try session.save(Self.cookies("a-newer-sign-in"))
        #expect(YouTubeAccount.accountKey == key && key?.contains("somebody") == false && library.channels == [.sample(1)])
        preferences.set("@another", forKey: PreferenceKey.accountHandle)
        try session.save(Self.cookies("another-account"))
        #expect(YouTubeAccount.accountKey != key && library.channels.isEmpty && !library.signedOut)
        session.disconnect()
        #expect(YouTubeAccount.accountKey == nil && library.signedOut)
        try session.save(cookies)
        #expect(!library.signedOut)
        await finish()
    }

    /// Answers for the Keychain, which no test may ask.
    @MainActor private final class StandInKeychain {
        var answer: (OSStatus, Data?) = (errSecUserCanceled, nil)
        private(set) var asked = 0
        private let real = PremiumSession.saved
        init() { PremiumSession.saved = { [unowned self] in asked += 1; return answer } }
        func leave() { PremiumSession.saved = real }
    }
    /// The app as it is after a launch at which someone declined the Keychain's question.
    private func launchDeclined() -> (AppModel, StandInKeychain) {
        session.disconnect()
        preferences.set(false, forKey: PreferenceKey.sessionDisconnected)
        let keychain = StandInKeychain(), app = AppModel.quiet()
        app.library.selection = .channels   // asks for nothing
        return (app, keychain)
    }

    /// Each of a dozen checks around launch asked again and put the question back up, and so did closing it, as if the person had come back.
    @Test func aDeclinedKeychainIsAskedOnce() async {
        let (app, keychain) = launchDeclined(), account = ConnectedAccount()
        for _ in 1...10 { #expect(account.signedIn == nil) }
        #expect(keychain.asked == 1 && app.session.error?.contains("Keychain") == true)
        app.retrySession(comingBack: true)
        #expect(keychain.asked == 1)
        app.retrySession()
        #expect(keychain.asked == 2, "Try Again doesn't wait")
        PremiumSession.answered -= .seconds(60)
        keychain.answer = (errSecSuccess, cookies)
        app.retrySession(comingBack: true)
        #expect(keychain.asked == 3 && app.session.connected && app.session.error == nil && account.signedIn == true)
        keychain.leave()
        await finish()
    }

    /// Settings offers both while the Keychain doesn't answer. It went on saying so: signed out, the account's lists stayed on screen, and
    /// signed in again, a page's Try Again asked the Keychain.
    @Test(arguments: [true, false]) func signingInOrOutSettlesWhatTheKeychainDidNotAnswer(_ signsIn: Bool) async throws {
        let (app, keychain) = launchDeclined()
        if signsIn { try app.session.save(cookies) } else { app.session.disconnect() }
        #expect(ConnectedAccount().signedIn == signsIn && PremiumSession.unreadable == nil)
        keychain.leave()
        await finish()
    }

    /// The cookies YouTube has replaced stop working before long, so a new set that can't be kept has to be known about.
    @Test func aRenewedSessionThatCannotBeSavedSaysSo() async throws {
        let file = PremiumSession.localSessionURL, renewed = Self.cookies("renewed")
        #expect(!PremiumSession.keep(renewed: Data("# Netscape HTTP Cookie File\n".utf8)), "caught mid-write")
        #expect(!PremiumSession.keep(renewed: Data(".youtube.com\tTRUE\t/\tTRUE\t0\tSID\trenewed\n".utf8)), "without the one requests are signed with")
        #expect(session.error == nil && PremiumSession.read() == cookies)
        // A folder with something in it can't be replaced by a file.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file.appending(path: "in-the-way"), withIntermediateDirectories: true)
        #expect(!PremiumSession.keep(renewed: renewed))
        #expect(session.error?.contains("could not be saved") == true && PremiumSession.read() == cookies)
        try FileManager.default.removeItem(at: file)
        session.error = nil
        #expect(PremiumSession.keep(renewed: renewed) && session.error == nil && PremiumSession.read() == renewed)
        await finish()
    }

    /// A helper started under an old session finishes after it's gone, with that session's cookies.
    @Test(arguments: [nil, "another-made-up-cookie"]) func whatAnOldSessionsHelperBringsIsRefused(_ next: String?) async throws {
        helper.stubborn = true
        let old = Task { try await Resolver().run(["--skip-download", "--", self.url(1).absoluteString], authenticated: true) }
        await until({ self.helper.runs == 1 })
        if let next { try session.save(Self.cookies(next)) } else { session.disconnect() }
        await #expect(throws: CancellationError.self) { try await old.value }
        #expect(PremiumSession.read() == next.map(Self.cookies))
        #expect(FileManager.default.fileExists(atPath: PremiumSession.localSessionURL.path) == (next != nil))
        await finish()
    }

    /// Eight requests out hold background work back, so a run waits its turn; by then it's someone else's account.
    @Test func aRunWaitingItsTurnDoesntStartUnderAnotherAccount() async throws {
        let turn = Answer<Void>()
        let holders = (0..<8).map { _ in Task { try await RequestPacer.youTube.run { try await turn() } } }
        await until({ turn.asked == 8 })
        let queued = Task { try await RequestDemand.$current.withValue(RequestDemand(.background)) {
            try await Resolver().run(["--skip-download", "--", self.url(1).absoluteString], authenticated: true)
        } }
        while await RequestPacer.youTube.snapshot.waiting == 0 { try await Task.sleep(for: .milliseconds(2)) }
        try session.save(Self.cookies("another-made-up-cookie"))
        for _ in holders { turn.give(()) }
        for holder in holders { try await holder.value }
        await #expect(throws: CancellationError.self) { try await queued.value }
        #expect(helper.runs == 0)
        await finish()
    }

    /// Nor does a request of this process leave then, with the last account's cookies.
    @Test func aRequestWaitingItsTurnDoesntLeaveForAnAccountThatsGone() async throws {
        let turn = Answer<Void>(), sent = Mutex<[String]>([])
        let script = PlayerScripts.Current(version: "test", signatureTimestamp: 1, folder: TestMedia.folder)
        let challenges = Challenges(available: { true }, ready: { _ in script }, prepared: { _ in script }, renewed: { _ in nil }, load: { _ in },
                                    solve: { _, _, _ in throw URLError(.unknown) }, stuck: { false })
        let engine = MediaEngine(transport: { request in
            if let cookies = request.value(forHTTPHeaderField: "Cookie") { sent.withLock { $0.append(cookies) } }
            throw URLError(.badServerResponse)
        }, challenges: challenges, defaults: FakePreferences())
        let source = PlayerSource(.tvSamsung, account: true), cookies = PremiumSession.read().map { YouTubeCookie.parse($0) }
        let ask = MediaAsk(videoID: FeedVideo.sample(1).id, cookies: cookies,
                           choice: .init(height: 1080, av1: false, forceAV1: false, lowPower: false, audioLanguage: nil, evenVolume: false),
                           urgency: Urgency(), session: PremiumSession.generation)
        for _ in 0..<2 { await #expect(throws: AppFailure.self) { try await engine.resolve(ask, from: [source]) } }
        #expect(sent.withLock { $0.count } == 2, "with its account there, it goes")
        let holders = (0..<8).map { _ in Task { try await RequestPacer.youTube.run { try await turn() } } }
        await until({ turn.asked == 8 })
        let waiting = Task { try await RequestDemand.$current.withValue(RequestDemand(.background)) { try await engine.resolve(ask, from: [source]) } }
        while await RequestPacer.youTube.snapshot.waiting == 0 { try await Task.sleep(for: .milliseconds(2)) }
        session.disconnect()
        for _ in holders { turn.give(()) }
        for holder in holders { try await holder.value }
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(sent.withLock { $0.count } == 2 && engine.offReason(source.name) == nil, "and its source isn't to blame, for the third time")
        await finish()
    }

    @Test func quittingLeavesNoHelperAndNoCookies() async throws {
        func folders() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter { $0.hasPrefix("FeatherTube-resolver-\(getpid())-") }
        }
        helper.holds = true
        let run = Task { try await Resolver().run(["--skip-download", "--", self.url(1).absoluteString], authenticated: true) }
        await until({ self.helper.temporaryFolder != nil })
        let folder = try #require(try folders().first)
        #expect(helper.temporaryFolder?.hasSuffix(folder) == true, "its own copies go with it")
        Resolver.quit()
        #expect(try folders().isEmpty)
        await #expect(throws: (any Error).self) { try await run.value }
        #expect(Resolver.outstandingHelpers == 0)
        await finish()
    }

    /// A development session may be a real account's: watching here is never told to YouTube, and nothing leaves Watch Later.
    @Test func aDevelopmentSessionReportsAndRemovesNothing() async {
        #expect(PremiumSession.watchPingsBlocked && !CommandLine.arguments.contains("--allow-real-watch-pings"))
        let addresses = WatchTracking(playback: URL(string: "https://s.youtube.com/api/stats/playback?docid=x")!, watchtime: URL(string: "https://s.youtube.com/api/stats/watchtime?docid=x")!)!
        func watch(_ reporter: WatchReporter) async {
            reporter.itemChanging(to: FeedVideo.sample(1).id, duration: 180, continuing: false, position: 0)
            reporter.sync(playing: true, wanted: true, position: 10)
            reporter.sync(playing: false, wanted: false, position: 50)
            reporter.released(position: 50)
            await reporter.settled()
        }
        let youTube = youTube()
        var asked = 0
        await watch(WatchReporter(tracking: { _ in asked += 1; return addresses }, send: { _ in asked += 1 }, enabled: { true }, historyPaused: { asked += 1; return false }))
        #expect(asked == 0)
        // Past the reporter's own guard, the real senders stop too, known addresses or not.
        await watch(WatchReporter(enabled: { true }, developmentSession: { false }))
        AccountPlayback.remember(AccountPlayerExtras(tracking: addresses, startSeconds: 90), for: FeedVideo.sample(1).id)
        #expect(await YouTubeAccount.watchTracking(videoID: FeedVideo.sample(1).id) == nil && AccountPlayback.startSeconds(for: FeedVideo.sample(1).id) == 90)
        await YouTubeAccount.sendWatchPing(addresses.watchtime)
        #expect(await YouTubeAccount.watchHistoryPaused(refresh: true) == nil)
        #expect(youTube.sent.isEmpty)
        leaveYouTube()

        let app = AppModel.quiet()
        app.library.page("watchLater").videos = [.sample(1)]
        WatchLaterCleaner(library: app.library, edits: app.edits, enabled: { true }).finished(.sample(1), reachedEnd: true, position: 600)
        // Never turned on: off.
        WatchLaterCleaner(library: app.library, edits: app.edits, signedIn: { true }, developmentSession: { false }).finished(.sample(1), reachedEnd: true, position: 600)
        #expect(app.library.changingWatchLater.isEmpty)
    }

    /// ⌘Z when another account has signed in meanwhile: the video was taken out of the last one's list.
    @Test func aChangeIsUndoneOnlyInTheAccountItWasMadeIn() async throws {
        let account = FakeAccount(), undo = UndoManager(), app = AppModel.quiet(account: account, undo: undo)
        undo.groupsByEvent = false
        app.library.page("watchLater").videos = [.sample(1)]
        undo.beginUndoGrouping()
        WatchLaterCleaner(library: app.library, edits: app.edits, enabled: { true }, signedIn: { true }, developmentSession: { false })
            .finished(.sample(1), reachedEnd: true, position: 600)
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        app.changeSubscription(.sample(2), subscribed: true)
        undo.endUndoGrouping()
        await until({ account.watchLaterWrites.isWaiting && account.subscriptionWrites.isWaiting })
        account.watchLaterWrites.give(()); account.subscriptionWrites.give(())
        await until({ app.library.changingWatchLater.isEmpty && app.library.changingChannels.isEmpty })
        try session.save(Self.cookies("another-made-up-cookie"))
        undo.undo(); undo.undo()
        #expect(app.library.changingWatchLater.isEmpty && app.library.changingChannels.isEmpty && account.writes.count == 2)
        await finish()
    }

    // MARK: What the account said of a video

    static let addresses = WatchTracking(playback: URL(string: "https://s.youtube.com/api/stats/playback?docid=x&len=180")!,
                                         watchtime: URL(string: "https://s.youtube.com/api/stats/watchtime?docid=x&len=180")!)!
    func ago(_ seconds: TimeInterval) -> Date { Date().addingTimeInterval(-seconds) }

    @Test func whatTheAccountSaidGoesWithItAndWithTime() {
        let known = FeedVideo.sample(1).id, others = FeedVideo.sample(2).id
        AccountPlayback.remember(AccountPlayerExtras(tracking: nil, startSeconds: 90), for: known)
        AccountPlayback.remember(AccountPlayerExtras(tracking: nil, startSeconds: 30), for: others, session: UUID())
        #expect(AccountPlayback.startSeconds(for: known) == 90 && AccountPlayback.extras(for: others) == nil, "another session's isn't kept")
        #expect(AccountPlayback.extras(for: known, now: Date().addingTimeInterval(AccountPlayback.lifetime + 1)) == nil)
        AccountPlayback.remember(AccountPlayerExtras(tracking: nil, startSeconds: 90), for: known)
        YouTubeAccount.invalidateSession()
        #expect(AccountPlayback.count == 0)
    }

    func relaunch(as account: String? = nil) async {
        PlaybackCacheStore.flush()
        AccountPlayback.forget(); PlaybackCacheStore.forgetInMemory()
        await Resolver.restorePersistedPlayback(account: account)
    }
    func keep(_ n: Int, _ extras: AccountPlayerExtras, readAt: Date) {
        AccountPlayback.remember(extras, for: FeedVideo.sample(n).id, now: readAt)
        PlaybackCacheStore.remember(key: key(n), until: Date().addingTimeInterval(1800), lean: false, reply: Self.minute, videoID: FeedVideo.sample(n).id)
    }

    /// A start from the kept streams after a relaunch still knows where the account would resume.
    @Test func aKeptStreamBringsBackWhatTheAccountSaid() async throws {
        let kept = FeedVideo.sample(3).id
        keep(3, AccountPlayerExtras(tracking: Self.addresses, startSeconds: 120), readAt: ago(600))
        keep(4, AccountPlayerExtras(tracking: nil, startSeconds: 200), readAt: ago(AccountPlayback.lifetime + 1))
        await relaunch()
        #expect(!String(decoding: try Data(contentsOf: AppFolders.caches.appending(path: "playback-cache.json")), as: UTF8.self).contains("made-up-cookie"),
                "a hash of the account, never a cookie")
        // Six hours, and half an hour for the position, from when it was read rather than from the relaunch.
        let positionGone = ago(600 - AccountPlayback.startLifetime - 60), allGone = ago(600 - AccountPlayback.lifetime - 60)
        #expect(Resolver.cachedPlayback(key(3))?.title == "A minute" && AccountPlayback.startSeconds(for: kept) == 120)
        #expect(AccountPlayback.extras(for: kept)?.tracking == Self.addresses && AccountPlayback.extras(for: FeedVideo.sample(4).id) == nil)
        #expect(AccountPlayback.startSeconds(for: kept, now: positionGone) == nil && AccountPlayback.extras(for: kept, now: positionGone)?.tracking == Self.addresses)
        #expect(AccountPlayback.extras(for: kept, now: allGone) == nil)
        await relaunch(as: "another account")
        #expect(Resolver.cachedPlayback(key(3)) != nil && AccountPlayback.count == 0)
        // What this launch has read itself wins over the file.
        AccountPlayback.remember(AccountPlayerExtras(tracking: nil, startSeconds: 30), for: kept)
        await Resolver.restorePersistedPlayback()
        #expect(AccountPlayback.startSeconds(for: kept) == 30)
        await finish()
    }

    /// The Mac slept, or the app was shut for a day: the addresses kept have run out, and the first click would be refused.
    @Test func aKeptStreamPastItsTimeDoesntComeBack() async throws {
        keep(1, AccountPlayerExtras(tracking: nil, startSeconds: nil), readAt: ago(0)); keep(2, AccountPlayerExtras(tracking: nil, startSeconds: nil), readAt: ago(0))
        PlaybackCacheStore.flush(); PlaybackCacheStore.forgetInMemory()
        let file = AppFolders.caches.appending(path: "playback-cache.json")
        var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [JSON])
        let gone = try #require(saved.firstIndex { $0["key"] as? String == key(1) })
        saved[gone]["until"] = Date().addingTimeInterval(-1).timeIntervalSinceReferenceDate
        try JSONSerialization.data(withJSONObject: saved).write(to: file)
        #expect(await PlaybackCacheStore.load().map(\.entry.key) == [key(2)])
        await finish()
    }

    @Test func aPositionPastItsHalfHourDoesntComeBack() async {
        let old = FeedVideo.sample(5).id
        keep(5, AccountPlayerExtras(tracking: Self.addresses, startSeconds: 150), readAt: ago(40 * 60))
        await relaunch()
        #expect(AccountPlayback.extras(for: old)?.tracking == Self.addresses && AccountPlayback.extras(for: old)?.startSeconds == nil)
        AccountPlayback.restore(AccountPlayerExtras(tracking: nil, startSeconds: 150), for: FeedVideo.sample(6).id, readAt: ago(40 * 60), session: PremiumSession.generation)
        #expect(AccountPlayback.extras(for: FeedVideo.sample(6).id) == nil, "a position alone isn't kept at all")
        await finish()
    }

    // MARK: Resolving

    /// The answer says where it came from, not its addresses, and still does after a relaunch.
    @Test func anAnswerFromThisProcessWantsSharperPreviews() async throws {
        let address = "https://rr1---sn-test.googlevideo.com/videoplayback?c=TVHTML5&itag="
        let reply = Data("""
        {"title":"TV answer","duration":600,"vcodec":"avc1","acodec":"mp4a","requested_formats":[{"url":"\(address)137","vcodec":"avc1","acodec":"none","format_id":"137"},{"url":"\(address)140","vcodec":"none","acodec":"mp4a","format_id":"140"}]}
        []
        []

        """.utf8)
        Resolver.standIns = [Canned(name: "account", asksAccount: true, replies: [FeedVideo.sample(1).id: reply])]
        let stream = try await Resolver().resolvePlayback(url(1), height: 1080, av1: false)
        #expect(stream.answeredInProcess && !stream.withoutAccount && helper.runs == 0)
        let helpers = try Resolver.decodeStream(reply)
        #expect(!helpers.answeredInProcess)
        Resolver.clearPlaybackCache()
        PlaybackCacheStore.remember(key: key(1), until: Date().addingTimeInterval(600), lean: true, reply: reply, videoID: FeedVideo.sample(1).id, inProcess: true)
        await relaunch()
        #expect(Resolver.cachedPlayback(key(1))?.answeredInProcess == true)
        await finish()
    }

    /// Refused for what it is, and out of the lists from then on.
    @Test func aShortIsRefusedAndNotKept() async throws {
        helper.answer = Self.short
        let error = await #expect(throws: AppFailure.self) { try await Resolver().resolvePlayback(self.url(8), height: 720, av1: false) }
        #expect(error?.localizedDescription == FailureMessage.Kind.short.message && Resolver.cachedPlayback(key(8)) == nil)
        #expect(UnavailableVideoStore.shared.goneIDs.contains(FeedVideo.sample(8).id))
        await finish()
    }

    /// What a hover was just told of the video is the click's answer too.
    @Test func aRefusalOfTheVideoIsntAskedForTwice() async {
        helper.answer = Self.short
        helper.holds = true
        PlaybackPrefetch.start(url(9), height: 720, av1: false, fromPointer: true)
        let click = Resolver()
        click.qualityOfService = .userInitiated
        let clicked = Task { try await click.playback(self.url(9), height: 720, av1: false) }
        await until({ self.helper.runs == 1 && PlaybackPrefetch.state(key(9))?.urgent == true })
        helper.holds = false
        let error = await #expect(throws: AppFailure.self) { try await clicked.value }
        #expect(error?.localizedDescription == FailureMessage.Kind.short.message && helper.runs == 1)
        await finish()
    }

    /// A click has one deadline: the full read isn't asked after a lean one that ran out of time.
    @Test func aHelperThatTakesTooLongIsTheLast() async {
        Resolver.limit = 0.2
        defer { Resolver.limit = 60 }
        helper.holds = true
        let error = await #expect(throws: AppFailure.self) { try await Resolver().resolvePlayback(self.url(10), height: 720, av1: false) }
        #expect(error?.message == Resolver.tookTooLong && helper.runs == 1)
        await finish()
    }

    /// The full read goes with the same session.
    @Test func aSessionTurnedDownOnTheLeanReadIsTheLastWord() async {
        helper.warn("WARNING: [youtube] The provided YouTube account cookies are no longer valid.")
        let error = await #expect(throws: (any Error).self) { try await Resolver().resolvePlayback(self.url(12), height: 720, av1: false) }
        #expect(error?.localizedDescription == FailureMessage.Kind.sessionRejected.message && helper.runs == 1)
        await finish()
    }

    /// Signed in, Premium's answer plays and is kept. On a miss the cookieless one plays, and is asked again before long.
    @Test func premiumIsKeptAndItsStandInIsnt() async throws {
        let server = indexes()
        func reply(video: String, note: String, audio: String) -> Data {
            Data(String(decoding: server.reply(), as: UTF8.self).replacingOccurrences(of: #""136""#, with: "\"\(video)\"").replacingOccurrences(of: #""720p""#, with: "\"\(note)\"")
                .replacingOccurrences(of: #""140""#, with: "\"\(audio)\"").replacingOccurrences(of: #""tbr":64"#, with: #""tbr":128"#).utf8)
        }
        let account = reply(video: "721", note: "720p Premium", audio: "141"), cookieless = reply(video: "136", note: "720p", audio: "140")
        Resolver.standIns = [Canned(name: "account", asksAccount: true, replies: [FeedVideo.sample(1).id: account]),
                             Canned(name: "cookieless", asksAccount: false, replies: [FeedVideo.sample(2).id: cookieless])]
        let model = PlayerModel.quiet()
        func open(_ n: Int) async -> String {
            model.openVideo(.sample(n))
            await until({ !model.loading && model.player.currentItem != nil }, "video \(n) is in")
            return Resolver.playbackCacheKey(url(n), height: model.maxHeight, av1: model.allowsAV1(url(n)))
        }
        let premium = await open(1)
        #expect(model.playingPremium && model.premiumTiers == [720] && model.premiumSummary == "720p Premium video, 256 kbps audio")
        #expect(model.installed?.stream.withoutAccount == false && PlaybackCacheStore.isRemembered(premium))
        model.stop()
        let missed = await open(2)
        #expect(!model.playingPremium && model.installed?.stream.withoutAccount == true && helper.runs == 0)
        #expect(Resolver.cachedPlayback(missed) != nil && !PlaybackCacheStore.isRemembered(missed), "reused for a while, never kept on disk")
        await finish(model)
    }

    /// The setting changes which audio is chosen, so a stream kept for one isn't given to the other.
    @Test func evenVolumeHasStreamsOfItsOwn() {
        let normal = key(1), standard = UserDefaults.standard, before = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { standard.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        standard.setVolatileDomain(before.merging(["evenVolume": true]) { $1 }, forName: UserDefaults.argumentDomain)
        #expect(key(1) != normal)
    }

    // MARK: Opening

    @Test func fiveQuickOpensAndAStopLeaveNothing() async {
        helper.stubborn = true
        let model = PlayerModel.quiet()
        for n in 1...5 {
            model.openVideo(.sample(n))
            try? await Task.sleep(for: .milliseconds(20))
        }
        model.stop()
        let stopped = model.selectionID
        await until({ Resolver.outstandingHelpers == 0 }, "every helper has gone")
        try? await Task.sleep(for: .milliseconds(50))   // whatever they had on its way is here
        #expect(model.player.currentItem == nil && !model.loading && model.currentURL == nil && model.selectionID == stopped && model.error == nil && !model.hasSelection)
        await finish(model)
    }

    @Test func theSecondOfTwoOpensIsTheOneThatPlays() async {
        helper.holds = true
        let model = PlayerModel.quiet()
        model.openVideo(.sample(1))
        let first = model.selectionID
        await until({ self.helper.runs == 1 })
        model.openVideo(.sample(2))
        #expect(model.selectionID != first && model.loading && model.player.currentItem == nil)
        helper.holds = false
        await until({ !model.loading && model.player.currentItem != nil && Resolver.outstandingHelpers == 0 })
        #expect(model.currentVideo?.id == FeedVideo.sample(2).id && model.error == nil && model.playbackFailure == nil)
        await finish(model)
    }

    /// What a hover began is the click's; if it can't be prepared, it's resolved once more.
    @Test func aClickJoinsTheHoversResolveAndRetriesABrokenOne() async throws {
        let server = indexes()
        helper.answer = server.reply()
        let broken = Data(String(decoding: server.reply(), as: UTF8.self).replacingOccurrences(of: "mp4a.40.2", with: "none").utf8)
        helper.holds = true; helper.answerOnce(broken)
        let model = PlayerModel.quiet(), video = FeedVideo.sample(27)
        PlaybackPrefetch.start(video.url, height: model.maxHeight, av1: model.allowsAV1(video.url), fromPointer: true)
        await until({ self.helper.runs == 1 })
        model.openVideo(video)
        PlaybackPrefetch.cancelPointerStarted(video.url)
        #expect(Resolver.outstandingHelpers == 1, "the click keeps it")
        helper.holds = false
        await until({ !model.loading && model.player.currentItem != nil })
        let trace = model.startup, stages = trace.stages
        #expect(helper.runs == 2)
        #expect(trace.details["resolution"] as? String == "joined_prefetch" && trace.details["reuse_failed"] as? Bool == true)
        #expect((stages["reuse_retry_resolved"] ?? 0) > (stages["reuse_retry_started"] ?? .infinity))
        #expect((trace.details["resolver_timing"] as? [String: Double])?["helper_attempts"] == 1)
        await finish(model)
    }

    /// An answer nothing can be played from, as when its addresses have run out: resolved once more, and nothing shown.
    @Test func anAnswerThatWontPlayIsResolvedOnceMore() async throws {
        let server = indexes()
        helper.answerOnce(Data(String(decoding: server.reply(), as: UTF8.self).replacingOccurrences(of: "mp4a.40.2", with: "none").utf8))
        helper.answer = server.reply()
        let model = PlayerModel.quiet()
        model.openVideo(.sample(28))
        await until({ !model.loading && model.player.currentItem != nil })
        #expect(helper.runs == 2 && model.error == nil)
        await finish(model)
    }

    /// It answers, and its files are refused from the first byte: a token YouTube now wants, or a challenge solved wrongly.
    @Test func aSourceWhoseFilesAreRefusedIsPassedOver() async {
        let refusing = indexes(), serving = indexes(), videos = [31, 32].map { FeedVideo.sample($0) }
        refusing.set { $0.refusing = true }
        func source(_ name: String, _ server: DistantServer) -> Canned {
            // The account's sound is Premium's.
            let reply = String(decoding: server.reply(), as: UTF8.self).replacingOccurrences(of: #""140""#, with: name == "account" ? #""141""# : #""140""#)
            return Canned(name: name, asksAccount: name == "account", replies: Dictionary(uniqueKeysWithValues: videos.map { ($0.id, Data(reply.utf8)) }))
        }
        Resolver.standIns = [source("account", refusing), source("second", refusing), source("third", serving)]
        let model = PlayerModel.quiet()
        for (n, video) in videos.enumerated() {
            model.openVideo(video)
            await until({ !model.loading && model.player.currentItem != nil && model.currentVideo?.id == video.id }, "it's in")
            #expect(model.installed?.stream.source == "third" && model.error == nil && helper.runs == 0)
            // The next click doesn't find out again.
            #expect((model.startup.details["refused_source"] != nil) == (n == 0))
            #expect(model.startup.media["audio_format"] as? String == "140", "the log has what plays")
            #expect(MediaEngine.shared.offReason("account") == "forbidden" && MediaEngine.shared.offReason("second") == "forbidden")
        }
        await finish(model)
    }

    /// An address from a while ago may be signed for one the Mac no longer has: its source is asked again before anyone is blamed.
    @Test func anOldAddressRefusedBlamesNobody() async throws {
        let server = indexes()
        server.set { $0.refusing = true; $0.allowed = "fresh" }
        Resolver.standIns = [Canned(name: "account", asksAccount: true, replies: [FeedVideo.sample(33).id: server.reply(.init(mark: "fresh=1"))])]
        let model = PlayerModel.quiet(), video = FeedVideo.sample(33)
        var old = server.stream()
        old.source = "account"; old.answeredAt = ago(120)
        MediaEngine.shared.streams.keep(old, for: Resolver.playbackCacheKey(video.url, height: model.maxHeight, av1: model.allowsAV1(video.url)), until: Date() + 600)
        model.openVideo(video)
        await until({ !model.loading && model.player.currentItem != nil })
        #expect(model.startup.details["reuse_failed"] as? Bool == true && model.installed?.stream.source == "account" && model.error == nil)
        #expect(!NativePremium.refusedAtStart(try #require(model.installed?.stream), now: Date() + 120) && MediaEngine.shared.offReason("account") == nil)
        await finish(model)
    }

    @Test func aSizeRefusedWhileAnotherPlaysBlamesNobody() async {
        let server = indexes(), video = FeedVideo.sample(34)
        Resolver.standIns = [Canned(name: "account", asksAccount: true, replies: [video.id: server.reply()])]
        let model = PlayerModel.quiet()
        model.openVideo(video)
        await until({ !model.loading && model.player.currentItem != nil })
        let playing = model.player.currentItem
        IndexStore.shared.clear()
        for size in ["low.mp4", "high.mp4"] { server.every(size, .status(403)) }   // the one picked, now and once it's resolved again
        model.setQuality(180)
        await until({ !model.loading })
        #expect(model.player.currentItem === playing && model.qualityOverride == nil && model.error != nil)
        #expect(MediaEngine.shared.offReason("account") == nil)
        await finish(model)
    }

    // MARK: Look-ahead

    /// Found out ahead, a refusal costs the click nothing, for this video or the others its source gave.
    @Test func whatLookAheadIsRefusedTheClickDoesntAskFor() async throws {
        let refusing = indexes(), serving = indexes(), ids = [1, 2].map { FeedVideo.sample($0).id }
        refusing.set { $0.refusing = true }
        Resolver.standIns = [Canned(name: "account", asksAccount: true, replies: [ids[0]: refusing.reply(), ids[1]: refusing.reply()]),
                             Canned(name: "second", asksAccount: false, replies: [ids[0]: serving.reply()])]
        _ = try await Resolver().resolvePlayback(url(2), height: 720, av1: false)
        #expect(Resolver.cachedPlayback(key(2)) != nil)
        PlaybackPrefetch.start(url(1), height: 720, av1: false, fromPointer: true)
        await until({ PlaybackPrefetch.state(key(1)) == nil })
        #expect(Resolver.cachedPlayback(key(1)) == nil && Resolver.cachedPlayback(key(2)) == nil)
        #expect(try await Resolver().playback(url(1), height: 720, av1: false).source == "second")
        await finish()
    }

    /// Background work joining look-ahead's resolve leaves it in the background; a click doesn't, and makes it a click's.
    @Test func onlyAClickPromotesLookAhead() async {
        helper.holds = true
        PlaybackPrefetch.start(url(1), height: 720, av1: false)
        func state() -> (lane: RequestDemand.Lane?, urgent: Bool)? { PlaybackPrefetch.state(key(1)) }
        #expect(state()?.lane == .background && state()?.urgent == false)
        let quiet = Task { try await RequestDemand.$current.withValue(RequestDemand(.background)) { try await Resolver().playback(self.url(1), height: 720, av1: false) } }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(state()?.lane == .background && state()?.urgent == false)
        let click = Resolver()
        click.qualityOfService = .userInitiated
        let clicked = Task { try await click.playback(self.url(1), height: 720, av1: false) }
        await until({ state()?.lane == .interactive && state()?.urgent == true })
        quiet.cancel(); clicked.cancel()
        _ = try? await quiet.value; _ = try? await clicked.value
        await finish()
    }

    /// Each is a request to YouTube: two at once, the newest.
    @Test func onlyTwoAreLookedAheadAtOnce() async {
        helper.holds = true
        for n in 1...3 { PlaybackPrefetch.start(url(n), height: 720, av1: false) }
        #expect((1...3).map { PlaybackPrefetch.state(key($0)) != nil } == [false, true, true])
        await finish()
    }

    /// One private video in Latest's first row had ended every preview after it.
    @Test func onlyAFailureThatIsntTheVideosOwnHoldsUpTheNext() async {
        func goesOn(after source: any MediaSource) async -> Bool {
            Resolver.standIns = [source]
            PlaybackPrefetch.start(url(1), height: 720, av1: false)
            await until({ PlaybackPrefetch.state(key(1)) == nil })
            PlaybackPrefetch.start(url(2), height: 720, av1: false)
            defer { PlaybackPrefetch.cancelAll(); PlaybackPrefetch.noteResolved() }
            return PlaybackPrefetch.state(key(2)) != nil
        }
        #expect(await goesOn(after: Refusing(message: "Private video. If the owner of this video has granted you access, please sign in.")))
        #expect(await goesOn(after: Canned(name: "account", asksAccount: true, replies: [FeedVideo.sample(1).id: Self.short])), "a Short")
        #expect(await !goesOn(after: Refusing(message: "YouTube didn’t answer. Try again.")))
        await finish()
    }

    /// Near the end the next video is prepared: the one that's next now, whatever changed.
    @Test func whatsPreparedFollowsUpNext() async {
        let queue = PlaybackLibrary.empty(), model = PlayerModel.quiet(library: queue)
        model.continuesQueue = true
        model.openVideo(.sample(1))
        await until({ model.player.currentItem?.status == .readyToPlay && !model.loading && model.seekTarget == nil })
        if model.wantsToPlay { model.togglePlayback() }
        model.seek(to: 54)
        await until({ abs(model.seconds - 54) < 0.25 && model.seekTarget == nil })
        helper.holds = true
        func prepared(_ n: Int) -> Bool {
            guard let release = PlaybackPrefetch.claimForPlayback(Resolver.playbackCacheKey(url(n), height: model.maxHeight, av1: model.allowsAV1(url(n)))) else { return false }
            release(); return true
        }
        queue.enqueue(.sample(57))
        #expect(prepared(57))
        queue.apply(.insert(.sample(58), at: 0))
        #expect(!prepared(57) && prepared(58))
        model.stopsAfterThisVideo = true
        #expect(!prepared(58))
        await finish(model)
    }

    /// With the stream known, a hover reads only its indexes; a press or a click holds on to that when the pointer goes.
    @Test func aPressAndAClickKeepWhatTheHoverWarms() async throws {
        let server = indexes()
        helper.answer = server.reply()
        let stream = try await Resolver().resolvePlayback(url(1), height: 720, av1: false)
        for height in [360, 480] { _ = try await Resolver().resolvePlayback(url(1), height: height, av1: false) }
        let runs = helper.runs
        IndexStore.shared.clear()
        #expect(HoverPreview.previewRendition(for: stream)?.url == server.url("low.mp4"))
        // Both slots taken by guesses: the queue's next video gets one all the same.
        server.set { $0.hanging = true }
        for height in [360, 480] { PlaybackPrefetch.start(url(1), height: height, av1: false, fromPointer: true) }
        PlaybackPrefetch.start(url(1), height: 720, av1: false)
        let queued = PlaybackPrefetch.claimForPlayback(key(1))
        #expect(queued != nil)
        queued?()
        PlaybackPrefetch.cancelAll(); IndexStore.shared.clear()
        #expect(IndexedMedia.isCached(stream) == false)

        PlaybackPrefetch.start(url(1), height: 720, av1: false, fromPointer: true)
        let press = PlaybackPrefetch.prepareForPress(url(1), height: 720, av1: false), second = PlaybackPrefetch.prepareForPress(url(1), height: 720, av1: false)
        #expect(press != nil && second != nil)
        press?()
        PlaybackPrefetch.cancelPointerStarted(url(1))
        let click = PlaybackPrefetch.claimForPlayback(key(1))
        #expect(click != nil)
        second?()
        server.set { $0.hanging = false }
        await until({ IndexedMedia.isCached(stream) == true })
        click?()
        #expect(helper.runs == runs)
        await finish()
    }
}
