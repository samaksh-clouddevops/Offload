import SwiftUI
import OffloadCore

struct CloudView: View {
    @State private var upload: BackupSelection?
    @State private var history: UUID?
    @State private var selected: UUID?
    @State private var inventory = false
    @AppStorage("showOlderVersions") private var showOlder = false
    @State private var setup = false
    @State private var review: SaveReviewRequest?
    @State private var clientID = ""
    @State private var clientSecret = ""
    private let library = CloudLibrary.shared
    private let cloud = CloudWorkspace.shared

    private var versions: [BackupSummary] {
        let all = library.catalog?.versions ?? []
        if let history { return all.filter { ($0.series ?? $0.id) == history } }
        if showOlder { return all }
        var seen = Set<UUID>()
        return all.filter { item in
            guard let series = item.series else { return true }
            return seen.insert(series).inserted
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Only Offload-managed backups are shown, not your entire Google Drive. Backups keep local originals. Save Locally never replaces an existing item.").foregroundStyle(.secondary)
            Text("Folders include hidden files. Plugins, external dependencies, extended attributes and permissions require a separate backup.").font(.callout)
            if let catalog = library.catalog {
                Label(catalog.accountLabel, systemImage: "person.crop.circle").font(.headline)
                Text("Google storage available: \(catalog.available.map(bytes) ?? "Unknown")").font(.caption)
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
            ScrollView(.horizontal) { HStack {
                if library.signedIn {
                    Button("Save to Google Drive…") { upload = BackupSelection.choose() }.disabled(library.historyWarning != nil)
                    Button("Automatically Back Up…") { upload = BackupSelection.choose(automatic: true) }.disabled(library.historyWarning != nil)
                    Button("Refresh Catalog") { library.run("Connecting…") { try await library.refresh() } }
                    Button("Organization Preview…") { inventory = true }.disabled(library.catalog == nil)
                    Button("Disconnect") { library.run("Disconnecting…") { try await cloud.disconnect() } }
                } else if library.accountUnavailable {
                    Label("Could not read the saved account", systemImage: "exclamationmark.triangle")
                    Button("Retry Account Access") { library.retryAccount() }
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
            }.disabled(library.job != nil) }
            if let warning = library.historyWarning { Text(warning).foregroundStyle(.orange) }
            transferStatus
            if library.catalog?.versions.isEmpty == true && library.job == nil {
                Text("No saved backups for this account. Archive an item or refresh the catalog.")
            }
            if history != nil { Button("Back to Backups") { history = nil; selected = nil } }
            else if library.catalog != nil { Toggle("Show earlier versions", isOn: $showOlder) }
            List(versions, selection: $selected) { item in
                HStack {
                    Image(systemName: item.isFolder ? "folder" : "doc")
                    VStack(alignment:.leading) {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Text("\(item.archived.formatted()) · \(bytes(item.bytes)) · \(item.fileCount) \(item.fileCount == 1 ? "file" : "files")")
                            .font(.caption).foregroundStyle(.secondary)
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            let check = library.checks[item.id]
                            Text((check?.status(at: context.date) ?? .unknown).rawValue + (library.pins.contains(item.id) ? " · Pinned" : ""))
                                .font(.caption)
                        }
                        if let date = library.book?.checks[item.id] { Text("Drive verified: \(date.formatted())").font(.caption2) }
                        if library.pins.contains(item.id), library.checks[item.id]?.local != .identical {
                            Text("Pinned copy needs checking. Use Save Locally to review recovery.").foregroundStyle(.orange).font(.caption)
                        }
                    }
                    Spacer()
                    Menu("Version") {
                        Button("Check Contents") { library.verify([item]) }
                        Button("Version History") { selected = item.id; history = item.series ?? item.id }
                        Button(library.pins.contains(item.id) ? "Unpin" : "Keep on This Mac") { library.togglePin(item) }
                    }.fixedSize().disabled(library.job != nil)
                    Button("Save Locally…") { review = SaveReviewRequest(item) }.disabled(!library.signedIn || library.job != nil)
                }.tag(item.id)
            }
            if let item = versions.first(where: { $0.id == selected }) { versionDetails(item) }
        }.sheet(item: $upload) { BackupReview(selection: $0) }
        .focusedSceneValue(\.backupActions, backupActions)
        .sheet(isPresented: $inventory) { if let catalog = library.catalog { DrivePreview(catalog: catalog) } }
        .onChange(of: library.catalog?.accountKey) { history = nil; upload = nil; selected = nil; review = nil; inventory = false }
        .sheet(item: $review) { request in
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
    private var backupActions: BackupActions? {
        guard library.signedIn, library.job == nil, let item = versions.first(where: { $0.id == selected }) else { return nil }
        return BackupActions(save: { review = SaveReviewRequest(item) }, check: { library.verify([item]) })
    }

    private func versionDetails(_ item: BackupSummary) -> some View {
        let check = library.checks[item.id]
        let associated = library.transfers.last { $0.version == item.id && !$0.export && $0.state == .complete }
        return VStack(alignment: .leading, spacing: 5) {
            Text(item.name).font(.headline)
            Text("Last check: " + (check?.checked.formatted() ?? "Not checked"))
            Text("Last observed location: " + (check?.path ?? associated?.target ?? "Unknown"))
                .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
            if let rule = library.rules.first(where: { $0.id == associated?.schedule }) {
                Text(rule.paused ? "Schedule paused" : "Automatic backup every \(rule.minutes) minutes while running")
            }
        }.font(.callout)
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
                } else if let entry = library.transfers.first(where: { $0.state.active }) {
                    VStack(alignment: .leading) {
                        Text("\(entry.state.rawValue.capitalized): \(entry.detail)").lineLimit(1)
                        ProgressView(value: Double(entry.bytes), total: Double(max(1, entry.total)))
                        Text("\(bytes(entry.bytes)) of \(bytes(entry.total)) · See Transfers").font(.caption)
                    }
                } else {
                    ProgressView().controlSize(.small)
                    Text(library.status)
                }
                Button(job.isCancelled ? "Cancelling…" : "Cancel") { job.cancel() }.disabled(job.isCancelled)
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

}
