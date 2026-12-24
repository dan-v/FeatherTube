/// What a progress line says about a point on it, in words: the time there (live, how far behind the edge), how far a two-finger
/// swipe has moved, and the chapter or sponsor segment there. The transport's hover preview and the Floating Player's label say
/// the same things (the mini picture's preview says the time).
public enum ScrubLabel {
    /// "12:04"; live, "−2:05 behind live", or "LIVE" at the edge.
    public static func time(_ seconds: Double, duration: Double, live: Bool) -> String {
        live ? PlaybackTime.clock(position: seconds, duration: duration, live: true) : PlaybackTime.format(seconds)
    }

    /// "+1:05" or "−0:30": how far from where a swipe started.
    public static func offset(_ seconds: Double, from start: Double) -> String {
        let moved = (seconds - start).rounded()
        return (moved < 0 ? "−" : "+") + PlaybackTime.format(abs(moved))
    }

    /// A sponsor segment's name as a heading: "Sponsor", and " · skips" while it will be skipped.
    public static func sponsor(_ label: String, skips: Bool) -> String {
        label.prefix(1).uppercased() + label.dropFirst() + (skips ? " · skips" : "")
    }

    /// One line: "12:04  +1:05 · Chapter". Inside a sponsor segment its name stands in for the chapter.
    public static func text(seconds: Double, duration: Double, live: Bool, from start: Double? = nil, chapter: String? = nil, sponsor: String? = nil) -> String {
        let at = [time(seconds, duration: duration, live: live), start.map { offset(seconds, from: $0) }].compactMap { $0 }.joined(separator: "  ")
        return [at, sponsor ?? chapter].compactMap { $0 }.joined(separator: " · ")
    }
}
