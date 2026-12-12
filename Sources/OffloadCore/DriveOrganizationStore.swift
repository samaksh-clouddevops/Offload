import Foundation

extension OrganizationPlan {
    /// Only build after the release gates in plan/DRIVE_ORGANIZATION.md have passed.
    public static var writesEnabled: Bool {
        #if OFFLOAD_DRIVE_ORGANIZATION_WRITES
        true
        #else
        false
        #endif
    }
}

extension Drive {
    func organizationPreview(ids: [String], account: String, protected: Set<String>) async throws -> OrganizationPreview {
        guard try await self.account().key == account else { throw OrganizationPlan.Problem.wrongAccount }
        guard let (root, _) = try await organizationMetadata("root") else { throw OrganizationPlan.Problem.stale }
        var files = [OrganizationMetadata](), access = [String: OrganizationItem.Access]()
        var occupied = [String: Set<String>]()
        for id in ids {
            try Task.checkCancellation()
            guard DriveSelection.valid(id), let (file, _) = try await organizationMetadata(id) else { continue }
            files.append(file); access[id] = file.access(protected: protected)
        }
        // Only approve a chain rooted at My Drive with each intermediate folder explicitly selected.
        var safe = Set<String>(), pending = files.filter { access[$0.id] == .folder }
        while !pending.isEmpty {
            let count = pending.count
            for folder in pending {
                guard let parent = folder.parent, parent == root.id || safe.contains(parent) else { continue }
                let names = try await organizationNames(folder.id)
                if names.contains(where: OrganizationMetadata.project) { access[folder.id] = .projectMember }
                else { occupied[folder.id] = names; safe.insert(folder.id) }
            }
            pending.removeAll { safe.contains($0.id) || access[$0.id] != .folder }
            if count == pending.count { break }
        }
        for folder in pending { access[folder.id] = .unknown }
        let items = files.map { file in
            var permission = access[file.id] ?? .unknown
            if permission == .movable, let parent = file.parent, !safe.contains(parent) {
                permission = access[parent] == .projectMember ? .projectMember : .unknown
            }
            return file.item(access: permission)
        }
        return try OrganizationPreview(account: account, items: items, unavailable: ids.count - items.count, occupied: occupied)
    }
}

struct DriveOrganizationStore: OrganizationStore {
    let drive: Drive
    let account: String
    let inventory: [OrganizationItem]
    let protected: Set<String>

    func observe(_ id: String) async throws -> OrganizationItem {
        guard let (metadata, _) = try await drive.organizationMetadata(id) else { throw OrganizationPlan.Problem.stale }
        return metadata.item(access: metadata.access(protected: protected))
    }

    func accepts(_ item: OrganizationItem, in parent: String) async throws -> Bool {
        guard let from = item.parent, from != parent, item.access == .movable else { return false }
        let folders = inventory.filter { $0.access == .folder }
        let current = try await drive.organizationPreview(ids: folders.map(\.id) + [item.id], account: account, protected: protected)
        guard current.items.contains(item) else { return false }
        for start in [from, parent] {
            var next: String? = start, seen = Set<String>()
            while let id = next {
                guard seen.insert(id).inserted, let expected = folders.first(where: { $0.id == id }),
                      let actual = current.folders.first(where: { $0.id == id }),
                      expected.name == actual.name, expected.parent == actual.parent else { return false }
                next = folders.first(where: { $0.id == expected.parent })?.id
            }
        }
        return current.conflict(item, selections: [item.id: parent]) == nil
    }

    func move(_ item: OrganizationItem, from: String, to: String) async throws {
        guard OrganizationPlan.writesEnabled, item.parent == from, try await accepts(item, in: to) else {
            throw OrganizationPlan.Problem.stale
        }
        try await drive.changeOrganizationParent(item, from: from, to: to, account: account, protected: protected)
    }
}