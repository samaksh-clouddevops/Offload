import Foundation

/// Filename evidence only. Preserve the exact project and parent even on case-sensitive volumes.
public struct RevisionFamily: Identifiable, Sendable {
    public let members: [Entry]
    public let folder: URL
    public let stem: String
    public let bytes: Int64?
    public var id: String { members[0].id }

    private struct Boundary: Hashable {
        let project, parent, suffix, stem: String
    }

    // FL Studio timestamp saves (2025-09-01 14-03-07), or explicit v/rev labels.
    // A bare number, a date without a time, and arbitrary words are not revision markers.
    private static let suffix = try! NSRegularExpression(pattern:
        #"[ _-]+(?:v(?:ersion)?[ _-]?[0-9]{1,4}|rev[ _-]?[0-9]{1,4}|\(?([12][0-9]{3})-([0-9]{2})-([0-9]{2})[ _]([0-9]{2})[-.]([0-9]{2})[-.]([0-9]{2})\)?)$"#)

    static func normalize(_ input: String) -> String {
        let name = input.precomposedStringWithCanonicalMapping.lowercased()
        guard let match = suffix.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let range = Range(match.range, in: name), range.lowerBound != name.startIndex else { return name }
        if match.range(at: 1).location != NSNotFound {
            let parts = (1...6).compactMap { i in Range(match.range(at: i), in: name).flatMap { Int(name[$0]) } }
            guard parts.count == 6, name[range].contains("(") == name.hasSuffix(")"),
                  DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(secondsFromGMT: 0),
                                 year: parts[0], month: parts[1], day: parts[2], hour: parts[3],
                                 minute: parts[4], second: parts[5]).isValidDate else { return name }
        }
        return String(name[..<range.lowerBound])
    }

    public static func groups(_ entries: [Entry], under root: URL) throws -> [Self] {
        try Task.checkCancellation()
        var groups = [Boundary: [Entry]](), seen = Set<String>()
        let scope = root.standardizedFileURL.pathComponents
        for file in entries {
            try Task.checkCancellation()
            let ext = file.url.pathExtension.lowercased()
            guard ["flp", "als", "logicx"].contains(ext), let project = file.project,
                  root.isFileURL, file.url.isFileURL, file.url.standardizedFileURL.path == file.id,
                  file.id.hasPrefix(project + "/"), seen.insert(file.id).inserted else { continue }
            let folder = URL(fileURLWithPath: project, isDirectory: true)
            guard folder.standardizedFileURL.path == project, folder.pathComponents.starts(with: scope) else { continue }
            let key = Boundary(project: project, parent: file.url.deletingLastPathComponent().path,
                               suffix: ext, stem: normalize(file.url.deletingPathExtension().lastPathComponent))
            groups[key, default: []].append(file)
        }
        var families = [Self]()
        for (key, group) in groups where group.count > 1 {
            let members = try group.sorted { a, b in
                try Task.checkCancellation()
                let first = a.chronology?.timeIntervalSinceReferenceDate ?? -.infinity
                let second = b.chronology?.timeIntervalSinceReferenceDate ?? -.infinity
                return first == second ? a.id < b.id : first > second
            }
            let total = members.reduce(Int64?.some(0)) { sum, file -> Int64? in
                guard let sum, file.size >= 0, sum <= Int64.max - file.size else { return nil }
                return sum + file.size
            }
            families.append(Self(members: members, folder: URL(fileURLWithPath: key.project, isDirectory: true),
                                 stem: key.stem, bytes: total))
        }
        return families.sorted { $0.members.count == $1.members.count ? $0.id < $1.id : $0.members.count > $1.members.count }
    }
}

extension Entry {
    public var chronology: Date? {
        guard let modified, modified.timeIntervalSinceReferenceDate.isFinite,
              modified > .distantPast, modified < .distantFuture else { return nil }
        return modified
    }
}