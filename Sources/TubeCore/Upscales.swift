import Foundation

/// YouTube also serves AI-upscaled ("Super Resolution") copies of old, small videos, marked `sr=1`. One is worth having only for
/// a size the original doesn't come in: at the same size it's a guess where the real picture exists, yet it can be the only AV1.
public enum Upscales {
    /// `formats` without the copies an original makes pointless: all of them when one is as large as `wanted`, else those no
    /// larger than the largest original. `size` is the smaller side; one that can't be played counts for nothing, so leave it out.
    public static func dropped<Format>(from formats: [Format], wanted: Int, size: (Format) -> Int, upscaled: (Format) -> Bool) -> [Format] {
        let original = formats.filter { !upscaled($0) }.map(size).max() ?? 0
        return formats.filter { !upscaled($0) || original < wanted && size($0) > original }
    }
}
