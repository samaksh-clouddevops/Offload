import Testing
import Foundation
@testable import OffloadCore

private actor MemoryDrive: ArchiveService {
    var files = [String:Data]()
    var corrupt = false
    var refuse = false
    var mutate: URL?
    func fail(_ url: URL?) { mutate = url }
    func damage() { corrupt = true }
    func deny() { refuse = true }
    func upload(_ url: URL,name: String,key: String,parent: String) throws -> String {
        if refuse { throw URLError(.userAuthenticationRequired) }
        files[key] = try Data(contentsOf:url)
        if let mutate { try Data("changed".utf8).write(to:mutate); self.mutate = nil }
        return key
    }
    func metadata(_ id: String) throws -> RemoteMetadata {
        guard let data = files[id] else { throw URLError(.fileDoesNotExist) }
        return RemoteMetadata(size:Int64(data.count),sha256:corrupt ? String(repeating:"0",count:64) : nil)
    }
    func download(_ id: String,to url: URL) throws {
        guard let data = files[id] else { throw URLError(.fileDoesNotExist) }
        try (corrupt ? Data([0]) : data).write(to:url,options:.withoutOverwriting)
    }
    func recovery() throws -> RecoveryManifest {
        let entry = try #require(files.first { $0.key.hasPrefix("manifest-") })
        return try JSONDecoder().decode(RecoveryManifest.self,from:entry.value)
    }
}
private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
    return url
}
@Test func verifiedProjectRoundTripFromCloudManifest() async throws {
    let root = try directory(), out = try directory(), catalog = try directory()
    defer { for dir in [root,out,catalog] { try? FileManager.default.removeItem(at:dir) } }
    let empty = root.appendingPathComponent("Empty")
    try FileManager.default.createDirectory(at:empty,withIntermediateDirectories:false)
    let mix = root.appendingPathComponent("mix.wav")
    try Data([0,1,3,255]).write(to:mix)
    let drive = MemoryDrive(), engine = ArchiveEngine(service:drive)
    let m = try await engine.archive(root,operation:UUID(),parent:"p",manifestParent:"m",catalog:catalog)
    let imported = try await drive.recovery()
    #expect(imported.id == m.id)
    try await engine.restore(imported,into:out)
    let restored = out.appendingPathComponent(m.name)
    #expect(try checksum(restored.appendingPathComponent("mix.wav")) == checksum(mix))
    #expect(FileManager.default.fileExists(atPath:restored.appendingPathComponent("Empty").path))
    await #expect(throws:(any Error).self) { try await engine.restore(imported,into:out) }
    #expect(try checksum(restored.appendingPathComponent("mix.wav")) == checksum(mix))
    await drive.damage()
    try FileManager.default.removeItem(at:restored)
    await #expect(throws:(any Error).self) { try await engine.restore(imported,into:out) }
    #expect(try FileManager.default.contentsOfDirectory(atPath:out.path).isEmpty)
}
@Test(arguments:["checksum","changed","denied"]) func failedArchiveRetainsSource(_ mode: String) async throws {
    let dir = try directory(), catalog = try directory()
    defer { for url in [dir,catalog] { try? FileManager.default.removeItem(at:url) } }
    let file = dir.appendingPathComponent("recording")
    try Data([7]).write(to:file)
    let drive = MemoryDrive()
    switch mode { case "checksum": await drive.damage(); case "changed": await drive.fail(file); default: await drive.deny() }
    await #expect(throws:(any Error).self) { try await ArchiveEngine(service:drive).archive(file,operation:UUID(),parent:"p",manifestParent:"m",catalog:catalog) }
    #expect(FileManager.default.fileExists(atPath:file.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath:catalog.path).isEmpty)
}
@Test func rejectEscapingManifest() throws {
    let m = RecoveryManifest(id:UUID(),name:"song",version:1,original:"/unused",parent:"p",archived:Date(),members:[Member(path:[],size:0,modified:Date(),digest:nil),Member(path:[".."],size:0,modified:Date(),digest:nil)])
    #expect(throws:(any Error).self) { try m.validate() }
}
