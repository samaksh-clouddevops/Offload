import SwiftUI
import OffloadCore

struct CloudView: View {
    @State private var setup = false
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var connected = false
    @State private var versions = [RecoveryManifest]()
    @State private var job: Task<Void,Never>?
    @State private var status = ""
    private let cloud = CloudWorkspace.shared

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Back up file contents to Google Drive. Offload checks each file and saves a recovery manifest. Restores require a destination with no existing item of the same name.").foregroundStyle(.secondary)
            Text("Folders include hidden files. Plugins, external dependencies, extended attributes and permissions require a separate backup.").font(.callout)
            HStack {
                if connected {
                    Button("Archive File or Folder…") {
                        if let url = choose(files:true,folders:true,prompt:"Archive to Drive") { run("Archiving and verifying…") { try await cloud.archive(url) } }
                    }
                    Button("Recover Catalog") { run("Reading cloud manifests…") { try await cloud.recover() } }
                    Button("Disconnect") { run("Disconnecting…") { try await cloud.disconnect() } }
                } else {
                    Button("Sign in with Google") {
                        Task {
                            do {
                                if try await cloud.configured() { signIn() } else { setup = true }
                            } catch { status = error.localizedDescription }
                        }
                    }.buttonStyle(.borderedProminent)
                    Button("Configure Google client…") { setup = true }
                }
            }.disabled(job != nil)
            if job != nil {
                HStack { ProgressView().controlSize(.small); Text(status); Button("Cancel") { job?.cancel() } }
            } else { Text(status).foregroundStyle(.secondary) }
            List(versions) { item in
                HStack {
                    VStack(alignment:.leading) { Text(item.name); Text(item.id.uuidString).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Restore…") {
                        if let folder = choose(files:false,folders:true,prompt:"Restore Here") { run("Restoring and checking file contents…") { try await cloud.restore(item,into:folder) } }
                    }.disabled(!connected || job != nil)
                }
            }
        }.sheet(isPresented:$setup) {
            VStack(alignment:.leading,spacing:14) {
                Text("Set up Google sign-in").font(.title2.bold())
                Text("This build needs a Desktop app OAuth client. Enter its details once, then continue to Google in your browser.")
                Link("Open Google Cloud clients",destination:URL(string:"https://console.cloud.google.com/auth/clients")!)
                TextField("Desktop client ID",text:$clientID)
                SecureField("Desktop client secret",text:$clientSecret)
                HStack {
                    Spacer()
                    Button("Cancel") { setup = false }
                    Button("Continue to Google") {
                        let id = clientID, secret = clientSecret
                        setup = false
                        run("Opening Google sign-in…") {
                            try await cloud.configure(id:id,secret:secret)
                            try await cloud.connect()
                        }
                    }.disabled(clientID.isEmpty || clientSecret.isEmpty).keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width:440).onDisappear { clientSecret = "" }
        }.task { do { try await reload() } catch { status = error.localizedDescription } }
    }
    func signIn() {
        run("Complete sign-in in your browser…") { try await cloud.connect() }
    }
    func reload() async throws {
        connected = try await cloud.connected()
        versions = try await cloud.versions()
    }
    func choose(files: Bool,folders: Bool,prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = files; panel.canChooseDirectories = folders; panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }
    func run(_ label: String, operation: @escaping @MainActor () async throws -> Void) {
        status = label
        job = Task {
            defer { job = nil }
            do { try await operation(); try await reload(); status = "Complete." }
            catch { status = error.localizedDescription }
        }
    }
}
