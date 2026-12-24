import CoreGraphics
import Observation

/// What coming back to a page needs: where it was scrolled, the card the arrow keys were on, and what was typed or opened there. One for
/// each page, and for each of a channel's tabs and orders, which are lists of their own. Kept for this session.
@MainActor @Observable
final class PageMemory {
    struct Ring: Equatable { var card: String, index: Int }

    /// The top row of a page of cards; nil at the top.
    @ObservationIgnored var place: ScrollPlace?
    /// How far down a page that isn't one was (Channels, a channel's playlists).
    @ObservationIgnored var offset: CGFloat = 0
    /// The card the arrows go on from, a video or a channel, and where it was in the list, for the one that takes its place.
    @ObservationIgnored var ring: Ring?
    /// The words that narrowed the page (Channels, History).
    @ObservationIgnored var words = ""
    /// The videos of the stacks opened in Latest.
    var opened: Set<String> = []

    func returnToTop() { place = nil; offset = 0 }
}
