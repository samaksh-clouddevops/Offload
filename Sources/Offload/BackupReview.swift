import SwiftUI
import ServiceManagement
import OffloadCore

struct GuidedSelection: Sendable {
    let group: StorageRecommendation
    let snapshot: Snapshot
    let entries: [Entry]
    let account: String?
    let pins: Set<UUID>
    let checks: [UUID: Date]
    let reliable: Bool

    @MainActor init(group: StorageRecommendation, snapshot: Snapshot, entries: [Entry], library: CloudLibrary) {
        self.group = group; self.snapshot = snapshot; self.entries = entries
        account = library.catalog?.accountKey; pins = library.pins
        checks = library.checks.mapValues(\.checked)
        reliable = library.catalog != nil && !library.stale && library.historyWarning == nil
    }

    struct Changed: LocalizedError {
        var errorDescription: String? { "The indexed files, account or review evidence changed. Cancel, rescan if needed and review the suggestion again." }
    }

    @MainActor func approve(_ batch: BackupBatch, scope: URL?, locations: [String: BackupLocation],
                            library: CloudLibrary) async throws -> [String: GuidedApproval] {
        guard let scope, let scan = snapshot.scan, batch.account == account, batch.skipped.isEmpty else { throw Changed() }
        let wholeProject = batch.items.count == 1 && batch.items.first?.project != nil
        if wholeProject {
            guard group.isProject, batch.items.first?.id == group.folder, group.members == Set(entries.map(\.id)) else { throw Changed() }
        } else {
            guard batch.items.count == entries.count, Set(batch.items.map(\.id)) == Set(entries.map(\.id)),
                  batch.items.allSatisfy({ !$0.folder }) else { throw Changed() }
        }
        let evidence = library.checks
        let inspection = Task.detached(priority: .userInitiated) {
            let access = scope.startAccessingSecurityScopedResource()
            defer { if access { scope.stopAccessingSecurityScopedResource() } }
            try scan.validate(scope)
            for entry in entries {
                try Task.checkCancellation()
                // Enumerated URLs may still carry resource values cached during the scan.
                let current = URL(fileURLWithPath: entry.id, isDirectory: false)
                guard entry.availableLocally,
                      let values = try? current.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                      let size = values.fileSize, Int64(size) == entry.size, values.contentModificationDate == entry.modified else { throw Changed() }
            }
            let report = try GuidedStorage(snapshot: snapshot, checks: evidence, pins: pins, historyAvailable: reliable, now: Date())
            guard report.groups.contains(group) else { throw Changed() }
            return report.refreshAt
        }
        let expiry = try await withTaskCancellationHandler { try await inspection.value } onCancel: { inspection.cancel() }
        try Task.checkCancellation()
        let now = Date(), plan = UUID()
        guard scan.current, library.canReviewBackup, library.catalog?.accountKey == account,
              reliable == !library.stale, library.pins == pins, library.checks.mapValues(\.checked) == checks,
              expiry.map({ $0 > now }) ?? true else { throw Changed() }
        let pinDigest = library.pinDigest
        var approvals = [String: GuidedApproval]()
        for entry in entries {
            guard let approval = GuidedApproval(plan: plan, scope: scope.path, scan: snapshot.date, approved: now,
                                                group: group, path: entry.id, pinDigest: pinDigest,
                                                location: locations[wholeProject ? group.folder : entry.id] ?? .standard) else { throw Changed() }
            approvals[entry.id] = approval
        }
        return approvals
    }
}

struct BackupSelection: Identifiable {
    let id = UUID()
    let urls: [URL]
    var scope: URL? = nil
    var automatic = false
    var guided: GuidedSelection?
    var project: ProjectArchiveReview?
    var projects: [ProjectArchiveReview] = []
    var media: MediaReview?
    var location: BackupLocation = .standard

    @MainActor static func choose(automatic: Bool = false) -> Self? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !automatic; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = !automatic; panel.prompt = "Review"
        guard panel.runModal() == .OK else { return nil }
        return Self(urls: panel.urls, automatic: automatic)
    }
}

struct BackupReview: View {
    let selection: BackupSelection
    @Environment(\.dismiss) private var dismiss
    @State private var batch: BackupBatch?
    @State private var issue = ""
    @State private var minutes = 60
    @State private var externalPower = true
    @State private var unmetered = true
    @State private var progress: InspectionProgress?
    @State private var elapsed: TimeInterval?
    @State private var confirming = false
    @State private var finalReview = false
    @State private var locations = [String: BackupLocation]()
    @State private var cancelled = false
    private let library = CloudLibrary.shared

    @ViewBuilder private func mediaSummary(_ batch: BackupBatch, review: MediaReview) -> some View {
        let categories = Dictionary(grouping: batch.items.compactMap(\.mediaCategory), by: { $0 })
        Text(categories.keys.sorted().map { "\($0): \(categories[$0]?.count ?? 0)" }.joined(separator: " · "))
        let placeholders = review.scan.coverage.reasons?[.providerPlaceholder] ?? 0
        Text("Relative to \(review.scope.path) · \(placeholders) cloud placeholders excluded across this scan.")
        if library.transfers.contains(where: { $0.upload && $0.state == .running }),
           let speed = library.samples.current(at: ProcessInfo.processInfo.systemUptime) {
            Text("About \(ceil(Double(batch.bytes) / speed), specifier: "%.0f") s at the current upload rate, excluding queue and verification.")
        } else { Text("Upload time unknown until a steady upload rate is measured.") }
    }

