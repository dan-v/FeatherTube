import Foundation
import Testing
@testable import TestSupport
@testable import FeatherTube

@Test func cachesOfRemovedFeaturesGoAndNothingElse() throws {
    let caches = TestMedia.folder.appending(path: "caches-\(UUID())"), manager = FileManager.default
    try manager.createDirectory(at: caches.appending(path: "LocalHome/lists"), withIntermediateDirectories: true)
    try manager.createDirectory(at: caches.appending(path: "Thumbnails"), withIntermediateDirectories: true)
    for name in ["LocalHome/lists/a.json", "dearrow.json", "playback-cache.json"] { try Data("{}".utf8).write(to: caches.appending(path: name)) }
    ApplicationLifecycle.removeLeftovers(from: caches)
    #expect(try manager.contentsOfDirectory(atPath: caches.path).sorted() == ["Thumbnails", "playback-cache.json"])
}
