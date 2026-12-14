import Foundation
import CryptoKit

struct DriveAccount: Codable, Equatable, Sendable {
    let key: String
    let label: String
    var available: Int64?

    init(permissionID: String, label: String?) throws {
        try require(!permissionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "Google Drive did not identify this account. Reconnect and try again.")
        // Use the stable permission ID, not a mutable display name or email, for local storage.
        key = SHA256.hash(data: Data(permissionID.utf8)).map { String(format: "%02x", $0) }.joined()
        if let label, !label.isEmpty { self.label = label }
        else { self.label = "Google Drive · \(key.prefix(8))" }
    }
}

struct DriveQuota: Decodable {
    let limit: String?
    let usage: String?
    var available: Int64? {
        guard let limit = limit.flatMap(Int64.init), let usage = usage.flatMap(Int64.init),
              limit >= 0, usage >= 0 else { return nil }
        return max(0, limit - usage)
    }
}

private struct DriveItem: Decodable {
    let id: String
    let size: String?
    let sha256Checksum: String?
    let trashed: Bool?
    let ownedByMe: Bool?
    let parents: [String]?
    let appProperties: [String: String]?

    func matches(parent: String, key: String) -> Bool {
        ownedByMe == true && trashed == false && parents == [parent] && appProperties?["offloadKey"] == key
    }
}
private struct DriveList: Decodable { let files: [DriveItem]; let nextPageToken: String? }

private final class DriveDownloadProgress: NSObject, URLSessionDownloadDelegate {
    let report: @Sendable (Int64) -> Void
    init(report: @escaping @Sendable (Int64) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
        report(totalBytesWritten)
    }

