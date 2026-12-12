/// Derived only from indexed categories, never from disk capacity or estimated savings.
public struct StorageHighlights: Sendable {
    public struct Category: Identifiable, Sendable {
        public let name: String
        public let bytes: Int64
        public let share: Double
        public var id: String { name }
    }

    public let categories: [Category]

    /// If two categories tie, open all files in size order instead of favoring one.
    public var largest: Category? {
        guard let first = categories.first, first.bytes > 0,
              categories.count == 1 || categories[1].bytes < first.bytes else { return nil }
        return first
    }

    /// Swift Charts returns a position in the cumulative byte domain, not degrees.
    /// Match the marks' Double values and half-open ranges, skipping zero-width slices.
    public func category(atByteOffset offset: Double) -> Category? {
        guard offset.isFinite, offset >= 0 else { return nil }
        var end = 0.0
        for item in categories where item.bytes > 0 {
            end += Double(item.bytes)
            if offset < end { return item }
        }
        return nil
    }

    public init(categories sizes: [String: Int64]) {
        let total = sizes.values.reduce(0.0) { $0 + Double($1) }
        categories = sizes.map { name, bytes in
            Category(name: name, bytes: bytes, share: total > 0 ? Double(bytes) / total : 0)
        }.sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
    }
}