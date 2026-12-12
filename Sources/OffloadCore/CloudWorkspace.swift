import Foundation

public actor CloudWorkspace {
    public static let shared = CloudWorkspace()
    private let drive = Drive()
    private var busy = false
    private func begin() throws {
        try require(!busy,"Another cloud operation is running.")
        busy = true
    }
    private func catalog() throws -> URL {
        let directory = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("Offload/Recovery")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        return directory
    }
    public func connected() throws -> Bool { try Vault.read("login") != nil }
    public func configured() throws -> Bool {
        try Vault.read("desktop-client") != nil || Bundle.main.url(forResource:"GoogleDesktopClient",withExtension:"json") != nil
    }
    public func configure(id: String, secret: String) async throws {
        try begin(); defer { busy = false }
        try await drive.login.configure(id:id,secret:secret)
    }
    public func connect() async throws {
        try begin(); defer { busy = false }
        try await drive.login.connect()
    }
    public func disconnect() async throws {
        try begin(); defer { busy = false }
        try await drive.login.disconnect()
    }
    public func versions() throws -> [RecoveryManifest] {
        try FileManager.default.contentsOfDirectory(at:catalog(),includingPropertiesForKeys:nil).filter { $0.pathExtension == "json" }.map {
            let m = try JSONDecoder().decode(RecoveryManifest.self,from:Data(contentsOf:$0))
            try m.validate()
            return m
        }.sorted { $0.archived > $1.archived }
    }
    public func archive(_ url: URL) async throws {
        try begin(); defer { busy = false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let root = try await drive.folder(tag:"root",name:"Offload",parent:nil)
        let manifests = try await drive.folder(tag:"recovery",name:"_Recovery_Manifests_",parent:root)
        let dir = try catalog()
        let pending = dir.appendingPathComponent("pending.plist")
        var jobs = FileManager.default.fileExists(atPath:pending.path) ? try PropertyListDecoder().decode([String:UUID].self,from:Data(contentsOf:pending)) : [:]
        let key = root+"|"+url.path
        let operation = jobs[key] ?? UUID()
        jobs[key] = operation
        try PropertyListEncoder().encode(jobs).write(to:pending,options:.atomic)
        let parent = try await drive.folder(tag:operation.uuidString,name:url.lastPathComponent,parent:root)
        _ = try await ArchiveEngine(service:drive).archive(url,operation:operation,parent:parent,manifestParent:manifests,catalog:dir)
        jobs.removeValue(forKey:key)
        try PropertyListEncoder().encode(jobs).write(to:pending,options:.atomic)
    }
    public func recover() async throws {
        try begin(); defer { busy = false }
        let parents = try await drive.list(query:"appProperties has { key='offloadRole' and value='recovery' }")
        for parent in parents {
            let ids = try await drive.list(query:"'\(parent)' in parents")
            for id in ids {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at:temp) }
                let meta = try await drive.metadata(id)
                try require(meta.size <= 64*1024*1024,"Recovery manifest exceeds import limit.")
                try await drive.download(id,to:temp)
                if let digest = meta.sha256 { try require(try checksum(temp) == digest,"Damaged recovery manifest.") }
                let data = try Data(contentsOf:temp)
                let m = try JSONDecoder().decode(RecoveryManifest.self,from:data)
                try m.validate()
                let destination = try catalog().appendingPathComponent("\(m.id).json")
                if FileManager.default.fileExists(atPath:destination.path) { continue }
                try data.write(to:destination,options:.withoutOverwriting)
            }
        }
    }
    public func restore(_ m: RecoveryManifest, into folder: URL) async throws {
        try begin(); defer { busy = false }
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        try await ArchiveEngine(service:drive).restore(m,into:folder)
    }
}
