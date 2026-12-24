import Foundation
import Testing
@testable import TubeCore
@testable import FeatherTube

/// What macOS goes by before any of the app's code has run.
@MainActor @Suite struct InfoPlistTests {
    private let info: [String: Any]

    init() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Info.plist").standardizedFileURL
        info = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
    }

    /// Without it, what macOS words for the app (a date, a list, a length of time) comes in the Mac's language, in the middle of an English sentence.
    @Test func theAppIsInEnglish() {
        #expect(info["CFBundleDevelopmentRegion"] as? String == "en")
    }

    @Test func theServiceAndTheLinksItNamesAreTheApps() throws {
        let services = try #require(info["NSServices"] as? [[String: Any]]), messages = services.compactMap { $0["NSMessage"] as? String }
        #expect(messages.count == 1 && messages.allSatisfy { ApplicationLifecycle.instancesRespond(to: NSSelectorFromString($0 + ":userData:error:")) })
        let links = try #require(info["CFBundleURLTypes"] as? [[String: Any]])
        #expect(Set(links.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }) == Set(Route.schemes))
    }
}
