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
        List(selection: $selected) {
          Section {
            if let catalog = library.catalog {
                dashboard(catalog)
                if library.stale {
                    Label("Cached records only. Drive changes may be missing.", systemImage: "clock")
                        .foregroundStyle(.orange)
                }
                if catalog.unreadable > 0 {
                    Text("Skipped \(catalog.unreadable) unreadable local records.").foregroundStyle(.orange)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Keep a copy on Google Drive", systemImage: "icloud.and.arrow.up").font(.title2.bold())
                    Text(library.accountUnavailable ? "Retry account access to see your saved backups." :
                         library.signedIn ? "Refresh the catalog to load your backups." :
                         "Sign in to choose files for backup or bring a saved copy back to this Mac. You can scan without signing in.")
                    Text("Only Offload backups appear here. Originals stay on this Mac.").foregroundStyle(.secondary)
                }.padding(16).guideSurface()
            }
            WorkspaceActionGroup {
                if library.signedIn {
                    Button("Back Up Files…", systemImage: "icloud.and.arrow.up") { upload = BackupSelection.choose() }
                        .workspaceButton(prominent: true).disabled(library.catalog == nil || library.historyWarning != nil)
                    Button("Refresh Catalog") { library.run("Connecting…") { try await library.refresh() } }.workspaceButton()
                    Menu("More") {
                        Button("Automatically Back Up…") { upload = BackupSelection.choose(automatic: true) }
                            .disabled(library.catalog == nil || library.historyWarning != nil)
                        Button("Organization Preview…") { inventory = true }.disabled(library.catalog == nil)
                        Divider()
                        Button("Disconnect") { library.run("Disconnecting…") { try await cloud.disconnect() } }
                    }.fixedSize()
                } else if library.accountUnavailable {
                    Label("Could not read the saved account", systemImage: "exclamationmark.triangle")
                    Button("Retry Account Access") { library.retryAccount() }.workspaceButton(prominent: true)
                } else {
                    Button("Sign in with Google") {
                        library.run("Complete sign-in in your browser…") {
                            guard try await cloud.configured() else { setup = true; return }
                            try await cloud.connect()
                            try await library.refresh()
                        }
                    }.workspaceButton(prominent: true)
                    Button("Configure Google client…") { setup = true }.workspaceButton()
                }
            }.disabled(library.job != nil)
            if let warning = library.historyWarning { Text(warning).foregroundStyle(.orange) }
            transferStatus
            if library.catalog?.versions.isEmpty == true && library.job == nil {
                Text("No backups listed. Choose Back Up Files to review your first copy, or refresh the catalog.")
            }
            if history != nil { Button("Back to Backups", systemImage: "chevron.backward") { history = nil; selected = nil }.workspaceButton() }
            else if library.catalog?.versions.isEmpty == false { Toggle("Show earlier versions", isOn: $showOlder) }
          }.selectionDisabled()
          Section(history == nil ? "Saved backups" : "Version history") {
            ForEach(versions) { item in
              VStack(alignment: .leading, spacing: 8) {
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
                    Button("Save Locally…", systemImage: "icloud.and.arrow.down") { review = SaveReviewRequest(item) }
                        .workspaceButton().disabled(!library.signedIn || library.job != nil)
                }
                if item.id == selected { Divider(); versionDetails(item) }
              }.tag(item.id).padding(.vertical, 4)
            }
          }
        }.listStyle(.inset).buttonStyle(.borderless)
        .sheet(item: $upload) { BackupReview(selection: $0) }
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
    private func dashboard(_ catalog: BackupCatalog) -> some View {
        let count = Set(catalog.versions.map { $0.series ?? $0.id }).count
        return VStack(alignment: .leading, spacing: 10) {
            Label(catalog.accountLabel, systemImage: "person.crop.circle").font(.title3.bold())
                .lineLimit(1).truncationMode(.middle)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading) {
                metric("Offload backups", count.formatted(), icon: "externaldrive.badge.icloud")
                metric("Saved versions", catalog.versions.count.formatted(), icon: "clock.arrow.circlepath")
                metric("Google storage free", catalog.available.map(bytes) ?? "Unknown", icon: "internaldrive")
            }
            Text("Last full refresh: \(catalog.lastRefresh?.formatted() ?? "Not yet refreshed"). Use Version → Check Contents to verify a copy.")
                .font(.callout).foregroundStyle(.secondary)
            DisclosureGroup("What’s included?") {
                Text("Only Offload backups, not your entire Drive. Backups keep originals and include hidden files in folders. Save Locally never replaces an existing item. Back up external samples, plug-ins, extended attributes and permissions separately.")
            }.font(.callout)
        }.padding(16).guideSurface()
    }

    private func metric(_ label: String, _ value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(label, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).monospacedDigit()
        }.accessibilityElement(children: .combine)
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
            OriginalRestoreButton(item: item) { review = SaveReviewRequest(item) }.id(item.id)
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
                        case .saving: "Installing"
                        }
                        Text("\(phase): \(progress.path)").lineLimit(1).truncationMode(.middle)
                        ProgressView(value: progress.fraction)
                        if progress.phase == .downloading { TransferRate(offset: progress.downloadedBytes, total: progress.totalBytes) }
                        Text("\(bytes(progress.downloadedBytes)) of \(bytes(progress.totalBytes)) downloaded · \(progress.verifiedFiles) of \(progress.totalFiles) files verified")
                            .font(.caption).monospacedDigit()
                    }
                } else if let entry = library.transfers.first(where: { $0.state.active }) {
                    VStack(alignment: .leading) {
                        Text("\(entry.phase): \(entry.detail)").lineLimit(1)
                        if entry.state == .running { TransferRate(offset: entry.bytes, total: entry.total) }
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
                WorkspaceActionGroup {
                    Button("Open") { library.show(saved, reveal: false) }.workspaceButton()
                    Button("Reveal in Finder") { library.show(saved, reveal: true) }.workspaceButton()
                    if saved.needsRepair { Button("Repair Location") { library.repair(saved) }.workspaceButton() }
                }
            }
            if !library.status.isEmpty { Text(library.status).foregroundStyle(.secondary) }
            if let retry = library.retry {
                Button("Review and Retry…") { review = retry }
            }
        }
    }

}
