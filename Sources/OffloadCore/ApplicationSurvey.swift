import Foundation

/// Deliberately separate from the index: only totals leave this metadata-only scan.
public struct ApplicationSurvey: Sendable {
    public let locations: [StorageUsage]
    public let skipped: Int
    public var estimatedBytes: Int64 { locations.reduce(0) { $0 + $1.estimatedBytes } }

    public static func scan() throws -> Self {
        try scan(home: FileManager.default.homeDirectoryForCurrentUser,
                 applications: URL(fileURLWithPath: "/Applications", isDirectory: true))
    }

    static func scan(home: URL, applications: URL) throws -> Self {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                         .isUbiquitousItemKey, .fileSizeKey, .totalFileAllocatedSizeKey, .linkCountKey]
        var skipped = 0
        var locations: [StorageUsage] = []

        func directory(_ url: URL) -> Bool {
            guard manager.fileExists(atPath: url.path) else { return false }
            guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path,
                  let values = try? url.resourceValues(forKeys: keys), values.isDirectory == true,
                  values.isSymbolicLink == false, values.isUbiquitousItem != true else {
                skipped += 1
                return false
            }
            return true
        }

        func children(_ url: URL) -> [URL] {
            guard directory(url) else { return [] }
            do {
                return try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                       options: [.skipsHiddenFiles])
            } catch { skipped += 1; return [] }
        }

        func measure(_ url: URL, _ name: String, _ kind: StorageUsage.Kind) throws {
            try Task.checkCancellation()
            guard directory(url) else { return }
            var usage = StorageUsage(url: url, name: name, kind: kind)
            guard let walk = manager.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                options: [], errorHandler: { _, _ in skipped += 1; return true }) else {
                skipped += 1
                return
            }
            for case let file as URL in walk {
                try Task.checkCancellation()
                guard let values = try? file.resourceValues(forKeys: keys),
                      values.isSymbolicLink == false, values.isUbiquitousItem != true else {
                    walk.skipDescendants()
                    skipped += 1
                    continue
                }
                guard values.isRegularFile == true, let size = values.fileSize else { continue }
                usage.add(size: Int64(size), allocated: Int64(values.totalFileAllocatedSize ?? 0),
                          links: values.linkCount)
            }
            if usage.count > 0 { locations.append(usage) }
        }

        try Task.checkCancellation()
        for root in [applications, home.appendingPathComponent("Applications", isDirectory: true)] {
            for app in children(root) where app.pathExtension.lowercased() == "app" {
                try measure(app, app.lastPathComponent, .application)
            }
        }
        for cache in children(home.appendingPathComponent("Library/Caches", isDirectory: true)) {
            guard (try? cache.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            // Never infer a disposable cache from an arbitrary project folder named 'pip'.
            switch cache.lastPathComponent {
            case "pip": try measure(cache, "pip · package cache", .pip)
            case "Homebrew": try measure(cache.appendingPathComponent("downloads", isDirectory: true),
                                         "Homebrew · downloads", .homebrew)
            default: try measure(cache, cache.lastPathComponent + " · cache", .cache)
            }
        }
        try measure(home.appendingPathComponent(".npm/_cacache", isDirectory: true), "npm · package cache", .npm)
        try measure(home.appendingPathComponent("Library/Developer/Xcode/DerivedData", isDirectory: true),
                    "Xcode · Derived Data", .build)
        for (folder, name) in [("Code", "VS Code"), ("Cursor", "Cursor")] {
            let path = "Library/Application Support/\(folder)/User/workspaceStorage"
            try measure(home.appendingPathComponent(path, isDirectory: true), name + " · workspace data", .workspace)
        }
        try Task.checkCancellation()
        return Self(locations: StorageUsage.ranked(locations), skipped: skipped)
    }
}