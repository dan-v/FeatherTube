import TubeCore
import SwiftUI
import ImageIO

private final class ArtworkBox {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

/// Decoded images in memory. Readable from the main thread, so a card coming back into view shows its
/// picture on its first frame instead of flashing a placeholder for one async hop. Decoding costs far more
/// energy than keeping a thumbnail around, and the system purges this under memory pressure.
nonisolated(unsafe) private let decodedArtwork: NSCache<NSString, ArtworkBox> = {
    let cache = NSCache<NSString, ArtworkBox>()
    cache.totalCostLimit = 72 * 1024 * 1024
    cache.countLimit = 400
    return cache
}()

/// The window out of sight (hidden, minimised, covered): nothing would draw what's decoded, so it goes, along with the hardware
/// decoder's sessions. Pictures on screen keep their own copy, so coming back shows them at once; scrolling decodes again from disk.
func releaseDecodedArtwork() {
    decodedArtwork.removeAllObjects()
    HardwareJPEG.releaseSessions()
}

private func artworkKey(_ url: URL, _ pixels: Int) -> NSString { url.absoluteString + "#\(pixels)" as NSString }

/// What's already decoded for this picture, at this size, larger, or near enough not to decode again. Never loads anything.
func cachedArtwork(_ url: URL, pixels: Int) -> CGImage? {
    if let exact = decodedArtwork.object(forKey: artworkKey(url, pixels))?.image { return exact }
    for size in GridMetrics.thumbnailSizes where Double(size) >= Double(pixels) * 0.8 {
        if let larger = decodedArtwork.object(forKey: artworkKey(url, size))?.image { return larger }
    }
    return nil
}

/// Shared encoded and decoded caches; requests and decoding stay off the UI actor.
private actor ArtworkStore {
    static let shared = ArtworkStore()
    private let cache = decodedArtwork
    /// Pictures the host says don't exist (404, 410): asking again won't help, unlike a timeout or a dropped connection.
    private var gone = Set<String>()
    func isGone(_ url: URL) -> Bool { gone.contains(url.absoluteString) }
    fileprivate func markGone(_ url: URL) { if gone.count > 2000 { gone.removeAll() }; gone.insert(url.absoluteString) }
    /// In-flight loads and how many views still want each; the last one leaving cancels the download.
    private var pending: [String: (task: Task<CGImage?, Never>, waiters: Int)] = [:]
    /// Video pictures and channel pictures cache apart. Avatars are a few kilobytes and a channel's address changes when its
    /// picture does, so they are kept indefinitely in a store of their own; sharing one small cache, thumbnails (about 100 KB
    /// each) pushed every avatar out within a session, and each was downloaded again.
    private let session: URLSession
    private let avatarSession: URLSession
    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = URLCache(memoryCapacity: 2 * 1024 * 1024, diskCapacity: 300 * 1024 * 1024,
                                           directory: AppFolders.caches.appendingPathComponent("Thumbnails"))
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration)
        let avatars = configuration.copy() as! URLSessionConfiguration
        avatars.urlCache = URLCache(memoryCapacity: 1024 * 1024, diskCapacity: 40 * 1024 * 1024,
                                    directory: AppFolders.caches.appendingPathComponent("Avatars"))
        avatarSession = URLSession(configuration: avatars)
    }
    /// `soon`: a card on screen waits for it, so it goes ahead of prefetches and launch's housekeeping.
    func image(url: URL, pixels: Int, soon: Bool = true) async -> CGImage? {
        guard url.scheme == "https", let host = url.host,
              CardArtwork.hosts.contains(host) || ["yt3.googleusercontent.com", "yt3.ggpht.com"].contains(host) else { return nil }
        // A live frame changes as the stream plays: asked again once its max-age is up, and not kept decoded past this view.
        let live = CardArtwork.isLiveFrame(url)
        let key = artworkKey(url, pixels) as String
        // A larger decode already in memory (a card's) serves a small row too, instead of a second decode.
        if let cached = cachedArtwork(url, pixels: pixels) { return cached }
        // The host said this picture doesn't exist (an old video's hq720): not asked again each time its card shows.
        if gone.contains(url.absoluteString) { return nil }
        if let entry = pending[key] {
            pending[key]?.waiters += 1
            return await wait(for: entry.task, key: key, keeps: !live)
        }
        let session = CardArtwork.hosts.contains(host) ? session : avatarSession
        let task = Task.detached(priority: soon ? .userInitiated : .utility) { () -> CGImage? in
            let data: Data, response: URLResponse
            var request = URLRequest(url: url)
            if live { request.cachePolicy = .useProtocolCachePolicy }
            do { (data, response) = try await session.data(for: request) } catch {
                return nil
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 || status == 410 { await ArtworkStore.shared.markGone(url) }
            // The cache keeps any answer and this session's policy serves it without asking again, so a 404 (a picture not made
            // yet: a new upload, a stream before it starts) would stay a 404 across launches. Only pictures are kept.
            if status != 200 { session.configuration.urlCache?.removeCachedResponse(for: request) }
            guard status == 200, data.count < 1_000_000, !Task.isCancelled else {
                return nil
            }
            if let image = HardwareJPEG.thumbnail(data, maxPixels: pixels) { return image }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0,
                [kCGImageSourceCreateThumbnailFromImageAlways: true,
                 kCGImageSourceThumbnailMaxPixelSize: pixels,
                 kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
        }
        pending[key] = (task, 1)
        return await wait(for: task, key: key, keeps: !live)
    }

    private func wait(for task: Task<CGImage?, Never>, key: String, keeps: Bool = true) async -> CGImage? {
        let image = await withTaskCancellationHandler { await task.value } onCancel: { Task { await self.leave(key, task: task) } }
        if pending[key]?.task == task { pending[key] = nil }
        if keeps, let image, cache.object(forKey: key as NSString) == nil {
            cache.setObject(ArtworkBox(image), forKey: key as NSString, cost: image.bytesPerRow * image.height)
        }
        return image
    }

    /// A view scrolled away before its image arrived; with nobody else waiting, stop downloading and decoding it.
    private func leave(_ key: String, task: Task<CGImage?, Never>) {
        guard let entry = pending[key], entry.task == task else { return }
        if entry.waiters > 1 { pending[key]?.waiters -= 1; return }
        pending[key] = nil
        task.cancel()
    }
}

/// Decodes pictures just beyond the edge the grid is scrolling toward, so a card arrives with its picture rather than a
/// placeholder and a fade. A new batch replaces the last: what it already finished stays cached, the rest is dropped
/// (a visible card waiting on the same picture keeps that download alive).
@MainActor enum ArtworkPrefetch {
    /// What's on its way, by picture and size. Called about every 0.1 s while the grid scrolls: only pictures that left the
    /// look-ahead are cancelled and only new ones started, rather than every download dropped and begun again.
    private static var tasks: [NSString: (id: UUID, task: Task<Void, Never>)] = [:]

    static func prefetch(_ urls: [URL], pixels: Int) {
        // A live frame is never kept decoded, so it would be fetched again on every scroll tick: those load when they show.
        let wanted = urls.filter { !CardArtwork.isLiveFrame($0) && cachedArtwork($0, pixels: pixels) == nil }.prefix(12)
        let keys = Set(wanted.map { artworkKey($0, pixels) })
        for (key, entry) in tasks where !keys.contains(key) { entry.task.cancel(); tasks[key] = nil }
        for url in wanted {
            let key = artworkKey(url, pixels), id = UUID()
            guard tasks[key] == nil else { continue }
            tasks[key] = (id, Task(priority: .utility) {
                _ = await ArtworkStore.shared.image(url: url, pixels: pixels, soon: false)
                await MainActor.run { if tasks[key]?.id == id { tasks[key] = nil } }
            })
        }
    }
}

/// For views that need the decoded image itself, such as a storyboard frame cropped from its sheet.
func loadArtwork(_ url: URL, pixels: Int) async -> CGImage? { await ArtworkStore.shared.image(url: url, pixels: pixels) }

/// A picture, or its fallback. A load can come back empty for a passing reason (a timeout while many pictures queue, a dropped
/// connection, the host throttling, a shared download cancelled by the look-ahead just as a card wanted it), so it's asked for three
/// times; one the host says is gone isn't asked for again.
func loadPicture(_ url: URL, fallback: URL?, pixels: Int) async -> CGImage? {
    for attempt in 0..<3 {
        if let image = await ArtworkStore.shared.image(url: url, pixels: pixels) { return image }
        guard !Task.isCancelled else { return nil }
        if let fallback, let image = await ArtworkStore.shared.image(url: fallback, pixels: pixels) { return image }
        guard !Task.isCancelled else { return nil }
        let gone = await ArtworkStore.shared.isGone(url)
        let fallbackGone = if let fallback { await ArtworkStore.shared.isGone(fallback) } else { true }
        if gone && fallbackGone { return nil }
        if attempt < 2 { try? await Task.sleep(for: .milliseconds(attempt == 0 ? 600 : 2000)) }
        guard !Task.isCancelled else { return nil }
    }
    return nil
}

struct RemoteArtwork: View {
    let url: URL?
    let pixels: Int
    var fallbackURL: URL? = nil
    /// Off when the container already clips to a shape: one clip fewer per card.
    var clips = true
    @State private var loaded: CGImage?
    @State private var loadedURL: URL?
    /// Both images failed (a removed or private video's are 404s): say so rather than look like it is still loading.
    @State private var missingURL: URL?

    private var shown: CGImage? {
        guard let url else { return nil }
        if loadedURL == url, let loaded { return loaded }
        // The fallback already decoded (the main picture missing, or still on its way) beats an empty box.
        return cachedArtwork(url, pixels: pixels) ?? fallbackURL.flatMap { cachedArtwork($0, pixels: pixels) }
    }

    var body: some View {
        // Fills and clips to the size its container proposes; no GeometryReader per artwork.
        if clips { picture.clipped() } else { picture }
    }

    private var picture: some View {
        Group {
            if let image = shown { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            else if fallbackURL != nil, let url, missingURL == url {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            else { Color.clear }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .onDisappear { loaded = nil; loadedURL = nil }   // the view holds no image off screen; the cache decides what stays
        .task(id: url) {
            guard let url else { return }
            // `shown` reads the decoded cache, which SwiftUI doesn't observe. When the look-ahead or a card sharing this picture
            // filled it after this body was drawn, the old `shown == nil` guard returned here with nothing published: the card
            // stayed an empty box until a hover redrew it (signed-in Home, 2026-11-16). A cache hit is published as state.
            let cached = cachedArtwork(url, pixels: pixels)
            switch CardArtwork.loadStart(published: loadedURL == url && loaded != nil, cached: cached != nil) {
            case .showing: return
            case .adopt: loaded = cached; loadedURL = url; return
            case .load: break
            }
            let image = await loadPicture(url, fallback: fallbackURL, pixels: pixels)
            guard !Task.isCancelled else { return }
            guard let image else {
                if fallbackURL != nil { missingURL = url }; return
            }
            // Arriving from the network or disk, it settles in rather than popping; from memory there's no animation at all.
            withAnimation(Motion.fast) { loaded = image; loadedURL = url }
        }
    }
}

struct Thumbnail: View {
    let videoID: String
    /// The listing's card-sized image when it has one; otherwise the full hq720 frame.
    var url: URL? = nil
    /// Decode size: a card asks for `GridMetrics.thumbnailPixels`; small rows (queue, palette) need about half that.
    var pixels = 640
    var clips = true
    /// The flat colour while it loads. Off for a card drawn over its own resting copy (the hovered card): the resting picture
    /// shows through until this one's is there, instead of a grey flash.
    var placeholder = true

    static func primaryURL(videoID: String, listing: URL?) -> URL? { CardArtwork.primary(videoID: videoID, listing: listing) }

    var body: some View {
        // One flat colour under the picture while it loads: nothing to lay out, nothing to draw twice.
        let primary = Self.primaryURL(videoID: videoID, listing: url)
        RemoteArtwork(url: primary, pixels: pixels, fallbackURL: CardArtwork.fallback(videoID: videoID, primary: primary), clips: clips)
            .background { if placeholder { TubeStyle.placeholder } }   // this form doesn't read the safe area on every scrolled frame
    }
}
