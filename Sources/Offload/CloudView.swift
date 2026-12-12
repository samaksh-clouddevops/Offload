import SwiftUI
import OffloadCore

// All windows must stop displaying the previous account when any window disconnects.
@MainActor @Observable private final class CloudLibrary {
    static let shared = CloudLibrary()
    private let cloud = CloudWorkspace.shared
    private var opened = false
    private(set) var signedIn = false
    private(set) var catalog: BackupCatalog?
    private(set) var job: Task<Void, Never>?
    private(set) var progress: RestoreProgress?
    private(set) var saved: LocalSave?
    private(set) var retry: SaveReviewRequest?
    private(set) var status = ""
    private(set) var stale = true

    func open() {
        guard !opened else { return }
        opened = true
        run("Reading saved backups…") {
            try await self.reload()
            if self.signedIn { try await self.refresh() }
        }
    }

    private func reload() async throws {
        signedIn = try await cloud.connected()
        if signedIn { catalog = try await cloud.cachedCatalog() }
        else { catalog = nil; stale = true }
        if let saved, catalog?.versions.contains(saved.item) != true { self.saved = nil }
        if let retry, catalog?.versions.contains(retry.item) != true { self.retry = nil }
    }

    func refresh() async throws {
        status = "Refreshing Google Drive backups…"
        stale = true
        let skipped = try await cloud.recover()
        stale = skipped > 0
        status = skipped == 0 ? "Catalog refreshed." : "Skipped \(skipped) invalid or conflicting Drive records."
    }

    func save(_ item: BackupSummary, using plan: RestorePlan) {
        let label = plan.result == .identical ? "Verifying the local copy…" : "Preparing to save \(item.name)…"
        run(label) {
            let (events, continuation) = AsyncStream<RestoreProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let updates = Task { @MainActor in
                for await event in events {
                    guard !Task.isCancelled else { break }
                    self.progress = event
                }
            }
            defer {
                continuation.finish()
                updates.cancel()
                self.progress = nil
            }
            do {
                self.saved = try await self.cloud.saveLocally(item, using: plan) { event in
                    continuation.yield(event)
                }
            } catch {
                self.retry = SaveReviewRequest(item, retrying: plan)
                throw error
            }
        }
    }

    func repair(_ result: LocalSave) {
        run("Rechecking the local copy…", keeping: result) {
            self.saved = try await self.cloud.repairLocation(result)
            self.status = "Location repaired."
        }
    }

