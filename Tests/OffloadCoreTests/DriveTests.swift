import Testing
import Foundation
@testable import OffloadCore

private final class ScriptedDrive: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var status = 200, headers = [String:String](), body = ""
        if request.value(forHTTPHeaderField:"Authorization") == "Bearer expired" {
            status = 401
        } else if request.url?.lastPathComponent == "about" {
            body = #"{"user":{"permissionId":"account-one","displayName":"Test account"}}"#
        } else if request.url?.lastPathComponent == "copy", request.httpMethod == "POST" {
            if request.value(forHTTPHeaderField: "If-Match") != "\"revision\"" { status = 400 }
            else if request.url?.path.contains("/raced/") == true { status = 412 }
            else if request.url?.path.contains("/denied/") == true { status = 403 }
            else {
                let parent = request.url?.path.contains("/misplaced/") == true ? "other" : "new"
                body = #"{"id":"copyID","size":"3","sha256Checksum":"abc","ownedByMe":true,"trashed":false,"parents":["\#(parent)"],"appProperties":{"offloadKey":"newKey"}}"#
            }
        } else if let id = request.url?.lastPathComponent, request.httpMethod == "GET",
                  ["original", "changed", "unowned", "moved", "missingCopy", "raced", "denied", "misplaced"].contains(id) {
            headers["ETag"] = "\"revision\""
            if id == "missingCopy" { status = 404 }
            let digest = id == "changed" ? "def" : "abc", parent = id == "moved" ? "elsewhere" : "old"
            body = #"{"id":"\#(id)","size":"3","sha256Checksum":"\#(digest)","ownedByMe":\#(id != "unowned"),"trashed":false,"parents":["\#(parent)"],"appProperties":{"offloadKey":"oldKey"}}"#
        } else if request.httpMethod == "POST", request.url?.path == "/drive/v3/files" {
            body = #"{"id":"fresh"}"#
        } else if request.httpMethod == "POST", request.url?.path == "/upload/drive/v3/files" {
            let fields = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "fields" }
            if fields?.value != "id,size,sha256Checksum,trashed" { status = 400 }
            headers["Location"] = "https://www.googleapis.com/put"
        } else if request.url?.lastPathComponent == "put", request.httpMethod == "PUT" {
            switch request.value(forHTTPHeaderField: "Content-Range") {
            case "bytes 0-2/3", "bytes */3":
                body = #"{"id":"uploaded","size":"3","trashed":false,"sha256Checksum":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}"#
            case "bytes 0-3/4": body = #"{"id":"partial"}"#
            case "bytes 0-4/5": body = #"{"id":"removed","trashed":true}"#
            case "bytes 0-9/10": status = 308; headers["Range"] = "bytes=0-3"
            case "bytes 4-9/10": body = #"{"id":"continued"}"#
            default: status = 400
            }
        } else if request.url?.lastPathComponent == "partial" {
            body = #"{"id":"partial","size":"4","trashed":false,"sha256Checksum":"88d4266fd4e6338d13b845fcf289579d209c897823b9217da3e161936f031589"}"#
        } else if request.url?.lastPathComponent == "uploaded" {
            body = #"{"id":"uploaded","size":"3","trashed":false,"sha256Checksum":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}"#
        } else if request.url?.query == "alt=media" {
            if request.url?.lastPathComponent == "missing" { status = 404 }
            else { body = "sample audio" }
            headers["Content-Length"] = String(body.utf8.count)
        } else if request.httpMethod == "GET" {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
            if query?.contains("'me' in owners") != true { status = 400 }
            if query?.contains("value='finished'") == true { body = #"{"files":[{"id":"uploaded"}]}"# }
            else if query?.contains("offloadRole") == true && query?.contains("value='new'") != true {
                body = #"{"files":[{"id":"root"}]}"#
            } else { body = #"{"files":[]}"# }
        } else if request.url?.lastPathComponent == "resume", request.httpMethod == "PUT" {
            switch request.value(forHTTPHeaderField:"Content-Range") {
            case "bytes */8388615": status = 308; headers["Range"] = "bytes=0-8388607"
            case "bytes 8388608-8388614/8388615": body = #"{"id":"completed"}"#
            default: status = 400
            }
        } else { status = 400 }
        let response = HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test(arguments: ["original", "changed", "unowned", "moved", "wrongKey", "missingCopy", "raced", "denied", "misplaced"])
func folderCopyValidatesDriveOwnershipContentAndDestination(scenario: String) async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [ScriptedDrive.self]
    let drive = Drive(transport: URLSession(configuration: cfg), token: { _ in UUID().uuidString })
    _ = try await drive.account()
    let source = FolderCopySource(id: scenario == "wrongKey" ? "original" : scenario, parent: "old",
                                  key: scenario == "wrongKey" ? "wrong" : "oldKey", size: 3, digest: "abc")
    if scenario == "denied" || scenario == "misplaced" {
        await #expect(throws: ArchiveFailure.self) {
            try await drive.copyMember(source, name: "track", key: "newKey", parent: "new")
        }
    } else {
        let copy = try await drive.copyMember(source, name: "track", key: "newKey", parent: "new")
        if scenario == "original" {
            #expect(copy?.id == "copyID" && copy?.metadata?.size == 3 && copy?.metadata?.sha256 == "abc")
        } else { #expect(copy == nil) }
    }
}

@Test func restoreDriveDownloadRejectsMissingFileWithoutPublishing() async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [ScriptedDrive.self]
    let drive = Drive(transport: URLSession(configuration: cfg), token: { _ in UUID().uuidString })
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    await #expect(throws: ArchiveFailure.self) { try await drive.download("missing", to: url) }
    #expect(!FileManager.default.fileExists(atPath: url.path))
    try await drive.download("sample", to: url)
    #expect(try Data(contentsOf: url) == Data("sample audio".utf8))
}

