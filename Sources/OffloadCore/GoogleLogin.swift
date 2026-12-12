import Foundation
import AppKit
import Security
import CryptoKit
import Darwin

enum Vault {
    enum Operation: String { case read, add, update, remove }
    struct Failure: LocalizedError {
        let operation: Operation
        let status: OSStatus
        var errorDescription: String? {
            let guidance: String = switch status {
            case errSecInteractionNotAllowed, errSecNotAvailable: "Unlock your login keychain and retry in the foreground."
            case errSecUserCanceled: "Access was cancelled. Retry when you are ready."
            case errSecAuthFailed, errSecMissingEntitlement: "Check the app’s signing identity and Keychain access, then retry."
            case errSecDecode: "The saved item could not be decoded. Check your login keychain before reconnecting."
            default: "Check Keychain access and retry."
            }
            return "Keychain \(operation.rawValue) failed (OSStatus \(status)). \(guidance)"
        }
    }
    static func check(_ status: OSStatus, _ operation: Operation) throws {
        guard status == errSecSuccess else { throw Failure(operation: operation, status: status) }
    }
    static func query(_ name: String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"local.offload.drive.v1",kSecAttrAccount as String:name]
    }
    static func read(_ name: String) throws -> Data? {
        var q = query(name)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&item)
        if status == errSecItemNotFound { return nil }
        try check(status, .read)
        guard let data = item as? Data else { throw Failure(operation: .read, status: errSecDecode) }
        return data
    }
    static func write(_ name: String,_ data: Data) throws {
        var q = query(name)
        let attrs = [kSecValueData as String:data]
        let result = SecItemUpdate(q as CFDictionary,attrs as CFDictionary)
        if result == errSecItemNotFound {
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            try check(SecItemAdd(q as CFDictionary,nil), .add)
        } else { try check(result, .update) }
    }
    static func remove(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        if status != errSecItemNotFound { try check(status, .remove) }
    }
}
private func base64url(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
}
private struct DesktopConfig: Decodable {
    struct Client: Codable { let client_id: String; let client_secret: String }
    let installed: Client
}
private struct Login: Codable {
    let client: DesktopConfig.Client
    let refresh: String
    // Optional for existing grants. A new sign-in never inherits the last account's catalog.
    var account: DriveAccount? = nil
}
private struct Tokens: Decodable { let access_token: String; let refresh_token: String?; let expires_in: Double }

