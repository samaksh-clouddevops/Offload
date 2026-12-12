import Foundation

/// Picker results convey IDs only. Every other field (including permissions) comes
/// from a fresh Drive read with the connected account's existing drive.file access.
public struct DriveSelection: Sendable {
    public let ids: [String]
    // Only the packaged app can specify the approved bridge. Never append account data or login credentials.
    public static func pickerURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        return url
    }
    public init(_ input: String) throws {
        struct Result: Decodable {
            struct Document: Decodable { let id: String }
            let action: String
            let docs: [Document]
        }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        try require(text.utf8.count <= 256_000, "Choose a smaller selection.")
        var selected = [String]()
        if text.hasPrefix("{") {
            let response = try JSONDecoder().decode(Result.self, from: Data(text.utf8))
            try require(response.action == "picked", "Select files and folders in Google Picker first.")
            selected = response.docs.map(\.id)
        } else {
            for piece in text.split(whereSeparator: { $0.isWhitespace || $0 == "," }) {
                let value = String(piece)
                if let url = URL(string: value), url.scheme == "https", url.host == "drive.google.com",
                   url.user == nil, url.password == nil,
                   let index = url.pathComponents.firstIndex(where: { $0 == "folders" || $0 == "d" }),
                   index + 1 < url.pathComponents.count {
                    selected.append(url.pathComponents[index + 1])
                } else { selected.append(value) }
            }
        }
        ids = Set(selected).sorted()
        try require((1...100).contains(ids.count) && ids.allSatisfy(Self.valid),
                    "Choose up to 100 authorized files and folders using Drive links, IDs or a Picker result.")
    }
    static func valid(_ id: String) -> Bool {
        (1...256).contains(id.utf8.count) && id != "root" && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

public struct OrganizationPreview: Sendable {
    public let account: String
    public let items: [OrganizationItem]
    public let folders: [OrganizationItem]
    public let unavailable: Int
    private let byID: [String: OrganizationItem]
    private let occupied: [String: Set<String>]

    init(account: String, items: [OrganizationItem], unavailable: Int, occupied: [String: Set<String>]) throws {
        guard !account.isEmpty, Set(items.map(\.id)).count == items.count else { throw OrganizationPlan.Problem.invalidApproval }
        self.account = account; self.items = items; self.unavailable = unavailable; self.occupied = occupied
        byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        folders = items.filter { $0.access == .folder }
    }
    public func label(_ id: String?) -> String {
        guard let id, let item = byID[id] else { return "Unavailable or outside selection" }
        var path = [item.name], seen: Set<String> = [id], parent = item.parent
        while let key = parent, let folder = byID[key], seen.insert(key).inserted {
            path.append(folder.name); parent = folder.parent
        }
        return path.reversed().joined(separator: " / ") + " · " + id
    }
    public func suggested(_ file: OrganizationItem) -> String? {
        guard let category = file.suggestedCategory, let name = category.components(separatedBy: " / ").last else { return nil }
        let matches = folders.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        return matches.count == 1 && matches[0].id != file.parent ? matches[0].id : nil
    }
    public func conflict(_ file: OrganizationItem, selections: [String: String]) -> String? {
        guard let target = selections[file.id] else { return nil }
        guard file.access == .movable, let original = file.parent, byID[original]?.access == .folder,
              byID[target]?.access == .folder, target != original else { return "Choose another authorized folder." }
        if occupied[target]?.contains(file.name) != false { return "Destination unavailable or name already present." }
        if items.contains(where: { $0.id != file.id && $0.name == file.name && selections[$0.id] == target }) {
            return "Two proposed files have the same name in this folder."
        }
        return nil
    }
    func approved(_ selections: [String: String], at date: Date) throws -> OrganizationPlan {
        guard unavailable == 0, items.allSatisfy({ conflict($0, selections: selections) == nil }) else { throw OrganizationPlan.Problem.invalidApproval }
        return try OrganizationPlan(account: account, inventory: items, approved: selections, at: date)
    }
}

extension OrganizationItem.Access {
    public var explanation: String {
        switch self {
        case .managed: "Protected Offload content"
        case .folder: "Authorized folder · can add and remove children"
        case .readOnly: "Missing move permission or content restricted"
        case .shared: "Shared or ownership not confirmed"
        case .shortcut: "Shortcut · target not inspected"
        case .projectMember: "Possible project dependency · keep together"
        case .movable: "Owned file · can move within Drive"
        case .unknown: "Unsupported file or missing authorized parent chain"
        }
    }
}