    func show(_ result: LocalSave, reveal: Bool) {
        do {
            try result.withAccess { url in
                if reveal { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                else if !NSWorkspace.shared.open(url) { status = "Couldn’t open this item. Try Reveal in Finder." }
            }
        } catch {
            status = error.localizedDescription
        }
    }

    func run(_ label: String, keeping result: LocalSave? = nil, operation: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        saved = result
        retry = nil
        status = label
        job = Task {
            defer { job = nil }
            do {
                try await operation()
                if status == label { status = "" }
            } catch {
                if error is URLError { stale = true }
                status = Task.isCancelled || error is CancellationError ? "Cancelled." : error.localizedDescription
            }
            // A successful login may have been followed by a failed or cancelled refresh.
            do { try await reload() }
            catch { catalog = nil; retry = nil; stale = true; status = error.localizedDescription }
        }
    }
}

struct CloudView: View {
    @State private var setup = false
    @State private var review: SaveReviewRequest?
    @State private var clientID = ""
    @State private var clientSecret = ""
    private let library = CloudLibrary.shared
    private let cloud = CloudWorkspace.shared

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Back up file contents to Google Drive. Save Locally checks the destination first and never replaces an existing item.").foregroundStyle(.secondary)
            Text("Folders include hidden files. Plugins, external dependencies, extended attributes and permissions require a separate backup.").font(.callout)
            if let catalog = library.catalog {
                Label(catalog.accountLabel, systemImage: "person.crop.circle").font(.headline)
                Text("Last complete refresh: \(catalog.lastRefresh?.formatted() ?? "Not yet refreshed") · Catalog records do not guarantee current file availability.")
                    .font(.caption).foregroundStyle(.secondary)
                if library.stale {
                    Label("Cached records only. Drive changes may be missing.", systemImage: "clock")
                        .foregroundStyle(.orange)
                }
                if catalog.unreadable > 0 {
                    Text("Skipped \(catalog.unreadable) unreadable local records.").foregroundStyle(.orange)
                }
            }
            HStack {
                if library.signedIn {
                    Button("Archive File or Folder…") {
                        if let url = choose(files:true,folders:true,prompt:"Archive to Drive") { library.run("Archiving and verifying…") { try await cloud.archive(url) } }
                    }
                    Button("Refresh Catalog") { library.run("Connecting…") { try await library.refresh() } }
                    Button("Disconnect") { library.run("Disconnecting…") { try await cloud.disconnect() } }
                } else {
                    Button("Sign in with Google") {
                        library.run("Complete sign-in in your browser…") {
                            guard try await cloud.configured() else { setup = true; return }
                            try await cloud.connect()
                            try await library.refresh()
                        }
                    }.buttonStyle(.borderedProminent)
                    Button("Configure Google client…") { setup = true }
                }
            }.disabled(library.job != nil)
            transferStatus
            if library.catalog?.versions.isEmpty == true && library.job == nil {
                Text("No saved backups for this account. Archive an item or refresh the catalog.")
            }
            List(library.catalog?.versions ?? []) { item in
                HStack {
                    Image(systemName: item.isFolder ? "folder" : "doc")
                    VStack(alignment:.leading) {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Text("\(item.archived.formatted()) · \(bytes(item.bytes)) · \(item.fileCount) \(item.fileCount == 1 ? "file" : "files")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Save Locally…") { review = SaveReviewRequest(item) }.disabled(!library.signedIn || library.job != nil)
                }
            }
        }.sheet(item: $review) { request in
            RestoreReview(request: request, busy: library.job != nil) { plan in
                library.save(request.item, using: plan)
            }
        }.onChange(of: library.catalog?.versions) { _, versions in
            if let review, versions?.contains(review.item) != true { self.review = nil }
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
                        library.run("Opening Google sign-in…") {
                            try await cloud.configure(id:id,secret:secret)
                            try await cloud.connect()
                            try await library.refresh()
                        }
                    }.disabled(clientID.isEmpty || clientSecret.isEmpty).keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width:440).onDisappear { clientSecret = "" }
        }.onAppear { library.open() }
    }
    @ViewBuilder private var transferStatus: some View {
        if let job = library.job {
            HStack {
                if let progress = library.progress {
                    VStack(alignment: .leading, spacing: 5) {
                        let phase = switch progress.phase {
                        case .downloading: "Downloading"
                        case .verifying: "Verifying"
                        case .saving: "Saving"
                        }
                        Text("\(phase): \(progress.path)").lineLimit(1).truncationMode(.middle)
                        ProgressView(value: progress.fraction)
                        Text("\(bytes(progress.downloadedBytes)) of \(bytes(progress.totalBytes)) downloaded · \(progress.verifiedFiles) of \(progress.totalFiles) files verified")
                            .font(.caption).monospacedDigit()
                    }
                } else {
                    ProgressView().controlSize(.small)
                    Text(library.status)
                }
                Button("Cancel") { job.cancel() }
            }
        } else {
            if let saved = library.saved {
                Label(saved.alreadyLocal ? "Already on This Mac" : "Saved to", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(saved.url.path).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                if saved.needsRepair {
                    Text("The copy is on disk, but Offload couldn’t remember its location. Repair checks it without downloading again.")
                        .foregroundStyle(.orange)
                }
                HStack {
                    Button("Open") { library.show(saved, reveal: false) }
                    Button("Reveal in Finder") { library.show(saved, reveal: true) }
                    if saved.needsRepair { Button("Repair Location") { library.repair(saved) } }
                }
            }
            if !library.status.isEmpty { Text(library.status).foregroundStyle(.secondary) }
            if let retry = library.retry {
                Button("Review and Retry…") { review = retry }
            }
        }
    }

    func choose(files: Bool,folders: Bool,prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = files; panel.canChooseDirectories = folders; panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }
}
