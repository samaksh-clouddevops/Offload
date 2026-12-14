import Foundation

/// A previous manifest is a lookup hint, not proof that Drive still holds these bytes.
struct FolderCopySource: Sendable, Equatable {
    let id: String
    let parent: String
    let key: String
    let size: Int64
    let digest: String

    static func memberKey(_ operation: UUID, index: Int, digest: String) -> String {
        "\(operation)-\(index)-\(digest)"
    }
}

struct FolderCopies {
    private var sources = [[String]: FolderCopySource]()

    init(previous: RecoveryManifest?, name: String, series: UUID?, operation: UUID, parent: String) throws {
        guard let previous, let series, previous.series == series, previous.id != operation,
              previous.name == name, previous.parent != parent, !previous.parent.isEmpty,
              previous.members.first?.digest == nil else { return }
        try previous.validate()
        for (index, member) in previous.members.enumerated() {
            try Task.checkCancellation()
            guard let digest = member.digest, let id = member.remote, member.size > 0 else { continue }
            sources[member.path] = FolderCopySource(id: id, parent: previous.parent,
                key: FolderCopySource.memberKey(previous.id, index: index, digest: digest),
                size: member.size, digest: digest)
        }
    }

    func source(for member: Member) -> FolderCopySource? {
        guard let source = sources[member.path], member.digest == source.digest,
              member.size == source.size else { return nil }
        return source
    }
}
