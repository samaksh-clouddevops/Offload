import Foundation
import Darwin

public struct MediaReview: Sendable {
    public let scope: URL
    public let scan: ScanStamp
    public let entries: [String: Entry]

    public init(scope: URL, scan: ScanStamp, entries: [Entry]) {
        self.scope = scope; self.scan = scan
        self.entries = Dictionary(entries.map { (Scanner.pathIdentity($0.url), $0) }, uniquingKeysWith: { first, _ in first })
    }

    func validate(_ url: URL) throws -> (Entry, [String]) {
        try scan.validate(scope)
        let fresh = URL(fileURLWithPath: url.path, isDirectory: false)
        let path = Scanner.pathIdentity(fresh), root = Scanner.pathIdentity(scope)
        let pathComponents = URL(fileURLWithPath: path).pathComponents
        let rootComponents = URL(fileURLWithPath: root).pathComponents
        guard let entry = entries[path], ["Audio", "Images", "Video"].contains(entry.category),
              pathComponents.starts(with: rootComponents),
              Scanner.pathIdentity(fresh) == Scanner.pathIdentity(fresh.resolvingSymlinksInPath()),
              let info = try RestoreFolder.info(fresh), info.st_mode & S_IFMT == S_IFREG, RestoreFolder.isLocal(fresh, info),
              "\(info.st_dev)-\(info.st_ino)" == entry.identity, info.st_size == entry.size,
              let modified = entry.modified,
              try fresh.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == modified else {
            throw ArchiveFailure.reason("Media changed or is not local. Rescan before backup.")
        }
        let relative = pathComponents.dropLast().dropFirst(rootComponents.count)
        return (entry, Array(relative))
    }

    public func approve(_ batch: BackupBatch) throws {
        let access = scope.startAccessingSecurityScopedResource()
        defer { if access { scope.stopAccessingSecurityScopedResource() } }
        try require(!batch.items.isEmpty && batch.items.count + batch.skipped.count == entries.count &&
                    Set(batch.items.map(\.id)).count == batch.items.count, "Review the selected media again.")
        for item in batch.items {
            try Task.checkCancellation()
            let url = try item.grant.resolve()
            let active = try item.grant.start(url)
            defer { if active { url.stopAccessingSecurityScopedResource() } }
            let (entry, folders) = try validate(url)
            try require(!item.folder && item.mediaFolders == folders && item.mediaCategory == entry.category,
                        "Review the media destination again.")
        }
    }
}
