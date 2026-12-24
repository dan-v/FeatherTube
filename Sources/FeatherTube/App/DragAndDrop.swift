import AppKit
import SwiftUI
import UniformTypeIdentifiers
import TubeCore

/// Drag and drop. A video or channel dragged from the app carries its youtube.com link and its title, so it lands in
/// Notes, Messages, Mail or Finder as a link; inside the app the targets take the dragged item itself (`DragPayload.current`)
/// rather than reading the link back. A drop from outside (a browser, text) is read for YouTube links (`DroppedLinks`).
/// Nothing is built for a card until a drag starts: the providers and pasteboard items are made in the drag's first event.
@MainActor
enum DragPayload {
    enum Item {
        case videos([FeedVideo])
        case channel(Channel)
    }
    /// What this app is dragging now; nil once the drag is over.
    private(set) static var current: Item?
    private static var watch: Timer?
    private static var releasedAt: TimeInterval?
    /// The page title a URL drag carries (Finder names a .webloc from it; Notes and Messages show it).
    static let urlName = NSPasteboard.PasteboardType("public.url-name")

    static var videos: [FeedVideo]? { if case .videos(let videos) = current { videos } else { nil } }
    static var channel: Channel? { if case .channel(let channel) = current { channel } else { nil } }

    /// A SwiftUI drag (a hovered card, a sidebar row) doesn't say when it ends, so it ends a second after the button comes up:
    /// long enough for the drop to have read it, and too short for any other drag to be mistaken for it.
    static func begin(_ item: Item) {
        current = item
        releasedAt = nil
        watch?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard NSEvent.pressedMouseButtons & 1 == 0 else { releasedAt = nil; return }
                let now = ProcessInfo.processInfo.systemUptime
                if let releasedAt { if now - releasedAt > 1 { end() } } else { releasedAt = now }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    static func end() {
        current = nil
        releasedAt = nil
        watch?.invalidate()
        watch = nil
    }

    /// What goes on the pasteboard for one link: the URL, its title, and the URL as text for fields that only take text.
    static func pasteboardItem(url: URL, title: String) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .URL)
        item.setString(title, forType: urlName)
        item.setString(url.absoluteString, forType: .string)
        return item
    }

    /// The same for a SwiftUI drag. Called when the drag starts, not when the view is drawn.
    static func itemProvider(url: URL, title: String, item: Item) -> NSItemProvider {
        begin(item)
        let provider = NSItemProvider(object: url as NSURL)
        provider.suggestedName = title
        let name = Data(title.utf8), text = Data(url.absoluteString.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: urlName.rawValue, visibility: .all) { done in done(name, nil); return nil }
        provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { done in done(text, nil); return nil }
        return provider
    }

    static func itemProvider(for video: FeedVideo) -> NSItemProvider { itemProvider(url: video.url, title: video.title, item: .videos([video])) }
    static func itemProvider(for channel: Channel) -> NSItemProvider {
        itemProvider(url: channel.url, title: channel.title, item: .channel(channel))
    }

    /// A small picture of the video under the pointer while it's dragged, from what's already decoded; nil draws the row itself.
    static func image(for video: FeedVideo) -> NSImage? {
        guard let url = Thumbnail.primaryURL(videoID: video.id, listing: video.thumbnailURL), let picture = cachedArtwork(url, pixels: 320) else { return nil }
        return NSImage(cgImage: picture, size: NSSize(width: 160, height: 90))
    }
}

/// What a drop brought in, read from its item providers: links, and text that may hold some.
struct DroppedItems {
    var urls: [URL] = []
    var text: String?

    static let types: [UTType] = [.url, .plainText]

    @MainActor static func load(_ providers: [NSItemProvider]) async -> DroppedItems {
        var items = DroppedItems()
        for provider in providers.prefix(20) {
            if provider.canLoadObject(ofClass: URL.self), let url = await load(URL.self, from: provider) { items.urls.append(url) }
            else if provider.canLoadObject(ofClass: String.self), let text = await load(String.self, from: provider) {
                items.text = [items.text, text].compactMap { $0 }.joined(separator: "\n")
            }
        }
        return items
    }

    @MainActor private static func load<T: _ObjectiveCBridgeable & Sendable>(_ type: T.Type, from provider: NSItemProvider) async -> T? where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: type) { value, _ in continuation.resume(returning: value) }
        }
    }

    var routes: [Route] { DroppedLinks.routes(urls: urls, text: text) }
}

extension AppModel {
    /// The videos a drop carries: what was dragged from this app as it was, or the videos its links name, from what's loaded or,
    /// failing that, from YouTube (without playing them). At most 20.
    func droppedVideos(_ providers: [NSItemProvider]) async throws -> [FeedVideo] {
        if let videos = DragPayload.videos { return videos }
        let items = await DroppedItems.load(providers)
        let ids = DroppedLinks.videoIDs(urls: items.urls, text: items.text)
        var videos: [FeedVideo] = []
        for id in ids where !videos.contains(where: { $0.id == id }) { videos.append(try await linkedVideo(id: id)) }
        return videos
    }

