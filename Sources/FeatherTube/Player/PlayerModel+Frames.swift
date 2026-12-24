import AVFoundation
import AppKit
import TubeCore

/// The picture on screen as an image, for Copy Frame and Save Frame.
extension PlayerModel {
    /// The picture on screen now, whatever shows it; with none showing it (the window hidden, sound only), from the playing item,
    /// waiting at most half a second for its next frame. Nil with no picture at all.
    func currentFrame() async -> CGImage? {
        guard let item = player.currentItem, !audioOnlyInstalled else { return nil }
        if let pixels = surfaces.host?.framePixels() { return Self.image(pixels) }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: .init(pixelFormatTypes: [.init(rawValue: kCVPixelFormatType_32BGRA)]))
        item.add(output)
        defer { item.remove(output) }
        for _ in 0..<10 {
            let time = item.currentTime()
            if output.hasNewPixelBuffer(forItemTime: time), let pixels = output.pixelBufferAndDisplayTime(forItemTime: time).pixelBuffer { return Self.image(pixels) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    private static func image(_ pixels: CVReadOnlyPixelBuffer) -> CGImage? {
        let picture = pixels.picture
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(picture, from: picture.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// ⇧⌘C: the frame on the clipboard, as PNG and as an image any app takes.
    func copyFrame() {
        Task { @MainActor in
            guard let frame = await currentFrame(), let png = NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]) else {
                flash("camera", "No picture to copy"); return
            }
            let board = NSPasteboard.general
            board.clearContents()
            board.writeObjects([NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))])
            board.setData(png, forType: .png)
            flash("camera", "Frame copied")
        }
    }

    /// ⇧⌘S: the frame as a PNG in Downloads, named for the video and the moment.
    func saveFrame() {
        let seconds = seekTarget ?? player.currentTime().seconds, name = title
        Task { @MainActor in
            guard let frame = await currentFrame(), let png = NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]),
                  let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
                flash("camera", "No picture to save"); return
            }
            let base = FrameFile.name(title: name, seconds: seconds)
            var url = downloads.appendingPathComponent(base + ".png"), copy = 2
            while FileManager.default.fileExists(atPath: url.path) { url = downloads.appendingPathComponent("\(base) \(copy).png"); copy += 1 }
            do { try png.write(to: url, options: .withoutOverwriting); flash("camera", "Saved to Downloads") }
            catch { flash("exclamationmark.triangle", "Couldn’t save the frame") }
        }
    }
}
