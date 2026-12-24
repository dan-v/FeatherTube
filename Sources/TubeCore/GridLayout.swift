import CoreGraphics

/// Where everything on a feed page sits. Cells and section headers have fixed sizes, so the cells in a strip of the page, the
/// one under the pointer, the pinned header and the arrow keys' next cell are arithmetic over one table of section tops: nothing is
/// measured, and nothing is searched but that table.
public struct GridLayout: Equatable, Sendable {
    public struct Metrics: Equatable, Sendable {
        public var columns: Int
        public var cell: CGSize
        public var columnGap: CGFloat, rowGap: CGFloat
        /// A section header's strip; 0 on a page with one unnamed section.
        public var header: CGFloat
        /// Above the first section (a page's own header sits there) and beside the first column.
        public var top: CGFloat, left: CGFloat

        public init(columns: Int, cell: CGSize, columnGap: CGFloat, rowGap: CGFloat, header: CGFloat = 0, top: CGFloat = 0, left: CGFloat = 0) {
            self.columns = max(1, columns); self.cell = cell; self.columnGap = columnGap; self.rowGap = rowGap
            self.header = header; self.top = top; self.left = left
        }
        var rowPitch: CGFloat { cell.height + rowGap }
        var columnPitch: CGFloat { cell.width + columnGap }
    }

    public typealias Direction = GridKey.Direction

    public let metrics: Metrics
    /// Each section's items, as ranges over the page's flat list. Never empty ranges.
    public let sections: [Range<Int>]
    public let count: Int
    /// The bottom of the last row (without the gap under it).
    public let height: CGFloat
    /// Where each section's header starts.
    private let tops: [CGFloat]

    public init(metrics: Metrics, sectionCounts: [Int]) {
        self.metrics = metrics
        var sections: [Range<Int>] = [], tops: [CGFloat] = [], start = 0, y = metrics.top
        for count in sectionCounts where count > 0 {
            sections.append(start..<start + count); tops.append(y)
            start += count
            y += metrics.header + CGFloat((count + metrics.columns - 1) / metrics.columns) * metrics.rowPitch
        }
        self.sections = sections; self.tops = tops; count = start
        height = sections.isEmpty ? metrics.top : y - metrics.rowGap
    }

    // MARK: Places

    /// The section an item is in, or the last one starting at or above `y`.
    public func section(of item: Int) -> Int { lastIndex(where: { sections[$0].lowerBound <= item }) ?? 0 }
    private func section(at y: CGFloat) -> Int? { lastIndex(where: { tops[$0] <= y }) }

    public func frame(_ item: Int) -> CGRect {
        let section = section(of: item), offset = item - sections[section].lowerBound
        return CGRect(x: metrics.left + CGFloat(offset % metrics.columns) * metrics.columnPitch,
                      y: tops[section] + metrics.header + CGFloat(offset / metrics.columns) * metrics.rowPitch,
                      width: metrics.cell.width, height: metrics.cell.height)
    }

    /// Where a section's header rests when it isn't pinned.
    public func headerTop(_ section: Int) -> CGFloat { tops[section] }

    /// The items whose rows touch this strip of the page, whole rows at a time.
    public func items(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        guard count > 0, bottom > top, bottom > metrics.top, top < height else { return 0..<0 }
        let first = firstItem(atOrBelow: top)
        return first..<max(first, bottom >= height ? count : endItem(above: bottom))
    }

    private func firstItem(atOrBelow y: CGFloat) -> Int {
        guard let section = section(at: y) else { return 0 }
        let range = sections[section], inside = y - tops[section] - metrics.header
        guard inside > 0 else { return range.lowerBound }
        // A row counts until its cells have gone, not the gap under them.
        var row = Int(inside / metrics.rowPitch)
        if inside - CGFloat(row) * metrics.rowPitch >= metrics.cell.height { row += 1 }
        return min(range.upperBound, range.lowerBound + row * metrics.columns)
    }

    private func endItem(above y: CGFloat) -> Int {
        guard let section = section(at: y) else { return 0 }
        let range = sections[section], inside = y - tops[section] - metrics.header
        guard inside > 0 else { return range.lowerBound }
        return min(range.upperBound, range.lowerBound + Int((inside / metrics.rowPitch).rounded(.up)) * metrics.columns)
    }