    @ViewBuilder private var protectionOptions: some View {
        if let scope = selection.scope, !selection.projects.isEmpty {
            Text("Scan root: \(scope.path). Only the projects listed below are enrolled, not sibling folders.")
            Toggle("Wait for external power", isOn: $externalPower).disabled(finalReview)
            Toggle("Wait for an unmetered network", isOn: $unmetered).disabled(finalReview)
            Text("Offload checks while running. Open at Login is separate in Offload Settings; enabling a schedule won’t change it.")
            if !finalReview {
                Button("Open Login Items Settings…") { SMAppService.openSystemSettingsLoginItems() }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(selection.automatic ? "Automatically Back Up" : "Save to Google Drive", systemImage: "icloud.and.arrow.up")
                .font(.title2.bold())
            Text(finalReview ? "2 of 2 · Confirm what goes to Drive" : "1 of 2 · Check files and choose destinations")
                .font(.headline).foregroundStyle(.secondary)
            ComparisonBar(fraction: finalReview ? 1 : 0.5, tint: .teal)
            if let guided = selection.guided {
                Text(guided.group.explanation).foregroundStyle(.secondary)
                Text("\(guided.entries.count) selected · Offload managed backups · Keep local originals")
            }
            if let project = selection.project {
                Text("Entire project · " + project.folder.path).textSelection(.enabled)
            }
            ScrollView {
            VStack(alignment: .leading, spacing: 10) {
            if let batch {
                VStack(alignment: .leading, spacing: 6) {
                    Label(batch.label, systemImage: "person.crop.circle").font(.headline)
                    Text("\(batch.items.count) items · \(bytes(batch.bytes)) · \(batch.skipped.count) skipped")
                    Text("Google storage available: \(batch.available.map(bytes) ?? "Unknown")").foregroundStyle(.secondary)
                }.padding(14).guideSurface()
                if let media = selection.media { mediaSummary(batch, review: media).font(.callout) }
                if let elapsed { Text("Reviewed in \(elapsed, specifier: "%.1f") seconds").font(.caption) }
                if let available = batch.available, available < batch.bytes {
                    Text("The selection exceeds available storage. New versions may fail. Verified unchanged items need no new upload.").foregroundStyle(.orange)
                }
                if !finalReview && selection.media == nil {
                    Menu("Set destination for all…") {
                        ForEach(BackupLocation.allCases, id: \.self) { location in
                            Button(location.rawValue) { for item in batch.items { locations[item.id] = location } }
                        }
                    }
                }
                Text(selection.media == nil
                     ? "New versions go into managed folders under the chosen destination. Existing backups stay in place."
                     : "Offload sorts images and videos into their matching Photos and Videos folders. Originals stay on this Mac.")
                    .font(.caption)
                List {
                    ForEach(batch.items) { item in
                        VStack(alignment: .leading) {
                            Text(item.id).textSelection(.enabled)
                            Text("\(item.files) files · \(bytes(item.bytes))").font(.caption)
                            if let folders = item.mediaFolders, !folders.isEmpty {
                                Text("Subfolders: " + folders.joined(separator: " / ")).font(.caption)
                            }
                            if let source = item.project, !selection.projects.isEmpty {
                                Text("\(source.unresolved.count) missing required paths · External assets unverified").foregroundStyle(.orange)
                                DisclosureGroup("Inspect project contents") { ProjectInventory(source: source) }
                            }
                            if finalReview {
                                Label((locations[item.id] ?? .standard).rawValue, systemImage: "arrow.right.to.line")
                            } else if selection.media != nil {
                                Label("Suggested: " + (locations[item.id] ?? .standard).rawValue, systemImage: "sparkles")
                            } else {
                                Picker("Destination", selection: Binding(get: { locations[item.id] ?? .standard },
                                    set: { locations[item.id] = $0 })) {
                                    ForEach(BackupLocation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }
                            }
                        }
                    }
                    ForEach(batch.skipped, id: \.self) { Text("Skipped: " + $0).foregroundStyle(.orange) }
                }.frame(minHeight: 155, idealHeight: 200)
                if selection.project != nil, let project = batch.items.first?.project {
                    ProjectInventory(source: project)
                }
                Text("\(selection.urls.count) selected roots · \(batch.items.reduce(0) { $0 + $1.files }) files · \(batch.skipped.count) skipped. Originals stay on this Mac.")
                if selection.automatic {
                    protectionOptions
                    if finalReview {
                        Text("Check every \(minutes) minutes while Offload is running.").font(.headline)
                    } else {
                        Picker("Check while Offload is running", selection: $minutes) {
                            Text("Every 15 minutes").tag(15); Text("Hourly").tag(60); Text("Daily").tag(1440)
                        }
                    }
                    Text("Start now and upload future stable changes, including new hidden files. Keep exports outside this folder. Pause or stop in Transfers. No deletion sync.")
                }
            } else if issue.isEmpty {
                ProgressView("Checking account, selection and file contents…")
                if let progress {
                    Text("Current source: \(progress.name) · \(progress.files) files · \(bytes(progress.bytes)) read · \(Int(progress.seconds))s")
                        .font(.caption).lineLimit(2)
                }
                Text("Cancel stops inspection. Nothing uploads until you confirm.").font(.caption)
            }
            if !selection.projects.isEmpty { Text("Nested projects are separate backups. Each includes its entire folder.") }
            Text("Folders include hidden files and empty folders. Links and cloud-managed items block the containing selection. Extended attributes, permissions, external samples, plugins and licenses require separate backup.")
                .foregroundStyle(.secondary).font(.callout)
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            if let warning = library.historyWarning { Text(warning).foregroundStyle(.orange) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if confirming { ProgressView("Rechecking selection…").controlSize(.small) }
            HStack(spacing: 10) {
                Button("Cancel") { cancelled = true; dismiss() }.workspaceButton().keyboardShortcut(.cancelAction)
                if finalReview { Button("Back") { finalReview = false }.workspaceButton().disabled(confirming) }
                Spacer()
                Group {
                    if finalReview {
                        Button(selection.automatic ? "Enable Automatic Backup" : "Save to Google Drive") { confirming = true }
                    } else {
                        Button("Review Backup…") { finalReview = true }
                    }
                }.workspaceButton(prominent: true)
                    .disabled(confirming || batch?.items.isEmpty != false || batch?.account != library.catalog?.accountKey ||
                              !library.canReviewBackup || (selection.guided != nil && batch?.skipped.isEmpty != true))
            }.workspaceGlassGroup()
        }.padding(24).frame(minWidth: 510, idealWidth: 570, minHeight: 360, idealHeight: 525)
        .task(id: confirming) {
            guard confirming, finalReview, let batch else { return }
            defer { confirming = false }
            do {
                let reviewed = locations
                let project = selection.project, projects = selection.projects, media = selection.media
                let task = Task.detached(priority: .userInitiated) {
                    try project?.approve(batch)
                    if !projects.isEmpty { try ProjectArchiveReview.approve(batch, projects: projects) }
                    try media?.approve(batch)
                }
                try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                let approvals = try await selection.guided?.approve(batch, scope: selection.scope, locations: reviewed, library: library)
                try Task.checkCancellation()
                guard !cancelled else { return }
                guard reviewed == locations, media?.scan.current != false, project?.scan.current != false,
                      projects.allSatisfy({ $0.scan.current }), (project == nil && projects.isEmpty) || !library.stale
                else { throw GuidedSelection.Changed() }
                let conditions = selection.automatic && !projects.isEmpty
                    ? ProjectConditions(waitOnBattery: externalPower, waitOnExpensiveNetwork: unmetered) : nil
                try library.enqueue(batch, minutes: selection.automatic ? minutes : nil, approvals: approvals,
                                    locations: reviewed, conditions: conditions, projectScan: projects.first?.scan)
                dismiss()
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
        .task {
            guard library.catalog != nil else { issue = "Connect Google Drive in Backups first."; return }
            if let warning = library.historyWarning { issue = warning; return }
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let inspected = try await CloudWorkspace.shared.review(selection.urls, under: selection.scope,
                    project: selection.project, projects: selection.projects, media: selection.media) { event in
                    Task { @MainActor in progress = event }
                }
                try Task.checkCancellation()
                let result = try inspected.queueable(jobs: library.transfers, rules: library.rules, automatic: selection.automatic)
                elapsed = ProcessInfo.processInfo.systemUptime - start
                var suggested = [String: BackupLocation]()
                for item in result.items { suggested[item.id] = selection.location }
                if let media = selection.media {
                    for entry in media.entries.values { suggested[entry.id] = .suggested(for: entry) }
                }
                if selection.project == nil {
                    for entry in selection.guided?.entries ?? [] { suggested[entry.id] = .suggested(for: entry) }
                }
                if selection.guided != nil && !result.skipped.isEmpty {
                    issue = "Some suggested files could not be queued. Show Files and select a smaller group."
                }
                locations = suggested
                batch = result
            }
            catch is CancellationError { return }
            catch { issue = error.localizedDescription }
        }
    }
}

struct ProjectInventory: View {
    let source: ProjectSource
    var body: some View {
        ForEach(source.warnings, id: \.self) { warning in Text(warning).foregroundStyle(.orange) }
        if !source.required.isEmpty {
            DisclosureGroup("Required local paths (\(source.required.count))") {
                Text(source.required.joined(separator: "\n")).textSelection(.enabled)
            }
        }
        Text("Included paths · including hidden items and empty folders").font(.headline)
        List(source.rows) { row in
            HStack {
                Text(row.id).textSelection(.enabled)
                Spacer()
                Text(row.bytes.map(bytes) ?? (row.empty ? "Empty folder" : "Folder")).foregroundStyle(.secondary)
            }
        }.frame(height: 180)
    }
}
