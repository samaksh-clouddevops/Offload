import Foundation

/// Managed locations only. These are not grants to arbitrary existing Drive folders.
public enum BackupLocation: String, Codable, CaseIterable, Sendable {
    case standard = "Offload"
    case music = "Offload / Music Production / Projects"
    case photos = "Offload / Personal Media / Photos"
    case videos = "Offload / Personal Media / Videos"
    case audio = "Offload / Personal Media / Audio"
    case documents = "Offload / Documents"
    case downloads = "Offload / Downloads"
    case archives = "Offload / Other Archives"

    var components: [String] { Array(rawValue.components(separatedBy: " / ").dropFirst()) }

    public static func suggested(for file: Entry) -> Self {
        if file.project != nil { return .music }
        if file.url.pathComponents.contains("Downloads") { return .downloads }
        switch file.category {
        case "Images": return .photos
        case "Video": return .videos
        case "Audio": return .audio
        case "Documents": return .documents
        case "Archives": return .archives
        default: return .standard
        }
    }
}

/// Decisions describe a review action, never permission to remove a local copy.
public struct StorageDecision: Equatable, Sendable {
    public enum Action: String, Sendable {
        case reviewBackup = "Review backup", archiveFirst = "Archive first"
        case keep = "Keep local", inspect = "Needs review"
    }
    public enum Confidence: String, Sendable { case high = "High", medium = "Medium", low = "Low" }
    public let action: Action
    public let confidence: Confidence
    public let verified: Int
    public let latest: Date?
    public let priority: Int

    init(reason: StorageRecommendation.Reason, incomplete: Bool, verified: Int, total: Int, latest: Date?) {
        self.verified = verified; self.latest = latest
        switch reason {
        case .pinned:
            action = .keep; confidence = .high; priority = 0
        case .conflicting, .incomplete:
            action = .inspect; confidence = .low; priority = 2
        case .recentProject:
            action = .keep; confidence = .low; priority = 0
        case .project where incomplete:
            action = .inspect; confidence = .low; priority = 2
        case .project where verified == total:
            action = .keep; confidence = .low; priority = 0
        case .project:
            action = .archiveFirst; confidence = .low; priority = 3
        case .olderMedia, .largeArchive:
            action = .reviewBackup; confidence = .medium; priority = 4
        }
    }
}

/// Compare like-named sessions within a single detected project. A later timestamp
/// is evidence of chronology only; neither lineage nor dependency closure is assumed.
public struct ProjectReview: Sendable {
    public let sessions: [IndexedFile]
    public let audio: Int
    public let otherAssets: Int
    public let pinned: Bool
    public let conflicting: Bool
    private let newest: [String: Date]
    private let ambiguous: Set<String>

    public init(members: [IndexedFile]) {
        sessions = members.filter { $0.kind == "DAW sessions" }.sorted {
            $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified
        }
        audio = members.count { $0.kind == "Audio" }
        otherAssets = members.count - sessions.count - audio
        pinned = members.contains(where: \.pinned)
        conflicting = members.contains { $0.status == .changed || $0.status == .conflict }
        var dates = [String: Date](), uncertain = Set<String>()
        for item in sessions {
            let family = Self.family(item)
            guard let date = item.entry.modified else { uncertain.insert(family); continue }
            if dates[family] == date { uncertain.insert(family) }
            dates[family] = max(dates[family] ?? date, date)
        }
        newest = dates; ambiguous = uncertain
    }

    private static func family(_ item: IndexedFile) -> String {
        let url = item.entry.url
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        let base = stem.replacingOccurrences(of: "[ _.-]+(v[0-9]+|version[ _-]*[0-9]+|backup[ _-]*[0-9]*)$",
                                            with: "", options: .regularExpression)
        return item.project + "\u{0}" + url.pathExtension.lowercased() + "\u{0}" + (base.isEmpty ? stem : base)
    }

    public func assessment(_ file: IndexedFile) -> String {
        let key = Self.family(file)
        if file.pinned { return "Keep local · pinned" }
        if file.status == .changed || file.status == .conflict { return "Needs review · backup differs" }
        guard !ambiguous.contains(key), let date = file.entry.modified, let last = newest[key] else {
            return "Needs review · missing or tied modification dates"
        }
        if date < last { return "Needs review · a similarly named session was modified later, not necessarily a replacement" }
        return "Keep local · latest known date for this name, not proof of a final version"
    }
}