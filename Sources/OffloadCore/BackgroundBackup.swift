import Foundation

/// Only a known network interruption is eligible. Never infer permission from
/// a failed, paused or interrupted journal record or from its display text.
public struct UploadRetry: Codable, Equatable, Sendable {
    public let attempt: Int
    public let earliest: Date

    public init?(error: Error, previous: Self?, now: Date = Date()) {
        guard let failure = error as? URLError,
              [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
               .cannotFindHost, .dnsLookupFailed].contains(failure.code) else { return nil }
        let delays: [TimeInterval] = [30, 120, 600]
        let index = previous?.attempt ?? 0
        guard delays.indices.contains(index) else { return nil }
        attempt = index + 1
        earliest = now.addingTimeInterval(delays[index])
    }

    public func ready(at now: Date, online: Bool?, enabled: Bool) -> Bool {
        enabled && online == true && now >= earliest && (1...3).contains(attempt)
    }
}

/// Events are hints, never upload instructions. Coalesce each enrolled root
/// independently and let the normal schedule check validate its full inventory.
public struct FolderChanges: Sendable {
    private var deadlines = [UUID: Date]()
    public init() {}

    public mutating func observe(_ id: UUID, at now: Date = Date()) {
        deadlines[id] = now.addingTimeInterval(30)
    }

    public mutating func retain(_ enabled: Set<UUID>) {
        deadlines = deadlines.filter { enabled.contains($0.key) }
    }

    public func ready(at now: Date) -> Set<UUID> {
        Set(deadlines.compactMap { $0.value <= now ? $0.key : nil })
    }

    public mutating func consume(_ ids: Set<UUID>) {
        for id in ids { deadlines[id] = nil }
    }
}