import Foundation

/// One in-flight PUT per file. Only full, acknowledged chunks are timing samples.
struct UploadChunks: Sendable {
    private static let mib = 1_048_576
    private static let initial = 8 * mib
    private(set) var limit = initial

    func length(remaining: Int) -> Int { min(limit, remaining) }

    mutating func acknowledge(bytes: Int, seconds: TimeInterval) {
        guard bytes == limit, seconds.isFinite, seconds > 0 else { return }
        // Grow on fast links but don't penalize slow, healthy ones with more requests.
        // Powers of two in MiB keep non-final requests aligned to Drive's 256 KiB unit.
        if seconds < 0.8 {
            limit = min(32 * Self.mib, limit * 2)
        } else if seconds > 3 && limit > Self.initial {
            backOff()
        }
    }

    mutating func backOff() {
        limit = max(Self.mib, limit / 2)
    }
}