    /// The item at a point, or nil in a gap, a header or the empty end of a short row.
    public func item(at point: CGPoint) -> Int? {
        guard point.x.isFinite, point.y.isFinite, let section = section(at: point.y) else { return nil }
        let x = point.x - metrics.left, y = point.y - tops[section] - metrics.header
        guard x >= 0, y >= 0 else { return nil }
        let column = Int(x / metrics.columnPitch), row = Int(y / metrics.rowPitch)
        guard column < metrics.columns, x - CGFloat(column) * metrics.columnPitch < metrics.cell.width,
              y - CGFloat(row) * metrics.rowPitch < metrics.cell.height else { return nil }
        let item = sections[section].lowerBound + row * metrics.columns + column
        return sections[section].contains(item) ? item : nil
    }

    // MARK: The pinned header

    /// The header held at the top of the view at this scroll offset, and where it sits on the page: at the offset, or pushed up
    /// by the next section's header as that one arrives. Nil above the first header, or on a page without headers.
    public func pinnedHeader(at offset: CGFloat) -> (section: Int, y: CGFloat)? {
        guard metrics.header > 0, let section = section(at: offset) else { return nil }
        guard section + 1 < tops.count else { return (section, offset) }
        return (section, min(offset, tops[section + 1] - metrics.header))
    }

    // MARK: Moving

    /// Left and right run on through row ends and sections, as reading does. Up and down keep the column, clamped to a shorter
    /// row, and stop at the edges. With nothing selected, or a selection that has gone, any key starts at the first item.
    public func move(_ direction: Direction, from item: Int?) -> Int? {
        guard count > 0 else { return nil }
        guard let item, item >= 0, item < count else { return 0 }
        let section = section(of: item), range = sections[section], offset = item - range.lowerBound
        let column = offset % metrics.columns, rowStart = item - column
        switch direction {
        case .left: return max(0, item - 1)
        case .right: return min(count - 1, item + 1)
        case .up:
            if rowStart > range.lowerBound { return item - metrics.columns }
            guard section > 0 else { return item }
            let above = sections[section - 1], last = above.lowerBound + (above.count - 1) / metrics.columns * metrics.columns
            return min(last + column, above.upperBound - 1)
        case .down:
            let next = rowStart + metrics.columns
            if next < range.upperBound { return min(next + column, range.upperBound - 1) }
            guard section + 1 < sections.count else { return item }
            return min(sections[section + 1].lowerBound + column, sections[section + 1].upperBound - 1)
        }
    }

    /// The same on a page you may have scrolled since: an item that's out of view isn't where you are, so any key starts from what is.
    public func move(_ direction: Direction, from item: Int?, in view: ClosedRange<CGFloat>) -> Int? {
        guard let item, shows(item, in: view) else { return start(at: view.lowerBound) }
        return move(direction, from: item)
    }

    /// Whether any of an item is in this part of the page, clear of the pinned header.
    public func shows(_ item: Int, in view: ClosedRange<CGFloat>) -> Bool {
        guard item >= 0, item < count else { return false }
        let frame = frame(item)
        return frame.maxY > view.lowerBound + metrics.header && frame.minY < view.upperBound
    }

    /// The first item of the first whole row: the page's first item at its top, and its last row's below that.
    public func start(at top: CGFloat) -> Int? {
        guard let last = sections.last else { return nil }
        let top = top + metrics.header
        guard let first = items(from: top, to: height).first else { return last.lowerBound + (last.count - 1) / metrics.columns * metrics.columns }
        return frame(first).minY < top ? move(.down, from: first) : first
    }

    /// The least scroll that brings an item wholly into view (clear of the pinned header), or nil when it already is.
    public func offset(revealing item: Int, in view: ClosedRange<CGFloat>, margin: CGFloat = 0) -> CGFloat? {
        guard item >= 0, item < count else { return nil }
        let frame = frame(item), top = frame.minY - metrics.header - margin, bottom = frame.maxY + margin
        if top < view.lowerBound { return max(0, top) }
        guard bottom > view.upperBound else { return nil }
        return bottom - (view.upperBound - view.lowerBound)
    }

    private func lastIndex(where fits: (Int) -> Bool) -> Int? {
        var low = 0, high = tops.count
        while low < high { let middle = (low + high) / 2; if fits(middle) { low = middle + 1 } else { high = middle } }
        return low == 0 ? nil : low - 1
    }
}
