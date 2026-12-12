import Testing
@testable import OffloadCore

@Test func storageHighlightsUseScannedSizesAndRetainEmptyFiles() {
    let summary = StorageHighlights(categories: ["Audio": 400, "Video": 600, "Documents": 0])
    #expect(summary.largest?.name == "Video")
    #expect(summary.categories.map(\.name) == ["Video", "Audio", "Documents"])
    #expect(summary.categories.map(\.share) == [0.6, 0.4, 0])
}

@Test func storageHighlightsTieDoesNotRecommendAnArbitraryCategory() {
    let summary = StorageHighlights(categories: ["Video": 500, "Audio": 500])
    #expect(summary.largest == nil)
    #expect(summary.categories.map(\.name) == ["Audio", "Video"])
    #expect(StorageHighlights(categories: ["Audio": 4]).largest?.share == 1)
}

@Test func storageHighlightsEmptyAndZeroByteScansDoNotInventShares() {
    #expect(StorageHighlights(categories: [:]).largest == nil)
    let zero = StorageHighlights(categories: ["Documents": 0])
    #expect(zero.largest == nil)
    #expect(zero.categories.first?.share == 0)
    #expect(zero.category(atByteOffset: 0) == nil)
}

@Test func storageChartMatchesRenderedOrderAndExactBoundaries() {
    let summary = StorageHighlights(categories: ["Documents": 0, "Audio": 200, "Video": 600, "Images": 200])
    #expect(summary.category(atByteOffset: 0)?.name == "Video")
    #expect(summary.category(atByteOffset: 599.99)?.name == "Video")
    #expect(summary.category(atByteOffset: 600)?.name == "Audio")
    #expect(summary.category(atByteOffset: 800)?.name == "Images")
    #expect(summary.category(atByteOffset: 999.99)?.name == "Images")
    for invalid: Double in [-1, 1000, 1050, .nan, .infinity] {
        #expect(summary.category(atByteOffset: invalid) == nil)
    }
}

@Test func storageChartPreservesTiedAndVeryLargeCategories() {
    let size = Int64.max / 2
    let summary = StorageHighlights(categories: ["Video": size, "Audio": size])
    #expect(summary.largest == nil)
    #expect(summary.category(atByteOffset: 0)?.name == "Audio")
    #expect(summary.category(atByteOffset: Double(size))?.name == "Video")
    #expect(summary.category(atByteOffset: Double(Int64.max)) == nil)
}