import Foundation

public struct RestoreSpace: Sendable {
    public enum Location: Sendable { case destination, temporary, combined }
    public let location: Location
    public let required: Int64
    public let available: Int64?
    public var shortfall: Int64? { available.map { max(0, required - $0) } }
}

struct RestoreVolumes: Sendable {
    let destination: Int64?
    let temporary: Int64?
    let shared: Bool

    // Drive.download copies one temporary file at a time. The final rename is on the
    // destination volume, so a second full tree is not required. Overhead is an estimate.
    func budget(for members: [Member]) throws -> [RestoreSpace] {
        func add(_ a: Int64, _ b: Int64) throws -> Int64 {
            let (value, overflow) = a.addingReportingOverflow(b)
            try require(b >= 0 && !overflow, "This backup is too large to estimate safely.")
            return value
        }
        var staged: Int64 = 4096
        var largest: Int64 = 0
        for member in members {
            try Task.checkCancellation()
            staged = try add(add(staged, member.size), 4096)
            if member.digest != nil { largest = max(largest, try add(member.size, 4096)) }
        }
        let free = destination.flatMap { $0 >= 0 ? $0 : nil }
        let scratch = temporary.flatMap { $0 >= 0 ? $0 : nil }
        if shared && largest > 0 {
            return [RestoreSpace(location: .combined, required: try add(staged, largest),
                                 available: [free, scratch].compactMap { $0 }.min())]
        }
        var checks = [RestoreSpace(location: .destination, required: staged, available: free)]
        if largest > 0 { checks.append(RestoreSpace(location: .temporary, required: largest, available: scratch)) }
        return checks
    }
}

public enum RestoreMode: Equatable, Sendable {
    case saveLocally
    case saveAs(String)

    func name(for original: String) throws -> String {
        let name: String
        switch self {
        case .saveLocally: name = original
        case .saveAs(let chosen): name = chosen
        }
        try require(!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name != "." && name != ".."
                    && !name.utf8.contains(UInt8(ascii: "/")) && !name.utf8.contains(0) && name.utf8.count <= 255,
                    "Choose a single valid file or folder name, not a path.")
        return name
    }

    static func copyName(_ name: String, isFolder: Bool, number: Int) throws -> String {
        let ext = isFolder ? "" : (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        let suffix = number == 1 ? " (Drive Copy)" : " (Drive Copy \(number))"
        let ending = suffix + (ext.isEmpty ? "" : "." + ext)
        var prefix = stem[...]
        while !prefix.isEmpty && prefix.utf8.count + ending.utf8.count > 255 { prefix.removeLast() }
        try require(!prefix.isEmpty, "Choose a shorter name to keep both copies.")
        return String(prefix) + ending
    }
}