    /// A video named only by its link: what's loaded, or its details from YouTube, as the queue's link drops always did.
    func linkedVideo(id: String) async throws -> FeedVideo {
        if let video = loadedVideo(id: id) { return video }
        let epoch = PremiumSession.generation
        guard let link = VideoLink.canonicalURL(id) else { throw CancellationError() }
        let stream = try await Resolver().playback(link, height: 360, av1: false)
        try PremiumSession.check(epoch)
        let marks = stream.lean && stream.channel == nil && stream.uploader == nil ? await YouTubeAccount.watchMarks(videoID: id) : nil
        try PremiumSession.check(epoch)
        try Task.checkCancellation()
        return FeedVideo(id: id, title: stream.title, channelID: stream.channel_id ?? "",
                         channelTitle: stream.channel ?? stream.uploader ?? marks?.channelTitle ?? "YouTube",
                         duration: stream.duration, timestamp: stream.timestamp)
    }

    /// Dropped on Watch Later: saved, those already there left as they are. ⌘Z takes them out again.
    func saveToWatchLater(_ videos: [FeedVideo]) {
        let new = videos.filter { !library.isInWatchLater($0.id) && !library.changingWatchLater.contains($0.id) }
        guard !new.isEmpty else { announce("Already in Watch Later"); return }
        new.forEach { toggleWatchLater($0) }   // each registers its own undo; ⌘Z takes them all out again, as one
        announce(new.count == 1 ? "Saved to Watch Later" : "Saved \(new.count) videos to Watch Later")
    }

    /// Dropped on the queue's button or Up Next: queued at the end, as Q does.
    func queueDropped(_ videos: [FeedVideo]) {
        guard !videos.isEmpty else { return }
        if videos.allSatisfy({ playbackLibrary.isQueued($0.id) }) { announce("Already in Up Next"); return }
        guard edits.enqueue(videos) else { return }   // full, which the library's error says
        announce(videos.count == 1 ? "Added to Up Next" : "Added \(videos.count) videos to Up Next")
    }

    /// What every video target does with a drop: the dragged videos at once, or the linked ones once they're known.
    func receiveVideoDrop(_ providers: [NSItemProvider], then perform: @escaping ([FeedVideo]) -> Void) {
        if let videos = DragPayload.videos { DragPayload.end(); perform(videos); return }
        Task { @MainActor in
            do {
                let videos = try await droppedVideos(providers)
                if videos.isEmpty { library.error = "That isn’t a YouTube video link." } else { perform(videos) }
            } catch is CancellationError {}
            catch { playbackLibrary.error = FailureMessage.summary(error.localizedDescription) }
        }
    }

    /// The window's drop: the links in it, opened.
    func receiveLinkDrop(_ providers: [NSItemProvider]) {
        Task { @MainActor in
            if !openDropped(await DroppedItems.load(providers).routes) { library.error = "That isn’t a YouTube link." }
        }
    }

    /// A link dropped anywhere else on the window opens where it points: a video plays, a channel, playlist or search opens.
    /// A drag from inside the app is never taken this way, so a drop that misses its target doesn't start a video.
    func openDropped(_ routes: [Route]) -> Bool {
        guard let route = routes.first(where: \.isWatch) ?? routes.first else { return false }
        open(route)
        return true
    }

    private func announce(_ message: String) { AccessibilityNotification.Announcement(message).post() }
}

/// A place videos can be dropped: it lights up with `Fill.selected` while one is over it (and a dashed edge for a panel, as the
/// queue's), and hands over the videos, resolved, when one lands. A channel drag passes it by.
struct VideoDropTarget: ViewModifier {
    enum Look { case row, panel }
    var look = Look.row
    let perform: ([FeedVideo]) -> Void
    @Environment(AppModel.self) private var app
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .background { if targeted && look == .row { DropHighlight(look: look) } }
            .overlay { if targeted && look == .panel { DropHighlight(look: look) } }
            .onDrop(of: DroppedItems.types, delegate: VideoDrop(app: app, targeted: $targeted, perform: perform))
    }
}

extension View {
    func videoDropTarget(_ look: VideoDropTarget.Look = .row, perform: @escaping ([FeedVideo]) -> Void) -> some View {
        modifier(VideoDropTarget(look: look, perform: perform))
    }
}

/// The target's wash: a sidebar row's selection shape, bleeding past its label to the row's edges; a panel's inset dashed edge.
struct DropHighlight: View {
    let look: VideoDropTarget.Look
    var body: some View {
        switch look {
        case .row:
            Radius.shape(Radius.control).fill(Fill.selected).padding(.horizontal, -Space.s6).padding(.vertical, -Space.s4).allowsHitTesting(false)
        case .panel:
            Radius.shape(Radius.control).fill(Fill.selected)
                .overlay { Radius.shape(Radius.control).strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
                .padding(Space.s4).allowsHitTesting(false)
        }
    }
}

private struct VideoDrop: DropDelegate {
    let app: AppModel
    @Binding var targeted: Bool
    let perform: ([FeedVideo]) -> Void

    func validateDrop(info: DropInfo) -> Bool { DragPayload.channel == nil && info.hasItemsConforming(to: DroppedItems.types) }
    func dropEntered(info: DropInfo) { targeted = validateDrop(info: info) }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        app.receiveVideoDrop(info.itemProviders(for: DroppedItems.types), then: perform)
        return true
    }
}

/// The window's own drop: a YouTube link from a browser or in text opens. Drags from the app's own lists aren't taken.
struct WindowLinkDrop: DropDelegate {
    let app: AppModel
    func validateDrop(info: DropInfo) -> Bool { DragPayload.current == nil && info.hasItemsConforming(to: DroppedItems.types) }
    func dropUpdated(info: DropInfo) -> DropProposal? { validateDrop(info: info) ? DropProposal(operation: .copy) : DropProposal(operation: .forbidden) }
    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info) else { return false }
        app.receiveLinkDrop(info.itemProviders(for: DroppedItems.types))
        return true
    }
}
