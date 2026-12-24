import Foundation

public struct PersonalState: Codable, Sendable {
    public var hiddenChannels: [Channel] = []
    public init() {}
    /// Keys left by features since removed are ignored, so older files and backups still load.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hiddenChannels = try container.decode([Lenient<Channel>].self, forKey: .hiddenChannels).compactMap(\.value)
    }
    public mutating func validate() {
        func valid(_ channel: Channel) -> Bool { Channel.isValidID(channel.id) }
        var hiddenIDs = Set<String>()
        hiddenChannels = Array(hiddenChannels.filter { valid($0) && hiddenIDs.insert($0.id).inserted }.prefix(2000))
    }
    func merged(with other: Self) -> Self {
        var merged = self
        merged.merge(other)
        return merged
    }
    public mutating func merge(_ other: Self) {
        hiddenChannels += other.hiddenChannels
        validate()
    }
}
