extension String {
    /// The first occurrence of `needle` at or after `from`, found with a plain scan.
    ///
    /// `String.range(of:)` belongs to Foundation, which MouseCore does not import.
    public func range(of needle: String, atOrAfter from: Index? = nil) -> Range<Index>? {
        let start = from ?? startIndex
        guard !needle.isEmpty, start <= endIndex else { return nil }
        let wanted = Array(needle)
        var position = start
        while position <= endIndex {
            var cursor = position
            var matched = true
            for expected in wanted {
                guard cursor < endIndex, self[cursor] == expected else {
                    matched = false
                    break
                }
                cursor = index(after: cursor)
            }
            if matched { return position..<cursor }
            guard position < endIndex else { return nil }
            position = index(after: position)
        }
        return nil
    }

    /// The pieces around every occurrence of `separator`, empty pieces included.
    public func splitting(on separator: String) -> [String] {
        guard !separator.isEmpty else { return [self] }
        var pieces: [String] = []
        var start = startIndex
        var cursor = start
        while let found = range(of: separator, atOrAfter: cursor) {
            pieces.append(String(self[start..<found.lowerBound]))
            start = found.upperBound
            cursor = start
        }
        pieces.append(String(self[start...]))
        return pieces
    }
}