    // The async download API, not this delegate, owns the temporary URL.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

actor Drive: RecoverySource {
    let login: GoogleLogin
    private var uploadAccount: DriveAccount?
    private let transport: URLSession
    private let tokenProvider: @Sendable (Bool) async throws -> String
    private let loadSession: @Sendable (String) throws -> Data?
    private let saveSession: @Sendable (String,Data) throws -> Void
    private let clearSession: @Sendable (String) throws -> Void
    init(transport: URLSession = .shared, token: (@Sendable (Bool) async throws -> String)? = nil,
         load: @escaping @Sendable (String) throws -> Data? = Vault.read,
         save: @escaping @Sendable (String,Data) throws -> Void = Vault.write,
         clear: @escaping @Sendable (String) throws -> Void = Vault.remove) {
        let login = GoogleLogin()
        self.login = login
        self.transport = transport
        tokenProvider = token ?? { try await login.token(refresh:$0) }
        loadSession = load; saveSession = save; clearSession = clear
    }
    private let api = "https://www.googleapis.com/drive/v3/files"
    func account() async throws -> DriveAccount {
        struct About: Decodable {
            struct User: Decodable {
                let permissionId: String
                let emailAddress: String?
                let displayName: String?
            }
            let user: User
            let storageQuota: DriveQuota?
        }
        uploadAccount = nil
        let url = URL(string: "https://www.googleapis.com/drive/v3/about")!.appending(queryItems: [
            URLQueryItem(name: "fields", value: "user(permissionId,emailAddress,displayName),storageQuota(limit,usage)")
        ])
        let (data, _) = try await send(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        let about = try JSONDecoder().decode(About.self, from: data)
        let user = about.user
        var account = try DriveAccount(permissionID: user.permissionId, label: user.emailAddress ?? user.displayName)
        account.available = about.storageQuota?.available
        uploadAccount = account
        return account
    }
    func list(query: String) async throws -> [String] {
        var result = [String](), next: String?
        repeat {
            var components = URLComponents(string:api)!
            components.queryItems = [URLQueryItem(name:"q",value:"trashed=false and "+query),URLQueryItem(name:"fields",value:"nextPageToken,files(id)"),URLQueryItem(name:"pageSize",value:"100")]
            if let next { components.queryItems?.append(URLQueryItem(name:"pageToken",value:next)) }
            let (data,_) = try await send(URLRequest(url:components.url!, cachePolicy: .reloadIgnoringLocalCacheData))
            let list = try JSONDecoder().decode(DriveList.self,from:data)
            result += list.files.map(\.id)
            next = list.nextPageToken
        } while next != nil
        return result
    }
    func folder(tag: String, name: String, parent: String?) async throws -> String {
        try await resolveFolder(tag: tag, name: name, parent: parent).id
    }
    func resolveFolder(tag: String, name: String, parent: String?) async throws -> (id: String, created: Bool) {
        let filter = "'me' in owners and mimeType='application/vnd.google-apps.folder' and appProperties has { key='offloadRole' and value='\(tag)' }"
        let ids = try await list(query:filter+(parent.map { " and '\($0)' in parents" } ?? ""))
        if let first = ids.first { return (first, false) }
        var body: [String:Any] = ["name":name,"mimeType":"application/vnd.google-apps.folder","appProperties":["offloadRole":tag]]
        if let parent { body["parents"] = [parent] }
        var req = URLRequest(url:URL(string:api)!)
        req.httpMethod = "POST"
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject:body)
        let (data,_) = try await send(req)
        return (try JSONDecoder().decode(DriveItem.self,from:data).id, true)
    }
    private func send(_ request: URLRequest, allow: [Int] = []) async throws -> (Data,HTTPURLResponse) {
        // Only replay reads here. The resumable PUT loop probes Drive before replaying any bytes.
        guard request.httpMethod == "GET" else { return try await sendOnce(request, allow: allow) }
        return try await retryRead { try await self.sendOnce(request, allow: allow) }
    }
    private func retryRead<T: Sendable>(_ action: () async throws -> T) async throws -> T {
        var retries = 0
        while true {
            try Task.checkCancellation()
            do { return try await action() }
            catch let error as URLError where retries < 2 && [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code) {
                retries += 1
                try await Task.sleep(for: .seconds(1 << retries))
            }
        }
    }
    private func sendOnce(_ request: URLRequest, allow: [Int]) async throws -> (Data,HTTPURLResponse) {
        for attempt in 0...1 {
            var req = request
            req.setValue("Bearer "+(try await tokenProvider(attempt == 1)),forHTTPHeaderField:"Authorization")
            let (data,response) = try await transport.data(for:req)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 401 && attempt == 0 { continue }
            if http.statusCode == 401 { throw URLError(.userAuthenticationRequired) }
            if req.httpMethod == "GET" && [429, 500, 502, 503, 504].contains(http.statusCode) { throw URLError(.networkConnectionLost) }
            try require((200..<300).contains(http.statusCode) || allow.contains(http.statusCode),"Drive returned HTTP \(http.statusCode). Retry after checking your connection, account and quota.")
            return (data,http)
        }
        throw URLError(.userAuthenticationRequired)
    }
    private func itemURL(_ id: String) throws -> URL {
        try require(!id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 },"Invalid Drive file ID.")
        return URL(string:api+"/"+id)!
    }

