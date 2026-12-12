import Foundation

// Only an explicit folder selection or a previously approved bookmark is a destination.
// The scan bookmark is read-only and is deliberately not consulted here.
public struct RestoreDestination: Sendable {
    public let folder: URL
    public let isDefault: Bool
    public let savedName: String?
    let requiresScope: Bool

    public init(selected folder: URL) {
        self.init(selected: folder, savedName: nil)
    }

    init(selected folder: URL, savedName: String?) {
        self.folder = folder
        isDefault = false
        self.savedName = savedName
        requiresScope = false
    }

    private init(_ bookmark: Bookmark, isDefault: Bool, savedName: String? = nil) throws {
        var stale = false
        var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        if bookmark.scoped { options.insert(.withSecurityScope) }
        let url = try URL(resolvingBookmarkData: bookmark.data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
        let resolvedPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        let savedPath = URL(fileURLWithPath: bookmark.path, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        try require(!stale && resolvedPath == savedPath, "The saved folder changed. Select it again.")
        folder = url
        requiresScope = bookmark.scoped
        self.isDefault = isDefault
        self.savedName = savedName
        let access = try start()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let identity = try RestoreFolder(folder)
        if let device = bookmark.device, let inode = bookmark.inode {
            try require(Int64(identity.device) == device && Int64(identity.inode) == inode,
                        "The saved folder changed. Select it again.")
        }
    }

    func start() throws -> Bool {
        let access = folder.startAccessingSecurityScopedResource()
        try require(access || !requiresScope, "Folder access expired. Select the folder again.")
        return access
    }

    public func isOriginal(for item: BackupSummary) -> Bool { folder.path == item.originalParent }

    private struct Bookmark: Codable {
        let path: String
        let scoped: Bool
        let data: Data
        let device: Int64?
        let inode: Int64?
    }

    private static func key(for item: BackupSummary, original: Bool) -> String {
        "restore.\(item.accountKey)." + (original ? "original.\(item.id.uuidString)" : "default")
    }

    func remember(for item: BackupSummary, asDefault: Bool, defaults: UserDefaults = .standard) throws {
        try require(asDefault || isOriginal(for: item), "Select the original parent folder first.")
        let encoded = try PropertyListEncoder().encode(bookmark())
        defaults.set(encoded, forKey: Self.key(for: item, original: !asDefault))
    }

    private func bookmark() throws -> Bookmark {
        let access = try start()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let identity = try RestoreFolder(folder)
        // Ad-hoc, non-sandboxed builds can lack the security-scoped bookmark entitlement.
        let scoped = try? folder.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        let data = try scoped ?? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        return Bookmark(path: folder.path, scoped: scoped != nil, data: data,
                        device: Int64(identity.device), inode: Int64(identity.inode))
    }

    func retryData() throws -> Data { try PropertyListEncoder().encode(bookmark()) }

    static func retry(_ data: Data, name: String) throws -> RestoreDestination {
        let parent = try PropertyListDecoder().decode(Bookmark.self, from: data)
        return try RestoreDestination(parent, isDefault: false, savedName: RestoreMode.saveAs(name).name(for: name))
    }

    private struct SavedCopy: Codable {
        let account: String
        let version: UUID
        let parent: Bookmark
        let name: String
    }

    func record(name: String, for item: BackupSummary, in catalog: RecoveryCatalog) throws {
        let file = try catalog.locationFile(for: item)
        let copy = try SavedCopy(account: item.accountKey, version: item.id, parent: bookmark(), name: name)
        try PropertyListEncoder().encode(copy).write(to: file, options: .atomic)
    }

    static func saved(for item: BackupSummary, in catalog: RecoveryCatalog) throws -> RestoreDestination? {
        let file = try catalog.locationFile(for: item)
        guard try RestoreFolder.info(file) != nil else { return nil }
        do {
            let copy = try PropertyListDecoder().decode(SavedCopy.self, from: Data(contentsOf: file))
            try require(copy.account == item.accountKey && copy.version == item.id, "Incorrect saved location.")
            let name = try RestoreMode.saveAs(copy.name).name(for: item.name)
            return try RestoreDestination(copy.parent, isDefault: false, savedName: name)
        } catch {
            throw ArchiveFailure.reason("The last saved location is unavailable. Reconnect the disk or choose a folder again.")
        }
    }

    static func suggested(for item: BackupSummary, defaults: UserDefaults = .standard) throws -> RestoreDestination? {
        for original in [true, false] {
            guard let data = defaults.data(forKey: key(for: item, original: original)) else { continue }
            do {
                let bookmark = try PropertyListDecoder().decode(Bookmark.self, from: data)
                if original && bookmark.path != item.originalParent { continue }
                return try RestoreDestination(bookmark, isDefault: !original)
            } catch {
                throw ArchiveFailure.reason("The saved folder is unavailable. Reconnect the disk or choose a folder again.")
            }
        }
        return nil
    }
}
