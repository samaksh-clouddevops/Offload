import Foundation
import Testing
@testable import OffloadCore

private func observation(_ index: Int, _ size: Int64, location: String = "disk:folder", skipped: Int = 0) throws -> ScanHistory {
    let file = Entry(url: URL(fileURLWithPath: "/Track.wav"), size: size, allocated: 4096,
                     modified: nil, created: nil, accessed: nil, category: "Audio", type: "", project: nil, identity: "a")
    let snapshot = Snapshot(entries: [file], skipped: skipped, date: Date(timeIntervalSinceReferenceDate: Double(index)))
    return try ScanHistory(location: location, snapshot: snapshot)
}

@Test func scanHistoryKeepsLatestThirtyAndRejectsOtherLocations() throws {
    var history = try observation(0, 0)
    #expect(history.change == nil)
    for index in 1...40 {
        var next = try observation(index, Int64(index))
        next.prepend(history)
        history = next
    }
    #expect(history.points.map(\.bytes) == Array(Int64(11)...40))
    #expect(history.change == 1)
    let data = try JSONEncoder().encode(history)
    let restored = try JSONDecoder().decode(ScanHistory.self, from: data)
    var repeated = try observation(40, 0)
    repeated.prepend(restored)
    #expect(repeated.points.count == 30)
    #expect(repeated.change == -39)
    for location in ["disk:other-folder", "other-disk:folder"] {
        var fresh = try observation(41, 80, location: location)
        fresh.prepend(restored)
        #expect(fresh.points.count == 1 && fresh.change == nil)
    }
}

@Test func scanHistoryWithSkipsDoesNotSuggestSizeChanges() throws {
    var partial = try observation(2, 40, skipped: 1)
    partial.prepend(try observation(1, 100))
    #expect(partial.points.count == 2 && partial.change == nil)
    var next = try observation(3, 100)
    next.prepend(partial)
    #expect(next.change == nil)
    var complete = try observation(4, 100)
    complete.prepend(next)
    #expect(complete.change == 0)
}

@Test func scanHistoryReadsLegacySnapshotsWithoutInventingObservations() throws {
    let legacy = Data(#"{"entries":[],"skipped":2,"date":0}"#.utf8)
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: legacy)
    #expect(snapshot.skipped == 2 && snapshot.history == nil)
}

@Test func folderMapPreservesIndicesAreasAndBounds() {
    let sizes: [Int64] = [60, 0, 20, 15, 5]
    for size in [CGSize(width: 500, height: 200), CGSize(width: 200, height: 500)] {
        let tiles = FolderMap.tiles(sizes: sizes, in: size)
        #expect(tiles.map(\.id) == [0, 2, 3, 4])
        for tile in tiles {
            let area = tile.frame.width * tile.frame.height
            #expect(abs(area - CGFloat(sizes[tile.id]) * 1000) < 0.001)
            #expect(CGRect(origin: .zero, size: size).contains(tile.frame))
            for other in tiles where other.id != tile.id {
                let common = tile.frame.intersection(other.frame)
                #expect(common.isEmpty)
            }
        }
    }
    #expect(FolderMap.tiles(sizes: sizes, in: .zero).isEmpty)
    #expect(FolderMap.tiles(sizes: [0, 0], in: CGSize(width: 100, height: 80)).isEmpty)
}

@Test func transferTrendShowsStallsButResetsAfterGapsAndRestarts() {
    var samples = TransferSamples()
    for i in 0...8 { samples.record(Int64(i * 100), at: Double(i)) }
    #expect(samples.rates == [100, 100, 100, 100, 100])
    #expect(samples.speed == 100)
    samples.record(800, at: 9)
    #expect(samples.rates.last == 0 && samples.speed == nil)
    samples.record(900, at: 15)
    #expect(samples.rates.isEmpty)
    samples.record(1000, at: 17)
    #expect(samples.rates == [50])
    samples.record(0, at: 18)
    #expect(samples.rates.isEmpty)
    samples.record(10, at: 19)
    samples.record(20, at: .nan)
    #expect(samples.rates.isEmpty)
}