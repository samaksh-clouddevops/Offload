import Testing
@testable import OffloadCore

private let mib = 1_048_576

@Test func uploadChunksBoundFastTransfersAndSendTheExactTail() {
    var policy = UploadChunks()
    var remaining = 1_024 * mib + 17
    var lengths = [Int]()
    while remaining > 0 {
        let length = policy.length(remaining: remaining)
        lengths.append(length)
        remaining -= length
        policy.acknowledge(bytes: length, seconds: 0.5)
    }
    #expect(lengths.prefix(3) == [8 * mib, 16 * mib, 32 * mib])
    #expect(lengths.count == 34)
    #expect(lengths.max() == 32 * mib)
    #expect(lengths.last == 8 * mib + 17)
    #expect(lengths.dropLast().allSatisfy { $0.isMultiple(of: 256 * 1024) })
    #expect(policy.length(remaining: 0) == 0)
}

@Test func uploadChunksIgnorePartialAcknowledgementsAndBackOffOnFailures() {
    var policy = UploadChunks()
    policy.acknowledge(bytes: mib, seconds: 0.1)
    policy.acknowledge(bytes: 8 * mib, seconds: 0)
    policy.acknowledge(bytes: 8 * mib, seconds: 1.5)
    #expect(policy.limit == 8 * mib)
    policy.acknowledge(bytes: 8 * mib, seconds: 0.4)
    #expect(policy.limit == 16 * mib)
    policy.acknowledge(bytes: 16 * mib, seconds: 4.1)
    #expect(policy.limit == 8 * mib)
    for _ in 0..<5 { policy.backOff() }
    #expect(policy.limit == mib)
    policy.acknowledge(bytes: mib, seconds: 0.5)
    #expect(policy.limit == 2 * mib)
    #expect(UploadChunks().limit == 8 * mib)
}

@Test func uploadChunksDoNotAddRequestsOnSlowHealthyConnections() {
    var policy = UploadChunks()
    for _ in 0..<128 {
        policy.acknowledge(bytes: policy.limit, seconds: 8.08)
        #expect(policy.limit == 8 * mib)
    }
}