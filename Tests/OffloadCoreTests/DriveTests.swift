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
        } else if request.httpMethod == "GET" {
            body = #"{"files":[]}"#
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
@Test func resumesPersistedDriveSessionAfterTokenExpiry() async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [ScriptedDrive.self]
    let drive = Drive(transport:URLSession(configuration:cfg),token:{ $0 ? "fresh" : "expired" },load:{ _ in Data("https://www.googleapis.com/resume".utf8) },save:{ _,_ in Issue.record("Existing session was replaced") },clear:{ _ in })
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:url) }
    try Data(repeating:4,count:8388615).write(to:url)
    #expect(try await drive.upload(url,name:"sample",key:"test",parent:"root") == "completed")
}
