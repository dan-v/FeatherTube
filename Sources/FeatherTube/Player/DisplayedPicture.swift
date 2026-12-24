import AVFoundation
import CoreImage
import IOSurface

extension AVPlayerLayer {
    /// The picture on screen now, in the memory it was decoded to: another layer can show it without a copy. Nil before the
    /// first frame.
    var displayedSurface: IOSurface? { displayedReadOnlyPixelBuffer()?.surface }
}

extension CVReadOnlyPixelBuffer {
    var surface: IOSurface? { withUnsafeBuffer { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() as IOSurface? } }
    var picture: CIImage { withUnsafeBuffer { CIImage(cvPixelBuffer: $0) } }
}

extension AVPlayerItem {
    /// The latest errors AVFoundation noted for this item: what went wrong is often only here. Reading it can block, so never
    /// from the main thread's own turn.
    var recentErrors: [AVPlayerItemErrorLogEvent] { get async { await errorLog?.events.suffix(4) ?? [] } }
}
