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
        } else if request.url?.query == "alt=media" {
            if request.url?.lastPathComponent == "missing" { status = 404 }
            else { body = "sample audio" }
            headers["Content-Length"] = String(body.utf8.count)
        } else if request.httpMethod == "GET" {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
            if query?.contains("'me' in owners") != true { status = 400 }
            body = query?.contains("offloadRole") == true ? #"{"files":[{"id":"root"}]}"# : #"{"files":[]}"#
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
