import AudioToolbox
import Foundation

/// Starts the audio output as a video opens, so it's running by the time the player wants it. AVPlayer starts its audio queue
/// only once the first frame is decoded, and with the output idle, the first queue to start waits for the device itself: 0.3–0.5 s
/// on Bluetooth headphones (measured, AirPods Pro), with the player's lock held, so it can't play and the main thread blocks
/// on the player meanwhile. A silent queue started at the click overlaps that with resolving and fetching, and the player's
/// queue then joins a running device. Nothing runs until a video opens; the silence stops once the video plays, or after a few
/// seconds if it never does. `--no-audio-warmup` turns it off for comparisons.
enum AudioWarmup {
    private static let queue = DispatchQueue(label: "FeatherTube.AudioWarmup", qos: .userInitiated)
    private static let callbacks = DispatchQueue(label: "FeatherTube.AudioWarmup.buffers", qos: .userInitiated)
    // Accessed only on `queue`.
    nonisolated(unsafe) private static var output: AudioQueueRef?
    nonisolated(unsafe) private static var generation = 0
    /// Longer than a slow resolve; a start that hasn't played by then lets the output go idle again.
    private static let limit: TimeInterval = 6
    /// The player's own queue has started by the time it reports playing; this much later is safely after.
    private static let overlap: TimeInterval = 0.5

    static func begin() {
        queue.async {
            generation += 1
            let current = generation
            if output == nil { output = start() }
            queue.asyncAfter(deadline: .now() + limit) { if generation == current { stop() } }
        }
    }

    /// The video plays: its own audio queue holds the output now.
    static func end() {
        queue.async {
            let current = generation
            queue.asyncAfter(deadline: .now() + overlap) { if generation == current { stop() } }
        }
    }

    private static func start() -> AudioQueueRef? {
        var format = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                                 mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                                 mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
                                                 mBitsPerChannel: 16, mReserved: 0)
        var created: AudioQueueRef?
        let status = AudioQueueNewOutputWithDispatchQueue(&created, &format, 0, callbacks) { queue, buffer in
            // Silence, again, for as long as it runs.
            memset(buffer.pointee.mAudioData, 0, Int(buffer.pointee.mAudioDataBytesCapacity))
            buffer.pointee.mAudioDataByteSize = buffer.pointee.mAudioDataBytesCapacity
            AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        }
        guard status == noErr, let created else { return nil }
        AudioQueueSetParameter(created, kAudioQueueParam_Volume, 0)
        for _ in 0..<3 {
            var buffer: AudioQueueBufferRef?
            // 20 ms each.
            guard AudioQueueAllocateBuffer(created, 3_840, &buffer) == noErr, let buffer else { continue }
            memset(buffer.pointee.mAudioData, 0, Int(buffer.pointee.mAudioDataBytesCapacity))
            buffer.pointee.mAudioDataByteSize = buffer.pointee.mAudioDataBytesCapacity
            AudioQueueEnqueueBuffer(created, buffer, 0, nil)
        }
        // Blocks this queue until the output is running: the wait this exists to take off the player's path.
        guard AudioQueueStart(created, nil) == noErr else { AudioQueueDispose(created, true); return nil }
        return created
    }

    private static func stop() {
        guard let running = output else { return }
        output = nil
        AudioQueueStop(running, true)
        AudioQueueDispose(running, true)
    }
}