actor GoogleLogin {
    private var access: (String,Date)?
    static func cachedAccount() throws -> DriveAccount? {
        guard let data = try Vault.read("login") else { return nil }
        return try JSONDecoder().decode(Login.self, from: data).account
    }
    func remember(_ account: DriveAccount) throws {
        guard let data = try Vault.read("login") else { throw ArchiveFailure.reason("Connect Google Drive first.") }
        var login = try JSONDecoder().decode(Login.self, from: data)
        if let previous = login.account {
            try require(previous.key == account.key, "Google account changed. Disconnect and sign in again.")
        }
        guard login.account != account else { return }
        login.account = account
        try Vault.write("login", try JSONEncoder().encode(login))
    }
    func disconnect() throws {
        if let data = try Vault.read("login") {
            let login = try JSONDecoder().decode(Login.self,from:data)
            try Vault.write("desktop-client",try JSONEncoder().encode(login.client))
        }
        try Vault.remove("login")
        access = nil
    }
    private func exchange(_ fields: [String:String]) async throws -> Tokens {
        var request = URLRequest(url:URL(string:"https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-._~"))
        request.httpBody = Data(fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters:allowed) ?? "")" }.joined(separator:"&").utf8)
        let (data,response) = try await URLSession.shared.data(for:request)
        try require((response as? HTTPURLResponse)?.statusCode == 200,"Google rejected the token request. Reconnect your account.")
        return try JSONDecoder().decode(Tokens.self,from:data)
    }
    func token(refresh: Bool = false) async throws -> String {
        if !refresh, let access, access.1 > Date() { return access.0 }
        guard let data = try Vault.read("login") else { throw ArchiveFailure.reason("Connect Google Drive first.") }
        let login = try JSONDecoder().decode(Login.self,from:data)
        let t = try await exchange(["client_id":login.client.client_id,"client_secret":login.client.client_secret,"refresh_token":login.refresh,"grant_type":"refresh_token"])
        access = (t.access_token,Date().addingTimeInterval(t.expires_in-60))
        return t.access_token
    }
    func configure(id: String, secret: String) throws {
        let client = DesktopConfig.Client(client_id:id.trimmingCharacters(in:.whitespacesAndNewlines),client_secret:secret.trimmingCharacters(in:.whitespacesAndNewlines))
        try require(client.client_id.hasSuffix(".apps.googleusercontent.com") && !client.client_secret.isEmpty,"Enter the client ID and secret from a Google Desktop app OAuth client.")
        try Vault.write("desktop-client",try JSONEncoder().encode(client))
    }
    func connect() async throws {
        let client: DesktopConfig.Client
        if let data = try Vault.read("desktop-client") {
            client = try JSONDecoder().decode(DesktopConfig.Client.self,from:data)
        } else if let url = Bundle.main.url(forResource:"GoogleDesktopClient",withExtension:"json") {
            client = try JSONDecoder().decode(DesktopConfig.self,from:Data(contentsOf:url)).installed
        } else { throw ArchiveFailure.reason("Set up a Google Desktop OAuth client first.") }
        let verifier = base64url(Data(SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) }))
        let state = UUID().uuidString
        let socketFD = socket(AF_INET,SOCK_STREAM,0)
        try require(socketFD >= 0,"Cannot open loopback listener.")
        defer { close(socketFD) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(addr.sin_len)
        let bound = withUnsafeMutablePointer(to:&addr) { ptr in ptr.withMemoryRebound(to:sockaddr.self,capacity:1) {
            bind(socketFD,$0,length) == 0 && getsockname(socketFD,$0,&length) == 0
        } }
        try require(bound && listen(socketFD,4) == 0,"Cannot listen on the loopback interface.")
        let redirect = "http://127.0.0.1:\(UInt16(bigEndian:addr.sin_port))/callback"
        var auth = URLComponents(string:"https://accounts.google.com/o/oauth2/v2/auth")!
        let params = ["client_id":client.client_id,"redirect_uri":redirect,"response_type":"code","scope":"https://www.googleapis.com/auth/drive.file","access_type":"offline","prompt":"consent","state":state,"code_challenge_method":"S256","code_challenge":base64url(Data(SHA256.hash(data:Data(verifier.utf8))))]
        auth.queryItems = params.map(URLQueryItem.init)
        let location = auth.url!
        try require(await MainActor.run { NSWorkspace.shared.open(location) },"Could not open your browser.")
        let code = try await Task.detached { try receiveCode(socketFD,state:state) }.value
        let t = try await exchange(["client_id":client.client_id,"client_secret":client.client_secret,"redirect_uri":redirect,"grant_type":"authorization_code","code_verifier":verifier,"code":code])
        guard let refresh = t.refresh_token else { throw ArchiveFailure.reason("Google did not return an offline grant.") }
        try Vault.write("login",try JSONEncoder().encode(Login(client:client,refresh:refresh)))
        access = (t.access_token,Date().addingTimeInterval(t.expires_in-60))
    }
}
private func receiveCode(_ fd: Int32,state: String) throws -> String {
    var event = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
    try require(poll(&event,1,180000) == 1,"Sign-in timed out.")
    let client = accept(fd,nil,nil)
    try require(client >= 0,"Sign-in connection failed.")
    defer { close(client) }
    var timeout = timeval(tv_sec:5,tv_usec:0)
    setsockopt(client,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
    var noSignal: Int32 = 1
    setsockopt(client,SOL_SOCKET,SO_NOSIGPIPE,&noSignal,socklen_t(MemoryLayout<Int32>.size))
    var buffer = [UInt8](repeating:0,count:2048), request = Data()
    while request.count < 16384 && request.range(of:Data("\r\n".utf8)) == nil {
        let count = recv(client,&buffer,buffer.count,0)
        try require(count > 0,"Incomplete callback.")
        request.append(contentsOf:buffer.prefix(count))
    }
    let words = String(decoding:request,as:UTF8.self).components(separatedBy:" ")
    guard words.count >= 3, words[0] == "GET", let url = URLComponents(string:words[1]), url.path == "/callback", url.queryItems?.first(where:{$0.name=="state"})?.value == state, let code = url.queryItems?.first(where:{$0.name=="code"})?.value else { throw ArchiveFailure.reason("Connection declined or callback invalid.") }
    let reply = "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: text/plain\r\n\r\nReturn to Offload to finish connecting."
    _ = reply.withCString { send(client,$0,strlen($0),0) }
    return code
}
