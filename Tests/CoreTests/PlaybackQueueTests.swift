import Foundation
import Testing
import TubeCore

@Suite struct PlaybackQueueTests {
    @Test func playbackState() {
        func video(_ id: String, title: String = "Video", duration: Double? = 120) -> FeedVideo {
            FeedVideo(id: id, title: title, channelID: "UC_x5XG1OV2P6uZZ5FSM9Ttw", channelTitle: "Channel", duration: duration, timestamp: nil)
        }
        let first = video("dQw4w9WgXcQ"), second = video("jNQXAC9IVRw"), third = video("7JOW7TTOGfI")
        var state = PlaybackState(queueLimit: 2)
        #expect(state.enqueue(first) == true)
        #expect(state.enqueue(second) == true)
        #expect(state.enqueue(third) == false, "A full queue must not silently drop a queued item")
        #expect(state.queue.map(\.id) == [first.id, second.id])
        #expect(state.apply(.insert(second, at: 0)) == true, "Play Next on one that's queued, however full it is")
        #expect(state.queue.map(\.id) == [second.id, first.id])
        state.apply(.move(id: second.id, to: 1))
        #expect(state.queue.map(\.id) == [first.id, second.id])
        #expect(state.takeQueuedVideo(id: first.id)?.id == first.id)
        #expect(state.takeQueuedVideo(id: second.id)?.id == second.id)
        #expect(state.queue.isEmpty)
        #expect(state.enqueue(video("not-an-id")) == false)

        let start = Date(timeIntervalSince1970: 1_000)
        state.recordWatch(first, seconds: 35, at: start)
        #expect(state.resumePosition(for: first.id) == 35)
        state.recordWatch(first, seconds: .nan, at: start)
        #expect(state.resumePosition(for: first.id) == 35, "Invalid progress must not erase a useful resume position")
        state.recordWatch(first, seconds: 120, completed: true, at: start.addingTimeInterval(1))
        state.recordWatch(first, seconds: 10, at: start.addingTimeInterval(2))
        #expect(state.isWatched(first.id), "Rewinding must preserve a previous watched marker")
        #expect(state.resumePosition(for: first.id) == 10, "Watched again, it keeps its place")
        state.markUnwatched(id: first.id)
        #expect(!state.isWatched(first.id) && state.record(for: first.id)?.seconds == 0, "Unmarking starts the video over")
        #expect(state.history.first?.id == first.id, "Unmarking keeps the record's place in history")
        do {
            // Queue edits undo by inverse: undoing one video's change leaves what happened to the others since.
            func v(_ n: Int) -> FeedVideo { FeedVideo(id: String(format: "q%010d", n), title: "\(n)", channelID: "", channelTitle: "C", duration: 60, timestamp: nil) }
            var queue = PlaybackState()
            _ = queue.enqueue(v(1))
            let add = QueueEdit.insert(v(2), at: 1), undoAdd = add.inverse(before: queue.queue)!
            queue.apply(add)
            _ = queue.takeQueuedVideo(id: v(1).id)   // played meanwhile
            _ = queue.enqueue(v(3))                  // added meanwhile
            queue.apply(undoAdd)
            #expect(queue.queue.map(\.id) == [v(3).id], "Undoing the add took out only that video: \(queue.queue.map(\.id))")
            _ = queue.enqueue(v(4)); _ = queue.enqueue(v(5))
            let removal = QueueEdit.remove(id: v(4).id), putBack = removal.inverse(before: queue.queue)!
            queue.apply(removal); queue.apply(putBack)
            #expect(queue.queue.map(\.id) == [v(3).id, v(4).id, v(5).id], "A removal comes back where it was")
            let move = QueueEdit.move(id: v(5).id, to: 0), moveBack = move.inverse(before: queue.queue)!
            queue.apply(move); #expect(queue.queue.first?.id == v(5).id)
            queue.apply(moveBack); #expect(queue.queue.map(\.id) == [v(3).id, v(4).id, v(5).id])
            let next = QueueEdit.insert(v(4), at: 0)
            #expect(next.inverse(before: queue.queue) == .move(id: v(4).id, to: 1), "Play Next on a queued video undoes to its old place")
            #expect(!queue.apply(.remove(id: v(9).id)) && QueueEdit.remove(id: v(9).id).inverse(before: queue.queue) == nil)
        }
        do {
            // Marked watched by mistake and undone: how far in it was, and where it stood in History, both come back.
            var undone = PlaybackState()
            undone.recordWatch(second, seconds: 50, at: start)
            undone.recordWatch(first, seconds: 40, at: start.addingTimeInterval(1))
            let before = undone.record(for: second.id)!
            undone.recordWatch(second, seconds: 50, completed: true, at: start.addingTimeInterval(9))
            #expect(undone.isWatched(second.id) && undone.history.first?.id == second.id)
            undone.restoreWatchRecord(before)
            #expect(undone.record(for: second.id) == before && undone.resumePosition(for: second.id) == 50 && !undone.isWatched(second.id))
            #expect(undone.history.map(\.id) == [first.id, second.id])
        }
        state.recordWatch(first, seconds: 120, completed: true, at: start.addingTimeInterval(2))
        state.recordWatch(second, seconds: 3, at: start.addingTimeInterval(3))
        #expect(state.resumePosition(for: second.id) == nil)
        state.recordWatch(second, seconds: 115, at: start.addingTimeInterval(4))
        #expect(state.resumePosition(for: second.id) == nil, "Near-end playback must not resume into the credits")
        #expect(state.isWatched(second.id), "Stopping in the outro counts as watched")
        #expect(!PlaybackState.isNearEnd(1500, of: 3600) && PlaybackState.isNearEnd(3310, of: 3600) && !PlaybackState.isNearEnd(3290, of: 3600),
                     "Long videos count at most the last five minutes")
        #expect(PlaybackState.isNearEnd(545, of: 600) && !PlaybackState.isNearEnd(535, of: 600), "A ten-minute video counts its last minute")
        #expect(PlaybackState.isNearEnd(91, of: 120) && !PlaybackState.isNearEnd(89, of: 120), "A short video counts at most its last quarter")
        state.recordWatch(third, seconds: 20, at: start.addingTimeInterval(5))
        #expect(state.history.map(\.id) == [third.id, second.id, first.id] && state.record(for: first.id) != nil, "Nothing falls off the end")
        let encoded = try! JSONEncoder().encode(state)
        let decoded = try! JSONDecoder().decode(PlaybackState.self, from: encoded)
        #expect(decoded.history == state.history && decoded.queue == state.queue)
        #expect(decoded.record(for: third.id) == state.record(for: third.id) && decoded.resumePosition(for: third.id) == 20,
                     "Decoded state answers lookups from its rebuilt index")
        state.recordWatch(third, seconds: 120, completed: true, at: start.addingTimeInterval(6))
        #expect(state.isWatched(third.id) && state.record(for: third.id)?.seconds == 120, "Index follows the newest record")
        state.removeWatchRecord(id: third.id)
        #expect(!state.isWatched(third.id) && state.record(for: third.id) == nil, "Removal clears indexed lookups")
    }
}
