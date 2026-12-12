import Foundation

struct OrganizationMetadata: Decodable, Sendable {
    struct Capabilities: Decodable, Sendable {
        let canAddChildren, canRemoveChildren, canMoveItemWithinDrive: Bool?
    }
    struct Restriction: Decodable, Sendable { let readOnly: Bool? }
    static let fields = "id,name,parents,mimeType,version,sha256Checksum,modifiedTime,createdTime,size,ownedByMe,shared,trashed,driveId,appProperties,contentRestrictions(readOnly),capabilities(canAddChildren,canRemoveChildren,canMoveItemWithinDrive)"
    static let folder = "application/vnd.google-apps.folder"
    let id, name, mimeType: String
    let parents: [String]?
    let version, sha256Checksum, modifiedTime, createdTime, size, driveId: String?
    let ownedByMe, shared, trashed: Bool?
    let appProperties: [String: String]?
    let capabilities: Capabilities?
    let contentRestrictions: [Restriction]?

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true))) ?? (try? Date(text, strategy: .iso8601))
    }
    static func project(_ name: String) -> Bool {
        ["flp", "als", "logicx", "band", "ptx", "rpp"].contains((name as NSString).pathExtension.lowercased())
    }
    var parent: String? { parents?.count == 1 ? parents?.first : nil }
    func access(protected: Set<String>) -> OrganizationItem.Access {
        if protected.contains(id) || appProperties?["offloadKey"] != nil || appProperties?["offloadRole"] != nil ||
            ["Offload", "_Recovery_Manifests_"].contains(name) { return .managed }
        if mimeType == "application/vnd.google-apps.shortcut" { return .shortcut }
        guard ownedByMe == true, shared == false, driveId == nil else { return .shared }
        guard trashed == false, parent != nil, !name.isEmpty, Self.date(modifiedTime) != nil else { return .unknown }
        if contentRestrictions?.contains(where: { $0.readOnly != false }) == true { return .readOnly }
        if Self.project(name) { return .projectMember }
        if mimeType == Self.folder {
            return capabilities?.canAddChildren == true && capabilities?.canRemoveChildren == true ? .folder : .readOnly
        }
        guard !mimeType.hasPrefix("application/vnd.google-apps."), let version, UInt64(version) != nil,
              let digest = sha256Checksum, digest.utf8.count == 64, digest.allSatisfy(\.isHexDigit),
              let size, let bytes = Int64(size), bytes >= 0 else { return .unknown }
        return capabilities?.canMoveItemWithinDrive == true ? .movable : .readOnly
    }
    func item(access: OrganizationItem.Access) -> OrganizationItem {
        OrganizationItem(id: id, name: name, parent: parent, revision: sha256Checksum ?? version ?? "",
                         access: access, modified: Self.date(modifiedTime) ?? .distantPast, bytes: size.flatMap(Int64.init) ?? 0,
                         mimeType: mimeType, created: Self.date(createdTime), owned: ownedByMe, driveVersion: version)
    }
}

extension RecoveryCatalog {
    func protectedOrganizationIDs() throws -> Set<String> {
        let snapshot = try snapshot()
        try require(snapshot.unreadable == 0, "Resolve unreadable backup records before organizing Drive.")
        var ids = Set<String>()
        for version in snapshot.versions {
            try Task.checkCancellation()
            let record = try manifest(for: version)
            ids.insert(record.parent)
            ids.formUnion(record.members.compactMap(\.remote))
            let receipt = directory.appendingPathComponent("remote-\(version.id).txt")
            if try RestoreFolder.info(receipt) != nil { ids.insert(try String(contentsOf: receipt, encoding: .utf8)) }
        }
        return ids
    }
}