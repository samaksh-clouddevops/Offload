import Foundation
import Testing
@testable import OffloadCore

private final class PreviewTransport: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        var status = 200
        var body: [String: Any]
        let id = url.lastPathComponent
        switch id {
        case "about": body = ["user": ["permissionId": "preview-account"]]
        case "denied": status = 403; body = [:]
        case "files":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let filter = query.first { $0.name == "q" }?.value ?? ""
            if filter.contains("'project'") { body = ["files": [["name": "Session.flp"]]] }
            else if filter.contains("'target'") {
                if query.contains(where: { $0.name == "pageToken" && $0.value == "second" }) {
                    body = ["files": [["name": "picture.jpg"]]]
                } else { body = ["files": [], "nextPageToken": "second"] }
            } else { body = ["files": []] }
        default:
            let folder = ["root", "source", "target", "project"].contains(id)
            let parent = folder ? "drive" : id == "sample" ? "project" : id == "orphan" ? "unselected" : "source"
            body = ["id": id == "root" ? "drive" : id, "name": folder ? id : "picture.jpg", "parents": [parent],
                    "mimeType": folder ? OrganizationMetadata.folder : "image/jpeg", "version": "12", "size": "42",
                    "modifiedTime": "2026-01-01T00:00:00Z", "ownedByMe": true, "shared": false, "trashed": false,
                    "sha256Checksum": String(repeating: "a", count: 64),
                    "capabilities": ["canMoveItemWithinDrive": true, "canAddChildren": true, "canRemoveChildren": true]]
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Test func organizationPreviewReadsOnlyAuthorizedItemsAndChecksAllPages() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PreviewTransport.self]
    let drive = Drive(transport: URLSession(configuration: config), token: { _ in UUID().uuidString })
    let account = try DriveAccount(permissionID: "preview-account", label: nil)
    let ids = ["photo", "source", "target", "sample", "project", "protected", "orphan", "denied"]
    let preview = try await drive.organizationPreview(ids: ids, account: account.key, protected: ["protected"])
    #expect(preview.unavailable == 1)
    #expect(preview.folders.map(\.id) == ["source", "target"])
    #expect(preview.items.first { $0.id == "sample" }?.access == .projectMember)
    #expect(preview.items.first { $0.id == "orphan" }?.access == .unknown)
    #expect(preview.items.first { $0.id == "protected" }?.access == .managed)
    let photo = try #require(preview.items.first { $0.id == "photo" })
    #expect(photo.access == .movable)
    #expect(preview.conflict(photo, selections: ["photo": "target"]) != nil)
    await #expect(throws: OrganizationPlan.Problem.wrongAccount) {
        try await drive.organizationPreview(ids: ids, account: "other", protected: [])
    }
}