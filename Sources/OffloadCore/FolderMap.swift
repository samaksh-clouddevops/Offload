import Foundation

/// A small binary treemap. Indices refer to the supplied size order, including zero rows.
public enum FolderMap {
    public struct Tile: Identifiable, Sendable {
        public let id: Int
        public let frame: CGRect
    }

    public static func tiles(sizes: [Int64], in size: CGSize) -> [Tile] {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return [] }
        let indices = sizes.indices.filter { sizes[$0] > 0 }
        var result = [Tile]()
        func split(_ ids: ArraySlice<Int>, _ rect: CGRect) {
            guard let first = ids.first else { return }
            if ids.count == 1 { result.append(Tile(id: first, frame: rect)); return }
            let total = ids.reduce(0.0) { $0 + Double(sizes[$1]) }
            var weight = Double(sizes[first])
            var pivot = ids.startIndex + 1
            while pivot < ids.endIndex - 1 {
                let next = weight + Double(sizes[ids[pivot]])
                guard abs(next - total / 2) < abs(weight - total / 2) else { break }
                weight = next; pivot += 1
            }
            let wide = rect.width >= rect.height
            let length = (wide ? rect.width : rect.height) * CGFloat(weight / total)
            let parts = rect.divided(atDistance: length, from: wide ? .minXEdge : .minYEdge)
            split(ids[..<pivot], parts.slice)
            split(ids[pivot...], parts.remainder)
        }
        split(indices[...], CGRect(origin: .zero, size: size))
        return result
    }
}