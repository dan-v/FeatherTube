import Foundation
import MediaFixtures
import TubeCore
@testable import FeatherTube

extension DistantServer {
    /// A server whose addresses the app will play, though they're this Mac's.
    @MainActor static func trusted(_ files: [String: Data] = [:]) -> DistantServer {
        IndexedMedia.allowLocalFixtures = true
        return DistantServer(files)
    }
    /// One with the made media.
    static func made(_ files: [String: Data] = [:]) async throws -> DistantServer { await trusted(try await MadeMedia.files.value.merging(files) { $1 }) }
    func stream(_ change: Change = Change()) -> FeatherTube.Stream { try! Resolver.decodeStream(reply(change)) }
}
