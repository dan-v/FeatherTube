import Foundation
import TubeCore

/// YouTube's visionOS client (`TubeCore.InnerTubePlayer`), whose addresses need no solving and no token: one request, about 0.08 s
/// against the warm helper's 1.2 s signed out (`ResolveBench`). It takes no cookies (yt-dlp skips it with them), so it can't see
/// an account's Premium formats: signed out it's the first asked, signed in it follows the account's own.
struct CookielessSource: MediaSource {
    /// The name the startup reports know it by.
    let name = "native", asksAccount = false

    /// Signed in, someone is waiting, or it's a live stream, where the account's answer is no help and the helper's keeps only
    /// 30 seconds to go back to. Look-ahead has time to ask the helper for the account's formats.
    static func willDo(_ ask: MediaAsk) -> Bool { !ask.signedIn || ask.cookielessWillDo || ask.urgency.isRaised || ask.log[\.live] }

    func wanted(_ ask: MediaAsk, after failures: [SourceFailure]) -> Bool { ask.videoID != nil && Self.willDo(ask) }

    func answer(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer {
        // Its own task, as `PlayerSource`'s.
        let demand = RequestDemand.current
        return try await Task.detached(priority: .userInitiated) {
            try await RequestDemand.$current.withValue(demand) {
                let began = ProcessInfo.processInfo.systemUptime
                defer { ask.log.time("native_seconds", ProcessInfo.processInfo.systemUptime - began) }
                return try await run(ask, engine)
            }
        }.value
    }

    private func run(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer {
        guard let videoID = ask.videoID else { throw SourceFailure(.video("no_id")) }
        // The account's answer already said this stream is on: Android VR first (its answer has the title too), one round trip fewer.
        if ask.log[\.live], let answer = await window(videoID, engine),
           let reply = LivePlayer.helperReply(answer: answer.data, manifest: answer.manifest, videoID: videoID, height: ask.choice.height) {
            return try decoded(reply, ask)
        }
        do { return try await attempt(videoID, ask, engine) } catch let failure as SourceFailure where failure.reason == .forbidden {
            // This visitor ID's files want a token; another's may not.
            NativePremium.note("net.native.visitor_refused")
            engine.forgetVisitor()
            ask.log[\.cookieless] = nil
            return try await attempt(videoID, ask, engine)
        }
    }

    private func attempt(_ videoID: String, _ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer {
        let answer: Data
        do { answer = try await engine.cookieless(ask, videoID: videoID).value } catch {
            throw SourceFailure(FailureMessage.saysOffline(error) ? .offline : .broken("error"))
        }
        if let refusal = InnerTubePlayer.refusal(answer, whoeverAsks: ask.signedIn) { throw Unplayable(message: refusal) }
        switch InnerTubePlayer.parse(answer, videoID: videoID) {
        case .video(let video):
            guard let picked = ask.choice.pick(from: video.formats), let reply = InnerTubePlayer.helperReply(video, choice: picked) else { throw SourceFailure(.video("no_choice")) }
            if await engine.visitorIsRefused(readingEndOf: picked.video.url, waiting: ask.urgency.isRaised) { throw SourceFailure(.forbidden) }
            return try decoded(reply, ask)
        case .miss(.live):
            // On now, from its manifest (`TubeCore.LivePlayer`): Android VR's, four hours back, or the hour this answer has.
            // Upcoming, or with no manifest anyone may have, it's the helper's.
            guard let hour = LivePlayer.manifest(in: answer, videoID: videoID) else { throw SourceFailure(.live) }
            let whole = await window(videoID, engine)?.manifest
            if whole == nil { NativePremium.note("net.native.live.hour") }
            guard let reply = LivePlayer.helperReply(answer: answer, manifest: whole ?? hour, videoID: videoID, height: ask.choice.height) else { throw SourceFailure(.live) }
            return try decoded(reply, ask)
        case .miss(let miss):
            // Paid: the end of it signed out. Signed in the account may have the membership or Premium this can't see. A stream that
            // just ended has nothing for an account either.
            if let message = miss.finalMessage, miss == .justEnded || PaidContent.isFinal(signedIn: ask.signedIn, fromAccount: false) { throw Unplayable(message: message) }
            throw SourceFailure(.video(miss.label))
        }
    }

    /// Android VR's answer to a stream that's on, with its four-hour manifest.
    private func window(_ videoID: String, _ engine: MediaEngine) async -> (data: Data, manifest: URL)? {
        NativePremium.note("net.native.live_player")
        guard let data = try? await engine.youTube(MediaEngine.post(LivePlayer.body(videoID: videoID), LivePlayer.headers(visitorData: engine.visitor))),
              let manifest = LivePlayer.manifest(in: data, videoID: videoID) else { return nil }
        NativePremium.note("net.native.live.window")
        return (data, manifest)
    }

    private func decoded(_ reply: Data, _ ask: MediaAsk) throws -> MediaAnswer {
        guard var stream = try? Resolver.decodeStream(reply), (stream.requested_formats?.count ?? 0) > 1 || stream.isLiveManifest else { throw SourceFailure(.video("decode")) }
        stream.lean = !stream.isLiveManifest; stream.answeredInProcess = true
        stream.withoutAccount = ask.signedIn && !stream.isLiveManifest
        if !stream.isLiveManifest { stream.source = name }
        return MediaAnswer(reply: reply, stream: stream)
    }
}
