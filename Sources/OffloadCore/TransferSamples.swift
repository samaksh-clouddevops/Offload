import Foundation

/// Only the running phase owns a sample window. A pause or retry starts a new one.
public struct TransferSamples: Sendable {
    private var window: [(offset: Int64, time: TimeInterval)] = []
    public init() {}

    public mutating func record(_ offset: Int64, at time: TimeInterval) {
        if let last = window.last, offset < last.offset || time <= last.time || time - last.time > 4 {
            window.removeAll()
        }
        window.append((offset, time))
        if window.count > 6 { window.removeFirst() }
    }

    public var speed: Double? {
        guard window.count >= 4, let first = window.first, let last = window.last, last.time - first.time >= 2 else { return nil }
        let mean = Double(last.offset - first.offset) / (last.time - first.time)
        guard mean >= 1, mean < Double(Int64.max) else { return nil }
        for (a, b) in zip(window, window.dropFirst()) {
            let rate = Double(b.offset - a.offset) / (b.time - a.time)
            if rate < mean / 3 || rate > mean * 3 { return nil }
        }
        return mean
    }
}