import Foundation
import Observation
import TubeCore

/// One page of videos, by its `Route.pageKey`: what it shows, when that was read, its request, its paging, and whether someone's reading
/// further down. Each page has its own, so nothing about one redraws another. Only the library writes these; it keeps one per page
/// for the session and resets them in place, so a view holding one never holds a stale copy.
@MainActor @Observable
final class Page {
    // MARK: What it shows

    var videos: [FeedVideo] = []
    /// When what it shows was read; nil when it never was, or must be again whatever its age.
    var read: Date?
    /// Old enough (fifteen minutes), or not known, to be read again when it's next shown.
    static func isStale(_ read: Date?, now: Date) -> Bool {
        guard let read else { return true }
        let age = now.timeIntervalSince(read)
        return age < 0 || age > 900
    }
    /// A channel page's channel, and the banner, handle and counts from the same response.
    var channel: Channel?
    var header: ChannelHeader?
    /// What a playlist's own page said it is (title, count, owner): Back to one opened from a link shows them, not its bare ID.
    var playlist: Playlist?

    /// Read afresh. The old list's paging goes with it: its next page, if on its way, and how that went.
    func replace(with first: FeedPage, read: Date?) {
        cancelMore(); moreError = nil; manualContinuation = false
        videos = first.videos; more = first.more; self.read = read
    }
    /// The first of an answer whose rest is on its way. What follows isn't known yet, and the old list's next page doesn't. Unread until
    /// the rest is in: should that be cancelled or fail, the page is read again when it's next shown.
    func show(part videos: [FeedVideo]) { replace(with: FeedPage(videos: videos, more: nil), read: nil) }

    /// Nothing read: its paging and its request stay as they are.
    func forgetAnswer() { videos = []; read = nil; channel = nil; header = nil; playlist = nil }

    // MARK: Its request

    /// This page's request is under way, saying `progress`.
    var refreshing = false
    var progress = ""
    /// Why its last request failed, until the next one starts or it's dismissed.
    var error: (any Error)? {
        get { storedError }
        set { if newValue != nil || storedError != nil { storedError = newValue } }
    }
    private var storedError: (any Error)?

    // MARK: Its next page

    /// Kept until a result replaces it: a failed refresh leaves the same cards, still able to page.
    var more: (@MainActor () async throws -> FeedPage)? {
        get { storedMore }
        set { if newValue != nil || storedMore != nil { storedMore = newValue } }
    }
    private var storedMore: (@MainActor () async throws -> FeedPage)?
    /// The next page, on its way. Once cancelled, its answer is dropped however late it comes: the list it follows has gone.
    private(set) var loadingNext: Task<Void, Never>?
    var loadingMore: Bool { loadingNext != nil }
    var moreError: String?
    /// A next page that added nothing: the next one waits for Load More rather than being asked for at once.
    var manualContinuation = false
    /// It has had a first page this session, so its paging is its own and not the cache's.
    @ObservationIgnored var paginationInitialized = false

    func forgetPaging() { cancelMore(); more = nil; manualContinuation = false; moreError = nil; paginationInitialized = false }

    /// Fetches the next page, unless one is on its way. After a failure, or a page that added nothing, only `retry` asks again.
    func loadMore(retry: Bool = false, admits: @escaping (FeedVideo) -> Bool = { _ in true }) {
        guard let more, !loadingMore, retry || (moreError == nil && !manualContinuation) else { return }
        moreError = nil
        loadingNext = Task {
            do {
                let next = try await more()
                guard !Task.isCancelled else { return }
                append(next, admits: admits)
            } catch {
                guard !Task.isCancelled else { return }
                // With the session at its end, trying again won't do: the page asks to sign in again, as when its first page is refused.
                if error is SessionRejected { self.error = error }
                moreError = error is SessionRejected ? error.localizedDescription : "Couldn’t load more videos."
                FailureLog.note("A next page", error)
            }
            loadingNext = nil
        }
    }
    func cancelMore() {
        guard let loadingNext else { return }
        loadingNext.cancel(); self.loadingNext = nil
    }

    /// The next page's videos that aren't here yet, and what follows them. `admits`: a search's filter.
    func append(_ next: FeedPage, admits: (FeedVideo) -> Bool = { _ in true }) {
        let had = Set(videos.map(\.id))
        var known = had
        let added = next.videos.filter { known.insert($0.id).inserted && admits($0) }
        if !added.isEmpty { videos += added }
        // New videos the search's filter turned away (YouTube mixes older ones into "Today") aren't the end: a page of
        // only repeats is. Neither is followed on its own, so it can't loop; Load More asks for the next.
        let filteredAway = added.isEmpty && next.videos.contains { !had.contains($0.id) }
        more = !added.isEmpty || filteredAway || next.videos.isEmpty ? next.more : nil
        manualContinuation = added.isEmpty && (next.videos.isEmpty || filteredAway) && next.more != nil
    }

    // MARK: Where it's scrolled, and the answer that waits for its top

    /// An answer that would cut the list back, or move it, under someone reading further down.
    struct Held { let apply: (Library) -> Void; let answered: Date }
    @ObservationIgnored private(set) var held: Held?
    /// The held answer has something new: the New videos pill.
    private(set) var hasNews = false
    @ObservationIgnored private(set) var scrolledAway = false
    @ObservationIgnored private var selecting = false
    /// Back is about to scroll it to where it was, and until it has, where it says it is isn't its place.
    @ObservationIgnored private var settling = false
    var defersUpdates: Bool { scrolledAway || selecting }

    func hold(_ answer: Held, news: Bool) { held = answer; if hasNews != news { hasNews = news } }
    /// The held answer, no longer held.
    func takeHeld() -> Held? {
        defer { held = nil; if hasNews { hasNews = false } }
        return held
    }

    /// It's on screen, from its top (`settles` false) or about to be scrolled to where it was left.
    func appear(settles: Bool) { scrolledAway = settles; settling = settles; selecting = false }
    func setScrolled(_ away: Bool) {
        if settling { if away { settling = false }; return }
        scrolledAway = away
    }
    /// It has scrolled back to where it was, or had nowhere to go: its place is real from here.
    func settle(away: Bool) { settling = false; scrolledAway = away }
    func setSelecting(_ selecting: Bool) { self.selecting = selecting }
    func returnToTop() { settling = false; scrolledAway = false }
}
