import Foundation
import Testing
@testable import OffloadCore

@Test func backgroundRetriesRequireConnectivityAndStopAfterThreeDelays() throws {
    var now = Date(timeIntervalSince1970: 1_000)
    var previous: UploadRetry?
    for delay in [30.0, 120, 600] {
        let next = try #require(UploadRetry(error: URLError(.networkConnectionLost), previous: previous, now: now))
        #expect(next.earliest == now.addingTimeInterval(delay))
        #expect(!next.ready(at: now, online: true, enabled: true))
        now = next.earliest
        #expect(!next.ready(at: now, online: nil, enabled: true))
        #expect(!next.ready(at: now, online: false, enabled: true))
        #expect(!next.ready(at: now, online: true, enabled: false))
        #expect(next.ready(at: now, online: true, enabled: true))
        previous = try PropertyListDecoder().decode(UploadRetry.self, from: PropertyListEncoder().encode(next))
    }
    #expect(UploadRetry(error: URLError(.timedOut), previous: previous) == nil)
}

@Test func backgroundRetryRejectsCancellationAndPermanentErrors() {
    for code in [URLError.Code.cancelled, .userAuthenticationRequired, .fileDoesNotExist, .badServerResponse] {
        #expect(UploadRetry(error: URLError(code), previous: nil) == nil)
    }
    #expect(UploadRetry(error: CancellationError(), previous: nil) == nil)
    #expect(UploadRetry(error: CocoaError(.fileReadNoPermission), previous: nil) == nil)
    #expect(UploadRetry(error: URLError(.notConnectedToInternet), previous: nil) != nil)
}

@Test func backgroundChangesCoalesceByScheduleAndForgetRemovedScopes() {
    let start = Date(timeIntervalSince1970: 1_000), a = UUID(), b = UUID(), removed = UUID()
    var changes = FolderChanges()
    changes.observe(a, at: start)
    changes.observe(b, at: start)
    changes.observe(removed, at: start)
    changes.observe(a, at: start.addingTimeInterval(25))
    changes.retain([a, b])
    #expect(changes.ready(at: start.addingTimeInterval(29)).isEmpty)
    #expect(changes.ready(at: start.addingTimeInterval(30)) == [b])
    changes.consume([b])
    #expect(changes.ready(at: start.addingTimeInterval(55)) == [a])
    changes.retain([])
    #expect(changes.ready(at: .distantFuture).isEmpty)
}