import Foundation

/// Evidence for one reference, not a claim that a session uses a nearby file.
public struct ProjectDependency: Equatable, Sendable {
    public enum Reference: Hashable, Sendable {
        case relativePath(String), fileName(String), externalLibrary(String), plugin(String)
    }

    public enum Source: Sendable { case indexedNearby, declaredByUser }

    public enum Resolution: Sendable {
        case indexedOnly, present, missing, inaccessible, outsideScope, ambiguous, changed, unverified
    }

    public let reference: Reference
    public let source: Source
    public let resolution: Resolution
}

/// Offline review of one selected folder. Never open a reference or search outside its index.
public struct ProjectDependencyReview: Sendable {
    /// Direct observations for exact relative paths in this generation. A scan can
    /// finish within policy while omitting entire directories, so absence needs evidence.
    public enum PathCheck: Sendable { case confirmedAbsent, inaccessible }

    public let projectID: UUID
    public let generation: UUID
    public let nearby: [ProjectDependency]
    public let declared: [ProjectDependency]

    /// Even an empty list says nothing about dependencies the user did not declare.
    public var unresolved: [ProjectDependency] { declared.filter { $0.resolution != .present } }

    private struct Observation: Equatable, Sendable {
        let identity: String
        let size: Int64
        let modified: Date?
    }

    private let folder: URL
    private let observations: [String: Observation]

    public init(projectID: UUID, generation: UUID, folder: URL, entries: [Entry],
                declarations: [ProjectDependency.Reference], coverage: ScanCoverage.Status = .unknown,
                pathChecks: [String: PathCheck] = [:], baseline: ProjectDependencyReview? = nil) throws {
        self.projectID = projectID
        self.generation = generation
        self.folder = folder
        let prefix = folder.path == "/" ? "/" : folder.path + "/"
        var files = [String: Observation](), conflicts = Set<String>()
        var names = [String: Int]()
        for entry in entries {
            try Task.checkCancellation()
            guard folder.isFileURL, entry.url.isFileURL, entry.id.hasPrefix(prefix) else { continue }
            let path = String(entry.id.dropFirst(prefix.count))
            guard Self.valid(path) else { continue }
            let observation = Observation(identity: entry.identity, size: entry.size, modified: entry.modified)
            if let previous = files[path] {
                if previous != observation { conflicts.insert(path) }
                continue
            }
            files[path] = observation
            names[entry.url.lastPathComponent, default: 0] += 1
        }
        nearby = try files.keys.sorted().map {
            try Task.checkCancellation()
            return ProjectDependency(reference: .relativePath($0), source: .indexedNearby,
                                     resolution: conflicts.contains($0) ? .ambiguous : .indexedOnly)
        }
        // Never choose the first of conflicting observations as a future baseline.
        for path in conflicts { files.removeValue(forKey: path) }
        observations = files

        func resolve(_ reference: ProjectDependency.Reference) -> ProjectDependency.Resolution {
            switch reference {
            case .externalLibrary: return .outsideScope
            case .plugin: return .unverified // An indexed file cannot establish plugin availability.
            case .fileName(let name):
                guard Self.valid(name), !name.contains("/") else { return .outsideScope }
                // Even a single name match is not a confirmed relative reference.
                return names[name, default: 0] > 1 ? .ambiguous : .unverified
            case .relativePath(let path):
                guard folder.isFileURL, Self.valid(path) else { return .outsideScope }
                if pathChecks[path] == .inaccessible { return .inaccessible }
                if conflicts.contains(path) { return .ambiguous }
                guard let file = files[path] else {
                    return coverage == .withinPolicy && pathChecks[path] == .confirmedAbsent ? .missing : .unverified
                }
                guard pathChecks[path] != .confirmedAbsent else { return .unverified }
                if let baseline, baseline.projectID == projectID, baseline.folder == folder,
                   let previous = baseline.observations[path], previous != file { return .changed }
                return .present
            }
        }

        declared = try declarations.map {
            try Task.checkCancellation()
            return ProjectDependency(reference: $0, source: .declaredByUser, resolution: resolve($0))
        }
    }

    private static func valid(_ path: String) -> Bool {
        guard !path.isEmpty, !path.contains("\\"), !path.contains("\0"), !path.contains(":"),
              !path.hasPrefix("~") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }
}