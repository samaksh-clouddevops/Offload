import Foundation

/// Only the latest snapshot retains individual files. Older points are aggregates.
public struct ScanHistory: Codable, Sendable {
    public struct Point: Codable, Sendable, Identifiable {
        public var id: Date { date }
        public let date: Date
        public let bytes: Int64
        public let files: Int
        public let skipped: Int
    }

    let location: String
    public private(set) var points: [Point]

    init(location: String, snapshot: Snapshot) throws {
        let observed = try ScanCoverage(legacy: snapshot)
        self.location = location
        points = [Point(date: snapshot.date, bytes: observed.indexedBytes,
                        files: observed.indexedFiles, skipped: observed.skippedLocations)]
    }

    mutating func prepend(_ previous: ScanHistory?) {
        guard let previous, previous.location == location, let current = points.last else { return }
        points = previous.points.filter { $0.date < current.date }.suffix(29) + [current]
    }

    public var change: Int64? {
        guard let latest = points.last, let before = points.dropLast().last,
              latest.skipped == 0, before.skipped == 0, latest.bytes >= 0, before.bytes >= 0 else { return nil }
        return latest.bytes - before.bytes
    }
}