import Foundation
import MediaFixtures
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Who waits for an index, who shares a read, and what's kept: a store of each test's own, its reads answered by hand.
@MainActor @Suite struct IndexStoreTests {
    let reads = Answer<FragmentIndex>(), index = try! FragmentIndex.parse(FragmentedMedia.header(segments: 60))
    func store(joinable: TimeInterval = 60, capacity: Int = 96) -> IndexStore {
        IndexStore(joinable: joinable, limit: 60, capacity: capacity) { [reads] _, _, _, _ in try await reads() }
    }
    func url(_ n: Int = 1) -> URL { URL(string: "https://media.example/\(n).mp4")! }
    func ask(_ store: IndexStore, _ url: URL, within patience: TimeInterval = 60) -> Task<FragmentIndex, any Error> { Task { try await store.index(for: url, within: patience) } }

    /// A click joins the read a hover began, and one of them leaving takes nothing from the other.
    @Test func twoWaitersShareOneRead() async throws {
        let store = store(), first = ask(store, url()), second = ask(store, url())
        await until({ reads.isWaiting })
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(store.reading == 1 && store.isReading(url()))
        reads.give(index)
        #expect(try await second.value == index && store.reading == 0 && reads.asked == 1)
        #expect(try await store.index(for: url()) == index && reads.asked == 1, "and it's kept")
    }

    /// The next click finds it further along, or done.
    @Test func aReadNobodyWaitsForGoesOn() async throws {
        let store = store(), left = ask(store, url())
        await until({ reads.isWaiting })
        left.cancel()
        await #expect(throws: CancellationError.self) { try await left.value }
        #expect(store.cached(url()) == nil && store.reading == 1)
        reads.give(index)
        await until({ store.reading == 0 })
        #expect(store.cached(url()) == index)
    }

    @Test func patienceEndsTheWaitNotTheRead() async throws {
        let store = store()
        await #expect(throws: URLError(.timedOut)) { try await store.index(for: url(), within: 0.02) }
        #expect(store.reading == 1)
        let again = ask(store, url())
        try await Task.sleep(for: .milliseconds(5))
        reads.give(index)
        #expect(try await again.value == index && reads.asked == 1)
    }

    /// One that has gone too long without an answer gets another beside it, and whichever comes first serves everyone.
    @Test(arguments: [true, false]) func aSlowReadGetsAnotherBesideIt(theFirstAnswers: Bool) async throws {
        let store = store(joinable: 0), first = ask(store, url())
        await until({ reads.asked == 1 })
        let second = ask(store, url())
        await until({ reads.asked == 2 })
        if !theFirstAnswers { reads.fail(URLError(.timedOut)); try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.reading == 1, "the first failing says nothing about the second")
        reads.give(index)
        let answers = try await [first.value, second.value]
        #expect(answers == [index, index])
        #expect(store.reading == 0)
        if theFirstAnswers { reads.fail(); try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.cached(url()) == index)
    }

    @Test func aFailureReachesEveryoneAndIsNotKept() async throws {
        let store = store(), first = ask(store, url()), second = ask(store, url())
        await until({ reads.isWaiting })
        reads.fail()
        await #expect(throws: Refused.self) { try await first.value }
        await #expect(throws: Refused.self) { try await second.value }
        #expect(store.reading == 0 && store.cached(url()) == nil)
    }

    @Test func theOldestGoesWhenItsFull() async throws {
        let store = store(capacity: 2)
        for n in 1...3 {
            let asked = ask(store, url(n))
            await until({ reads.isWaiting })
            reads.give(index)
            _ = try await asked.value
        }
        #expect(store.cached(url(1)) == nil && store.cached(url(2)) != nil && store.cached(url(3)) != nil)
    }

    /// Another session: nothing of the last one's is kept, and what was on its way doesn't come back.
    @Test func clearingEndsEverything() async throws {
        let store = store(), known = ask(store, url(1))
        await until({ reads.isWaiting })
        reads.give(index)
        _ = try await known.value
        let waiting = ask(store, url(2))
        await until({ reads.isWaiting })
        store.clear()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(store.reading == 0 && store.cached(url(1)) == nil)
        reads.fail(CancellationError())
        try await Task.sleep(for: .milliseconds(5))
        #expect(store.reading == 0 && store.cached(url(2)) == nil)
    }
}