@Test func resumesPersistedDriveSessionAfterTokenExpiry() async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [ScriptedDrive.self]
    let expected = try DriveAccount(permissionID: "account-one", label: "Test account")
    let drive = Drive(transport:URLSession(configuration:cfg),token:{ $0 ? "fresh" : "expired" },load:{ slot in
        #expect(slot == "session-\(expected.key)-root-test")
        return Data("https://www.googleapis.com/resume".utf8)
    },save:{ _,_ in Issue.record("Existing session was replaced") },clear:{ _ in })
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:url) }
    try Data(repeating:4,count:8388615).write(to:url)
    await #expect(throws: ArchiveFailure.self) { _ = try await drive.upload(url,name:"sample",key:"test",parent:"root") }
    #expect(try await drive.account() == expected)
    #expect(try await drive.folder(tag: "root", name: "Offload", parent: nil) == "root")
    let (offsets, sink) = AsyncStream<Int64>.makeStream()
    let result = try await drive.upload(url, name: "sample", key: "test", parent: "root",
                                        resuming: { sink.yield($0) }, acknowledged: { bytes in
        if bytes == 8_388_608 { Issue.record("A resume offset is not newly transferred data") }
    })
    sink.finish()
    var baselines = [Int64]()
    for await offset in offsets { baselines.append(offset) }
    #expect(result == "completed" && baselines == [8_388_608])
}

@Test(arguments: ["new", "partial", "finished", "probe"])
func uploadVerifiesReceiptsAndRechecksOldCompletions(scenario: String) async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [ScriptedDrive.self]
    // One authorization callback per HTTP request in this script (no 401s).
    let (requests, counter) = AsyncStream<Int>.makeStream()
    let drive = Drive(transport: URLSession(configuration: cfg), token: { _ in
        counter.yield(1); return UUID().uuidString
    }, load: { _ in
        if scenario != "probe" { Issue.record("Unexpected saved-session lookup") }
        return Data("https://www.googleapis.com/put".utf8)
    }, save: { _, _ in }, clear: { _ in })
    _ = try await drive.account()
    let fresh = scenario == "new" || scenario == "partial"
    let folder = try await drive.resolveFolder(tag: fresh ? "new" : "root", name: "Archive", parent: nil)
    #expect(folder.created == fresh)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let data = Data((scenario == "partial" ? "abcd" : "abc").utf8)
    try data.write(to: url)
    let engine = ArchiveEngine(service: drive)
    let receipt = try await engine.service.uploadReceipt(url, name: "test", key: scenario, parent: folder.id,
        parentWasCreated: folder.created, resuming: { _ in }, acknowledged: { _ in })
    #expect((receipt.metadata != nil) == (scenario == "new"))
    try await engine.verify(receipt.id, size: Int64(data.count), digest: checksum(url), uploaded: receipt.metadata)
    if scenario == "new" {
        await #expect(throws: ArchiveFailure.self) {
            try await engine.verify(receipt.id, size: 3, digest: String(repeating: "0", count: 64), uploaded: receipt.metadata)
        }
        let digest = try checksum(url)
        await #expect(throws: ArchiveFailure.self) {
            try await engine.verify(receipt.id, size: 4, digest: digest, uploaded: receipt.metadata)
        }
    }
    counter.finish()
    var count = 0
    for await request in requests { count += request }
    let setup = fresh ? 3 : 2 // account, folder search, optional creation
    #expect(count - setup == (scenario == "partial" || scenario == "probe" ? 3 : 2))
}

@Test func uploadContinuesFromPartialRangeAndRejectsTrashedReceipts() async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [ScriptedDrive.self]
    let drive = Drive(transport: URLSession(configuration: cfg), token: { _ in UUID().uuidString },
                      load: { _ in nil }, save: { _, _ in }, clear: { _ in })
    _ = try await drive.account()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data("abcdefghij".utf8).write(to: url)
    let result = try await drive.upload(url, name: "test", key: "continue", parent: "root",
        resuming: { _ in Issue.record("Not a probe") }, acknowledged: { bytes in #expect(bytes == 4) })
    #expect(result == "continued")
    try Data("abcde".utf8).write(to: url)
    await #expect(throws: ArchiveFailure.self) {
        _ = try await drive.upload(url, name: "test", key: "trashed", parent: "root")
    }
}
