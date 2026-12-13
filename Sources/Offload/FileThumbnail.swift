import SwiftUI
import QuickLookThumbnailing
import OffloadCore
import Darwin

extension Entry {
    // Recheck the indexed identity and refuse dataless placeholders before asking Quick Look to read.
    var availableLocally: Bool {
        var info = stat()
        guard url.isFileURL, Scanner.pathIdentity(url.resolvingSymlinksInPath()) == Scanner.pathIdentity(url),
              lstat(id, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0, "\(info.st_dev)-\(info.st_ino)" == identity,
              let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .isReadableKey]),
              values.isUbiquitousItem != true, values.isReadable == true else { return false }
        return true
    }
}

struct FileThumbnail: View {
    let entry: Entry
    let root: URL?
    let side: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var image: NSImage?
    private static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96; cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private var key: String { "\(entry.id):\(entry.identity):\(entry.modified?.timeIntervalSince1970 ?? 0):\(side):\(scale)" }

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: CategoryButton.appearance(entry.category).0).font(.title2) }
        }.frame(width: side, height: side).accessibilityHidden(true)
        .task(id: key) {
            image = nil
            let access = root?.startAccessingSecurityScopedResource() == true
            defer { if access { root?.stopAccessingSecurityScopedResource() } }
            guard entry.availableLocally else { return }
            if let hit = Self.images.object(forKey: key as NSString) { image = hit; return }
            let request = QLThumbnailGenerator.Request(fileAt: entry.url, size: CGSize(width: side, height: side),
                                                       scale: scale, representationTypes: .all)
            guard let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request),
                  !Task.isCancelled else { return }
            let thumbnail = result.nsImage
            Self.images.setObject(thumbnail, forKey: key as NSString, cost: Int(side * side * scale * scale * 4))
            image = thumbnail
        }.onDisappear { image = nil }
    }
}
