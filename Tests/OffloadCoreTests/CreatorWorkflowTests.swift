import Foundation
import Testing
@testable import OffloadCore

@Test func creatorRateIgnoresResumeOffsetsAndExpiresAfterStalls() {
    var samples = TransferSamples()
    for second in 0...4 {
        samples.acknowledge(Int64(second * 100), at: Double(second))
        samples.acknowledge(Int64(second * 100 + 10), at: Double(second) + 0.1)
    }
    #expect(samples.current(at: 4.2) == 100)
    samples.acknowledge(410, at: 7)
    #expect(samples.current(at: 8.2) == nil)
    samples.acknowledge(1_000_000, at: 9, reset: true)
    #expect(samples.rates.isEmpty && samples.current(at: 9) == nil)
    for i in 1...3 { samples.acknowledge(1_000_000 + Int64(i * 200), at: Double(9 + i)) }
    #expect(samples.current(at: 12) == 200)
    samples.acknowledge(1, at: 12.1)
    #expect(samples.rates.isEmpty && samples.current(at: 12.1) == nil)
}

@Test func creatorConditionsWaitWhenRequiredSignalsAreUnknown() throws {
    let conditions = ProjectConditions(waitOnBattery: true, waitOnExpensiveNetwork: true)
    let data = try PropertyListEncoder().encode(conditions)
    let saved = try PropertyListDecoder().decode(ProjectConditions.self, from: data)
    #expect(saved.waitingReason(battery: nil, expensive: false) != nil)
    #expect(saved.waitingReason(battery: false, expensive: nil) != nil)
    #expect(saved.waitingReason(battery: true, expensive: false) != nil)
    #expect(saved.waitingReason(battery: false, expensive: true) != nil)
    #expect(saved.waitingReason(battery: false, expensive: false) == nil)
    #expect(ProjectConditions().waitingReason(battery: nil, expensive: nil) == nil)
}