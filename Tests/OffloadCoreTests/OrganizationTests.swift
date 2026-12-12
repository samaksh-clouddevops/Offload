import Foundation
import Testing
@testable import OffloadCore

private func candidate(_ id: String, _ parent: String = "old", access: OrganizationItem.Access = .movable,
                       name: String? = nil) -> OrganizationItem {
    OrganizationItem(id: id, name: name ?? id + ".jpg", parent: parent, revision: "original", access: access,
                     modified: Date(timeIntervalSince1970: 1234), bytes: 42)
}

private struct SimulatedDrive: OrganizationStore {
    var account = "a"
    var files = ["one": candidate("one"), "two": candidate("two")]
    var denied = Set<String>()
    var moved = [String]()
    func observe(_ id: String) throws -> OrganizationItem {
        guard let item = files[id] else { throw OrganizationPlan.Problem.stale }
        return item
    }
    func accepts(_ item: OrganizationItem, in parent: String) throws -> Bool {
        !denied.contains(parent) && !files.values.contains { $0.name == item.name && $0.parent == parent }
    }
    mutating func move(_ item: OrganizationItem, from: String, to: String) throws {
        guard files[item.id] == item, item.parent == from, try accepts(item, in: to) else { throw OrganizationPlan.Problem.stale }
        files[item.id] = candidate(item.id, to); moved.append(item.id)
    }
}

@Test func organizationRejectsAmbiguousAndProtectedRows() throws {
    for access in [OrganizationItem.Access.managed, .unknown, .shared, .shortcut, .readOnly, .projectMember] {
        let item = candidate("one", access: access)
        #expect(item.suggestedCategory == nil)
        #expect((try? OrganizationPlan(account: "a", inventory: [item], approved: ["one": "new"], at: Date())) == nil)
    }
    let conflicting = [candidate("one"), candidate("two", "new", name: "one.jpg")]
    #expect((try? OrganizationPlan(account: "a", inventory: conflicting, approved: ["one": "new"], at: Date())) == nil)
    #expect((try? OrganizationPlan(account: "a", inventory: conflicting, approved: ["other": "new"], at: Date())) == nil)
}

