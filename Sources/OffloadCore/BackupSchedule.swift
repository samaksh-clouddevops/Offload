import Foundation

enum BackupPolicy {
    private static let outputs = "offload.localOutputPaths"
    private static let pending = "offload.pendingOutputPaths"

    static func overlaps(_ a: URL, _ b: URL) -> Bool {
        let left = a.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
        let right = b.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
        return left.starts(with: right) || right.starts(with: left)
    }

    // Shared across accounts: an export from one account must not feed another account's automation.
    static func reserve(_ target: URL, defaults: UserDefaults = .standard) {
        var paths = Set(defaults.stringArray(forKey: outputs) ?? [])
        paths.insert(target.resolvingSymlinksInPath().standardizedFileURL.path)
        defaults.set(Array(paths), forKey: outputs)
    }

    // The workspace serializes downloads and scheduled inspections. Keep tentative paths
    // separate so cancelling a second attempt never removes a previous installation.
    static func beginOutput(_ target: URL, defaults: UserDefaults = .standard) -> String {
        let path = target.resolvingSymlinksInPath().standardizedFileURL.path
        var paths = Set(defaults.stringArray(forKey: pending) ?? [])
        paths.insert(path)
        defaults.set(Array(paths), forKey: pending)
        return path
    }

    static func endOutput(_ path: String, installed: Bool, defaults: UserDefaults = .standard) {
        if installed { reserve(URL(fileURLWithPath: path), defaults: defaults) }
        let paths = defaults.stringArray(forKey: pending) ?? []
        defaults.set(paths.filter { $0 != path }, forKey: pending)
    }

    static func confirmedMissing(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        do {
            return try RestoreFolder.info(url.deletingLastPathComponent()) != nil && RestoreFolder.info(url) == nil
        } catch { return false }
    }

    static func reconcileOutputs(defaults: UserDefaults = .standard) {
        for path in defaults.stringArray(forKey: pending) ?? [] {
            // After a crash the exclusive rename may already have succeeded. Fail closed
            // on inaccessible or disconnected volumes until the user can check them.
            if confirmedMissing(path) { endOutput(path, installed: false, defaults: defaults) }
            else if (try? RestoreFolder.info(URL(fileURLWithPath: path))) != nil {
                endOutput(path, installed: true, defaults: defaults)
            }
        }
    }

    static func conflicts(_ url: URL, defaults: UserDefaults = .standard) -> [String] {
        let paths = (defaults.stringArray(forKey: outputs) ?? []) + (defaults.stringArray(forKey: pending) ?? [])
        return Set(paths).filter { overlaps(url, URL(fileURLWithPath: $0)) }.sorted()
    }

    static func forgetMissing(_ path: String, under root: URL, defaults: UserDefaults = .standard) throws {
        try require(conflicts(root, defaults: defaults).contains(path) && confirmedMissing(path),
                    "This output still exists or cannot be checked. Move it outside the scheduled folder first.")
        for key in [outputs, pending] {
            let paths = defaults.stringArray(forKey: key) ?? []
            defaults.set(paths.filter { $0 != path }, forKey: key)
        }
    }

    static func check(_ url: URL, protected: URL, automatic: Bool, defaults: UserDefaults = .standard) throws {
        try require(url.isFileURL && url.path != "/" && !overlaps(url, protected),
                    "Select a smaller source outside Offload’s application data.")
        try require(!url.pathComponents.contains { $0.hasPrefix(".offload-") }, "Offload staging is not a backup source.")
        if automatic {
            try require(conflicts(url, defaults: defaults).isEmpty,
                        "This folder overlaps a local save or export. Review exclusions in Transfers.")
        }
    }
}

public struct BackupSchedule: Codable, Identifiable, Sendable {
    public let id: UUID
    public let grant: BackupGrant
    public let minutes: Int
    private let managedLocation: BackupLocation?
    public var location: BackupLocation { managedLocation ?? .standard }
    public var paused = false
    public var next: Date
    public var note = "Waiting for first check"

    public init(_ input: BackupInput, minutes: Int, now: Date = Date(), location: BackupLocation = .standard) throws {
        try require(input.folder && [15, 60, 1440].contains(minutes), "Choose a folder and a supported interval.")
        id = UUID(); grant = input.grant; self.minutes = minutes; next = now
        managedLocation = location
    }

    public func due(at now: Date, jobs: [Transfer]) -> Bool {
        !paused && next <= now && !jobs.contains {
            $0.schedule == id && ($0.state.active || [.queued, .paused, .waiting, .failed].contains($0.state))
        }
    }

    public mutating func checked(at now: Date, note: String) {
        self.note = note
        next = now.addingTimeInterval(TimeInterval(minutes * 60))
    }
}

extension ArchiveEngine {
    func scheduledInput(_ schedule: BackupSchedule, protected: URL, previous: BackupInput?) async throws -> BackupInput? {
        let grant = schedule.grant
        let root = try grant.resolve()
        let access = try grant.start(root)
        defer { if access { root.stopAccessingSecurityScopedResource() } }
        try BackupPolicy.check(root, protected: protected, automatic: true)
        let first = try inventory(root)
        let input = try BackupInput(grant: grant, members: first)
        try require(input.folder, "Choose a folder for scheduled backups.")
        if input.fingerprint == previous?.fingerprint { return nil }
        try await Task.sleep(for: .seconds(5))
        try input.validate(inventory(root))
        return input
    }
}