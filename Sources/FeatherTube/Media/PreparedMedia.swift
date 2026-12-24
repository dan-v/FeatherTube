import AVFoundation

struct PreparedMedia {
    let item: AVPlayerItem
    let resources: ManifestServer.Served?
    let path: String
    var variantCount: Int = 1
}