@Test func organizationReconcilesAnInterruptedWriteAndChecksUndo() async throws {
    var drive = SimulatedDrive()
    var plan = try OrganizationPlan(account: "a", inventory: [candidate("one"), candidate("two")],
                                    approved: ["one": "new", "two": "new"], at: Date())
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = OrganizationJournal(directory: directory)
    do {
        try await plan.apply(using: &drive) { state in
            if state.rows[0].state == .completed { throw CocoaError(.fileWriteOutOfSpace) }
            try journal.write(state)
        }
    } catch let error as CocoaError { #expect(error.code == .fileWriteOutOfSpace) }
    #expect(drive.moved == ["one"])
    var recovered = try journal.read(plan.id, account: "a")
    #expect(try journal.history(account: "a").map(\.id) == [plan.id])
    #expect((try? journal.read(plan.id, account: "b")) == nil)
    #expect(recovered.rows[0].state == .moving)
    #expect(recovered.canResume && !recovered.canUndo)
    try await recovered.apply(using: &drive) { _ in }
    #expect(drive.moved == ["one", "two"])
    drive.files["two"] = candidate("two", "external")
    try await recovered.apply(using: &drive, undo: true) { _ in }
    #expect(recovered.rows.map(\.state) == [.undone, .needsReview])
    #expect(drive.files["one"] == candidate("one"))
    #expect(drive.files["two"]?.parent == "external")
}

@Test func organizationChecksAccountPermissionsAndConcurrentCollisions() async throws {
    var drive = SimulatedDrive()
    var plan = try OrganizationPlan(account: "a", inventory: [candidate("one"), candidate("two")],
                                    approved: ["one": "blocked", "two": "ok"], at: Date())
    drive.account = "b"
    do { try await plan.apply(using: &drive) { _ in } } catch OrganizationPlan.Problem.wrongAccount {}
    #expect(drive.moved.isEmpty)
    drive.account = "a"; drive.denied = ["blocked"]
    try await plan.apply(using: &drive) { _ in }
    #expect(plan.rows.map(\.state) == [.needsReview, .completed])
    drive.files["extra"] = candidate("extra", "old", name: "two.jpg")
    try await plan.apply(using: &drive, undo: true) { _ in }
    #expect(plan.rows.map(\.state) == [.needsReview, .needsReview])
    #expect(drive.moved == ["two"])
}

@Test func organizationSelectionAcceptsIDsNotPickerClaims() throws {
    let picked = try DriveSelection(#"{"action":"picked","docs":[{"id":"a-1","ownedByMe":true},{"id":"a-1"},{"id":"b_2"}]}"#)
    #expect(picked.ids == ["a-1", "b_2"])
    let links = try DriveSelection("https://drive.google.com/drive/folders/b_2, https://drive.google.com/file/d/a-1/view")
    #expect(links.ids == picked.ids)
    for invalid in ["", "root", "../file", "https://example.org/file/d/x", #"{"action":"cancel","docs":[{"id":"x"}]}"#,
                    (0...100).map { String($0) }.joined(separator: ",")] {
        #expect((try? DriveSelection(invalid)) == nil)
    }
    #expect(DriveSelection.pickerURL("http://example.org/pick") == nil)
    #expect(DriveSelection.pickerURL("https://example.org/pick?extra=1") == nil)
    #expect(DriveSelection.pickerURL("https://example.org/pick")?.host == "example.org")
}

@Test func organizationRequiresExplicitFoldersAndUnambiguousTargets() throws {
    let old = candidate("old", "drive", access: .folder, name: "Inbox")
    let new = candidate("new", "drive", access: .folder, name: "Photos")
    let file = candidate("one")
    let items = [old, new, file, candidate("two", name: file.name)]
    let choices = [file.id: new.id]
    let preview = try OrganizationPreview(account: "a", items: items, unavailable: 0, occupied: [new.id: []])
    #expect(preview.suggested(file) == new.id)
    let plan = try preview.approved(choices, at: Date())
    #expect(plan.rows.map(\.id) == [file.id])
    #expect(plan.rows.first?.original == old.id && plan.rows.first?.target == new.id)
    for invalid in [[:], [file.id: old.id], [file.id: "other"], [file.id: new.id, "two": new.id], [old.id: new.id]] {
        #expect((try? preview.approved(invalid, at: Date())) == nil)
    }
    let blocked = try OrganizationPreview(account: "a", items: items, unavailable: 0, occupied: [new.id: [file.name]])
    #expect((try? blocked.approved(choices, at: Date())) == nil)
    let partial = try OrganizationPreview(account: "a", items: items, unavailable: 1, occupied: [new.id: []])
    #expect((try? partial.approved(choices, at: Date())) == nil)
}

@Test func organizationClassifiesMetadataConservatively() throws {
    let fields: [String: Any] = ["id": "f", "name": "image.jpg", "mimeType": "image/jpeg", "parents": ["p"],
        "trashed": false, "ownedByMe": true, "shared": false, "sha256Checksum": String(repeating: "a", count: 64),
        "modifiedTime": "2026-01-01T01:02:03.123Z", "size": "42", "version": "7", "capabilities": ["canMoveItemWithinDrive": true]]
    func access(_ edits: [String: Any] = [:], protected: Set<String> = []) throws -> OrganizationItem.Access {
        let data = try JSONSerialization.data(withJSONObject: fields.merging(edits) { _, new in new })
        return try JSONDecoder().decode(OrganizationMetadata.self, from: data).access(protected: protected)
    }
    #expect(try access() == .movable)
    #expect(try access(protected: ["f"]) == .managed)
    #expect(try access(["appProperties": ["offloadKey": "pending"]]) == .managed)
    #expect(try access(["appProperties": ["offloadRole": "recovery"]]) == .managed)
    #expect(try access(["shared": true]) == .shared)
    #expect(try access(["mimeType": "application/vnd.google-apps.shortcut"]) == .shortcut)
    #expect(try access(["name": "Mix.flp"]) == .projectMember)
    #expect(try access(["parents": ["a", "b"]]) == .unknown)
    #expect(try access(["version": ""]) == .unknown)
    #expect(try access(["capabilities": ["canMoveItemWithinDrive": false]]) == .readOnly)
}

@Test func organizationRequiresReviewedVersionEvenWithIdenticalContents() async throws {
    var drive = SimulatedDrive()
    drive.files["one"]?.driveVersion = "8"
    var reviewed = candidate("one")
    reviewed.driveVersion = "7"
    var plan = try OrganizationPlan(account: "a", inventory: [reviewed], approved: ["one": "new"], at: Date())
    try await plan.apply(using: &drive) { _ in }
    #expect(plan.rows.first?.state == .needsReview)
    #expect(drive.moved.isEmpty)
}