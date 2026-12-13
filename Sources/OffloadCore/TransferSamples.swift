import Foundation

/// Only the running phase owns a sample window. A pause or retry starts a new one.
public struct TransferSamples: Sendable {
    private var window: [(offset: Int64, time: TimeInterval)] = []
    private var latest: (offset: Int64, time: TimeInterval)?
    public init() {}

    /// Throttle observations, not the transfer. A resume probe is a new baseline, not throughput.
    public mutating func acknowledge(_ offset: Int64, at time: TimeInterval, reset: Bool = false) {
        if reset || latest.map({ offset < $0.offset || time < $0.time || time - $0.time > 4 }) == true {
            self = Self()
        }
        guard latest?.offset != offset else { return }
        latest = (offset, time)
        if let last = window.last, time - last.time < 0.65 { return }
        record(offset, at: time)
    }

    public func current(at time: TimeInterval) -> Double? {
        guard let latest, (0...4).contains(time - latest.time) else { return nil }
        return speed
    }

    public mutating func record(_ offset: Int64, at time: TimeInterval) {
        guard offset >= 0, time.isFinite else { window.removeAll(); return }
        if let last = window.last, offset < last.offset || time <= last.time || time - last.time > 4 {
            window.removeAll()
        }
        window.append((offset, time))
        if window.count > 6 { window.removeFirst() }
    }

    /// Adjacent observations, including stalls. Do not plot the smoothed ETA estimate.
    public var rates: [Double] {
        zip(window, window.dropFirst()).map { a, b in
            Double(b.offset - a.offset) / (b.time - a.time)
        }
    }

    public var speed: Double? {
        guard window.count >= 4, let first = window.first, let last = window.last, last.time - first.time >= 2 else { return nil }
        let mean = Double(last.offset - first.offset) / (last.time - first.time)
        guard mean >= 1, mean < Double(Int64.max) else { return nil }
        for rate in rates {
            if rate < mean / 3 || rate > mean * 3 { return nil }
        }
        return mean
    }
}