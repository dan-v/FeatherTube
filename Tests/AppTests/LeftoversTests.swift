import Foundation
import Testing
@testable import TestSupport
@testable import FeatherTube

@Test func cachesOfRemovedFeaturesGoAndNothingElse() throws {
    let caches = TestMedia.folder.appending(path: "caches-\(UUID())"), manager = FileManager.default
    try manager.createDirectory(at: caches.appending(path: "LocalHome/lists"), withIntermediateDirectories: true)
    try manager.createDirectory(at: caches.appending(path: "Thumbnails"), withIntermediateDirectories: true)
    for name in ["LocalHome/lists/a.json", "dearrow.json", "playback-cache.json"] { try Data("{}".utf8).write(to: caches.appending(path: name)) }
    let helper = Resolver.helperCache(in: caches)
    for version in [helper, helper.deletingLastPathComponent().appending(path: "2026.01.01")] { try manager.createDirectory(at: version, withIntermediateDirectories: true) }
    ApplicationLifecycle.removeLeftovers(from: caches)
    #expect(try manager.contentsOfDirectory(atPath: caches.path).sorted() == ["Resolver", "Thumbnails", "playback-cache.json"])
    #expect(try manager.contentsOfDirectory(atPath: helper.deletingLastPathComponent().path) == [Resolver.helperVersion])
}