    func organizationMetadata(_ id: String) async throws -> (OrganizationMetadata, String?)? {
        let url = try itemURL(id).appending(queryItems: [URLQueryItem(name: "fields", value: OrganizationMetadata.fields)])
        let (data, response) = try await send(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData), allow: [403, 404])
        guard response.statusCode == 200 else { return nil }
        let file = try JSONDecoder().decode(OrganizationMetadata.self, from: data)
        try require(file.id == id || id == "root", "Drive returned an unexpected item.")
        return (file, response.value(forHTTPHeaderField: "ETag"))
    }

    // Read immediate names for collision and project checks, not as implicit move grants.
    func organizationNames(_ folder: String) async throws -> Set<String> {
        struct Page: Decodable {
            struct Child: Decodable { let name: String }
            let files: [Child]
            let nextPageToken: String?
            let incompleteSearch: Bool?
        }
        _ = try itemURL(folder)
        var names = Set<String>(), next: String?, seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            var fields = [URLQueryItem(name: "q", value: "trashed=false and '\(folder)' in parents"),
                          URLQueryItem(name: "fields", value: "nextPageToken,incompleteSearch,files(name)"),
                          URLQueryItem(name: "pageSize", value: "1000")]
            if let next { fields.append(URLQueryItem(name: "pageToken", value: next)) }
            let request = URLRequest(url: URL(string: api)!.appending(queryItems: fields), cachePolicy: .reloadIgnoringLocalCacheData)
            let (data, _) = try await send(request)
            let page = try JSONDecoder().decode(Page.self, from: data)
            try require(page.incompleteSearch != true, "Drive could not finish checking the authorized folder.")
            names.formUnion(page.files.map(\.name)); next = page.nextPageToken
            if let next { try require(seen.insert(next).inserted, "Drive returned a repeated page.") }
        } while next != nil
        return names
    }

    func changeOrganizationParent(_ item: OrganizationItem, from: String, to: String, account: String,
                                  protected: Set<String>) async throws {
        guard OrganizationPlan.writesEnabled, try await self.account().key == account else { throw OrganizationPlan.Problem.wrongAccount }
        guard let (file, tag) = try await organizationMetadata(item.id), let tag, tag.count > 2,
              tag.first == "\"", tag.last == "\"", !tag.dropFirst().dropLast().contains("\""),
              file.parent == from, file.item(access: file.access(protected: protected)) == item,
              item.access == .movable, DriveSelection.valid(from), DriveSelection.valid(to) else { throw OrganizationPlan.Problem.stale }
        let url = try itemURL(item.id).appending(queryItems: [URLQueryItem(name: "addParents", value: to),
            URLQueryItem(name: "removeParents", value: from), URLQueryItem(name: "fields", value: "id,parents")])
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue(tag, forHTTPHeaderField: "If-Match")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        try Task.checkCancellation()
        let (_, response) = try await send(request, allow: [403, 404, 409, 412])
        guard response.statusCode == 200 else { throw OrganizationPlan.Problem.stale }
    }

    /// Called only for a fresh operation folder. Never replay a copy POST after
    /// an ambiguous failure: the next invocation searches by the new member key.
    func copyMember(_ source: FolderCopySource, name: String, key: String, parent: String) async throws -> UploadReceipt? {
        try Task.checkCancellation()
        guard let account = uploadAccount else { throw ArchiveFailure.reason("Verify the Drive account before copying.") }
        _ = try itemURL(parent)
        try require(parent != source.parent && source.key != key, "Choose a new backup version.")
        let url = try itemURL(source.id)
        let fields = [URLQueryItem(name: "fields", value: "id,size,sha256Checksum,trashed,ownedByMe,parents,appProperties")]
        let lookup = URLRequest(url: url.appending(queryItems: fields), cachePolicy: .reloadIgnoringLocalCacheData)
        let (data, response) = try await send(lookup, allow: [404])
        guard response.statusCode != 404 else { return nil }
        let original = try JSONDecoder().decode(DriveItem.self, from: data)
        guard original.id == source.id, original.matches(parent: source.parent, key: source.key),
              original.size.flatMap(Int64.init) == source.size,
              original.sha256Checksum?.lowercased() == source.digest else { return nil }

        var request = URLRequest(url: url.appendingPathComponent("copy").appending(queryItems: fields))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let tag = response.value(forHTTPHeaderField: "ETag"), tag.hasPrefix("\""), tag.hasSuffix("\"") {
            request.setValue(tag, forHTTPHeaderField: "If-Match")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "parents": [parent],
                                                                       "appProperties": ["offloadKey": key]])
        try Task.checkCancellation()
        try require(uploadAccount?.key == account.key, "Google account changed.")
        let (result, status) = try await send(request, allow: [404, 412])
        guard status.statusCode != 404 && status.statusCode != 412 else { return nil }
        let copy = try JSONDecoder().decode(DriveItem.self, from: result)
        _ = try itemURL(copy.id)
        try require(copy.id != source.id && copy.matches(parent: parent, key: key), "Drive returned an unexpected backup copy.")
        let metadata = copy.size.flatMap(Int64.init).map { RemoteMetadata(size: $0, sha256: copy.sha256Checksum) }
        return UploadReceipt(id: copy.id, metadata: metadata)
    }

    func metadata(_ id: String) async throws -> RemoteMetadata {
        let url = try itemURL(id).appending(queryItems:[URLQueryItem(name:"fields",value:"id,size,sha256Checksum,trashed")])
        let (data,response) = try await send(URLRequest(url:url, cachePolicy: .reloadIgnoringLocalCacheData), allow: [404])
        if response.statusCode == 404 { throw URLError(.fileDoesNotExist) }
        let item = try JSONDecoder().decode(DriveItem.self,from:data)
        if item.trashed == true { throw URLError(.fileDoesNotExist) }
        guard item.trashed == false, let size = item.size.flatMap(Int64.init) else { throw ArchiveFailure.reason("Cloud file is unavailable.") }
        return RemoteMetadata(size:size,sha256:item.sha256Checksum)
    }
    func download(_ id: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await retryRead { try await self.downloadOnce(id, to: url, progress: progress) }
    }
    private func downloadOnce(_ id: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let remote = try itemURL(id).appending(queryItems:[URLQueryItem(name:"alt",value:"media")])
        for attempt in 0...1 {
            try Task.checkCancellation()
            var req = URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData)
            req.setValue("Bearer "+(try await tokenProvider(attempt == 1)),forHTTPHeaderField:"Authorization")
            // A retry starts a new temporary file, not a continuation of the last one.
            progress(0)
            let (temp,response) = try await transport.download(for: req, delegate: DriveDownloadProgress(report: progress))
            defer { try? FileManager.default.removeItem(at:temp) }
            try Task.checkCancellation()
            let status = (response as? HTTPURLResponse)?.statusCode
            if let status, [429, 500, 502, 503, 504].contains(status) { throw URLError(.networkConnectionLost) }
            if status == 401 && attempt == 0 { continue }
            if status == 401 { throw URLError(.userAuthenticationRequired) }
            try require(status != 404, "Drive could not find this file. Refresh the catalog or choose another version.")
            try require(status == 200, "Drive download failed. Check your account and connection, then retry.")
            try FileManager.default.copyItem(at:temp,to:url)
            return
        }
        throw URLError(.userAuthenticationRequired)
    }
    func upload(_ url: URL,name: String,key: String,parent: String) async throws -> String {
        try await upload(url, name: name, key: key, parent: parent, resuming: { _ in }, acknowledged: { _ in })
    }
    func upload(_ url: URL, name: String, key: String, parent: String,
                resuming: @escaping @Sendable (Int64) -> Void,
                acknowledged: @escaping @Sendable (Int64) -> Void) async throws -> String {
        try await uploadReceipt(url, name: name, key: key, parent: parent, parentWasCreated: false,
                                resuming: resuming, acknowledged: acknowledged).id
    }
    func uploadReceipt(_ url: URL, name: String, key: String, parent: String, parentWasCreated: Bool,
                       resuming: @escaping @Sendable (Int64) -> Void,
                       acknowledged: @escaping @Sendable (Int64) -> Void) async throws -> UploadReceipt {
        try Task.checkCancellation()
        guard let account = uploadAccount else { throw ArchiveFailure.reason("Verify the Drive account before uploading.") }
        _ = try itemURL(parent)
        // A folder created by this invocation cannot contain a previous attempt. Never
        // persist this shortcut: retries must rediscover completed files and sessions.
        if !parentWasCreated {
            let existing = try await list(query:"'me' in owners and '\(parent)' in parents and appProperties has { key='offloadKey' and value='\(key)' }")
            if let id = existing.first { return UploadReceipt(id: id, metadata: nil) }
        }
        let slot = "session-\(account.key)-\(parent)-\(key)"
        guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize else { throw CocoaError(.fileReadUnknown) }
        let saved = parentWasCreated ? nil : try loadSession(slot)
        var session = saved.flatMap { String(data:$0,encoding:.utf8) }.flatMap(URL.init(string:))
        var probe = session != nil
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var offset = 0, readOffset = 0, retries = 0
        var chunks = UploadChunks()
        while true {
            try Task.checkCancellation()
            if session == nil {
                var req = URLRequest(url:URL(string:"https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,size,sha256Checksum,trashed")!)
                req.httpMethod = "POST"
                req.setValue("application/json",forHTTPHeaderField:"Content-Type")
                req.setValue(String(size),forHTTPHeaderField:"X-Upload-Content-Length")
                req.httpBody = try JSONSerialization.data(withJSONObject:["name":name,"parents":[parent],"appProperties":["offloadKey":key]])
                let (_,response) = try await send(req)
                guard let location = response.value(forHTTPHeaderField:"Location"), let endpoint = URL(string:location), endpoint.scheme == "https", endpoint.host == "www.googleapis.com" else { throw URLError(.badServerResponse) }
                try saveSession(slot,Data(location.utf8))
                session = endpoint
                probe = false
                offset = 0
            }
            var req = URLRequest(url:session!)
            req.httpMethod = "PUT"
            req.setValue("application/octet-stream",forHTTPHeaderField:"Content-Type")
            let length = probe ? 0 : chunks.length(remaining: size - offset)
            if probe {
                req.setValue("bytes */\(size)",forHTTPHeaderField:"Content-Range")
                req.httpBody = Data()
            } else if size == 0 {
                req.httpBody = Data()
            } else {
                if readOffset != offset { try file.seek(toOffset: UInt64(offset)) }
                guard length > 0, let chunk = try file.read(upToCount:length), chunk.count == length else { throw ArchiveFailure.reason("Source changed while reading a chunk.") }
                readOffset = offset + length
                req.httpBody = chunk
                req.setValue("bytes \(offset)-\(offset+length-1)/\(size)",forHTTPHeaderField:"Content-Range")
            }
            do {
                try Task.checkCancellation()
                let start = ProcessInfo.processInfo.systemUptime
                let (data,http) = try await send(req,allow:[308,404,410,429,500,502,503,504])
                switch http.statusCode {
                case 200,201:
                    let item = try JSONDecoder().decode(DriveItem.self,from:data)
                    _ = try itemURL(item.id)
                    try clearSession(slot)
                    try require(item.trashed != true, "Uploaded Drive file is in the Trash.")
                    // A probe can return an old completion. In that case, or for an
                    // incomplete response, fetch current metadata before verification.
                    if !probe, item.trashed == false, let count = item.size.flatMap(Int64.init),
                       let digest = item.sha256Checksum {
                        return UploadReceipt(id: item.id, metadata: RemoteMetadata(size: count, sha256: digest))
                    }
                    return UploadReceipt(id: item.id, metadata: nil)
                case 404,410:
                    try clearSession(slot)
                    throw ArchiveFailure.reason("Upload session expired. Retry to start a fresh session.")
                case 308:
                    let range = http.value(forHTTPHeaderField:"Range")
                    let end = range?.split(separator:"-").last.flatMap { Int($0) } ?? -1
                    try require(end >= -1 && end < size && (probe || (end + 1 > offset && end + 1 <= readOffset)),
                                "Drive acknowledged an invalid byte range.")
                    if !probe {
                        chunks.acknowledge(bytes: end + 1 - offset, seconds: ProcessInfo.processInfo.systemUptime - start)
                    }
                    offset = end+1
                    if probe { resuming(Int64(offset)) } else { acknowledged(Int64(offset)) }
                    probe = false
                default: throw URLError(.networkConnectionLost)
                }
            } catch let error as URLError where retries < 4 && error.code != .cancelled {
                if !probe { chunks.backOff() }
                retries += 1; probe = true
                try await Task.sleep(for:.seconds(1 << retries))
            }
        }
    }
}
