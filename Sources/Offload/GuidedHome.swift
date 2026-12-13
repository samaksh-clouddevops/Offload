import SwiftUI
import CryptoKit
import OffloadCore

struct GuidedHome: View {
    let snapshot: Snapshot
    let root: URL?
    @Binding var page: SectionName?
    let choose: () -> Void
    let busy: Bool
    let rescan: () -> Void
    @Binding var upload: BackupSelection?
    let explore: (StorageRecommendation?, String) -> Void
    private let library = CloudLibrary.shared
    @State private var report: GuidedStorage?
    @State private var loaded: Revision?
    @State private var failure: String?
    @State private var volume: Volume?
    @AppStorage("reviewPreferences") private var preferences = Data()
    @State private var showHidden = false
    @State private var previewDrive = false
    @AppStorage("completedProjectEvidence") private var completed = Data()
    @State private var now = Date()
    private struct Preference: Codable {
        let evidence: String
        let until: Date?
        let excluded: Bool
    }
    private var decisions: [String: Preference] {
        (try? JSONDecoder().decode([String: Preference].self, from: preferences)) ?? [:]
    }
    private func digest(_ text: String) -> String { Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString() }
    private func key(_ group: StorageRecommendation) -> String {
        digest([library.catalog?.accountKey ?? "offline", root?.path ?? "", group.id].joined(separator: "\0"))
    }
    private func fingerprint(_ group: StorageRecommendation) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(group.evidence)) ?? Data()
        return digest(group.reason.rawValue + group.decision.action.rawValue + data.base64EncodedString())
    }
    private func save(_ group: StorageRecommendation, days: Int? = nil, exclude: Bool = false, reset: Bool = false) {
        var saved = decisions
        saved[key(group)] = reset ? nil : Preference(evidence: fingerprint(group), until: days.map { Date().addingTimeInterval(Double($0) * 86400) }, excluded: exclude)
        if let data = try? JSONEncoder().encode(saved) { preferences = data }
    }

    private struct Revision: Equatable {
        let account: String?
        let checks: [UUID: Date]
        let pins: Set<UUID>
        let reliable: Bool
    }

    private var revision: Revision {
        Revision(account: library.catalog?.accountKey, checks: library.checks.mapValues(\.checked),
                 pins: library.pins, reliable: library.catalog != nil && !library.stale && library.historyWarning == nil)
    }

    var body: some View {
        let current = revision
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if page == .recommendations {
                    Text("What’s worth a closer look?").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text("Open a suggestion to see the files behind it. Nothing is selected for you.").foregroundStyle(.secondary)
                }
                HStack {
                    Label(root?.path ?? "Last scan", systemImage: "folder").lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Text(snapshot.date, format: .dateTime.month().day().year().hour().minute())
                }.font(.callout).foregroundStyle(.secondary)
                if let scan = snapshot.scan, scan.current, let reasons = scan.coverage.reasons {
                    let counts = ScanCoverage.Reason.allCases.compactMap { reason in
                        reasons[reason].map { "\(reason.rawValue): \($0)" }
                    }
                    Text((["\(scan.coverage.indexedFiles) indexed"] + counts).joined(separator: " · ")).font(.caption)
                } else {
                    Label("Historical results · Rescan to establish current coverage and folder identity.", systemImage: "clock")
                }
                if snapshot.skipped > 0 {
                    Label("\(snapshot.skipped) skipped or inaccessible. Results only include files Offload could scan.",
                          systemImage: "info.circle").font(.callout)
                }
                if let report, loaded == current {
                    if page == .recommendations {
                        recommendations(report.groups)
                    } else if snapshot.entries.isEmpty {
                        emptyScan
                        ScanTrends(history: snapshot.history)
                    } else {
                        StorageOverview(highlights: StorageHighlights(categories: report.categories),
                                        total: report.indexedBytes, count: snapshot.entries.count,
                                        browse: { explore(nil, $0) }, folders: { page = .analysis })
                        recommendations(report.groups)
                        ScanTrends(history: snapshot.history)
                        scanDetails(report)
                    }
                } else if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                    Button("Browse Scanned Files") { explore(nil, "") }
                } else {
                    ProgressView("Reviewing indexed files…")
                }
            }.padding(5)
        }.id(page)
        .task(id: current) { await evaluate(current) }
        .sheet(isPresented: $previewDrive) {
            if let catalog = library.catalog { DrivePreview(catalog: catalog) }
        }
        .onChange(of: current.account) { previewDrive = false }
        .task(id: preferences) {
            now = Date()
            while let date = decisions.values.compactMap(\.until).filter({ $0 > now }).min() {
                do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) } catch { return }
                now = Date()
            }
        }
        .task(id: root) {
            guard let root else { return }
            let reading = await Task.detached(priority: .utility) { Volume(root: root) }.value
            if !Task.isCancelled { volume = reading }
        }
    }

    private func evaluate(_ current: Revision) async {
        failure = nil
        let checks = library.checks, snapshot = self.snapshot
        do {
            while !Task.isCancelled {
                let task = Task.detached(priority: .utility) {
                    try GuidedStorage(snapshot: snapshot, checks: checks, pins: current.pins,
                                      historyAvailable: current.reliable, now: Date())
                }
                let next = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                guard current == revision else { return }
                report = next
                loaded = current
                guard let expiry = next.refreshAt else { return }
                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
            }
        } catch {
            if !Task.isCancelled { report = nil; failure = error.localizedDescription }
        }
    }

    private func action(for group: StorageRecommendation) -> CreatorAction {
        group.nextAction(current: root != nil && snapshot.scan?.current == true,
                         connected: library.signedIn && library.catalog != nil, stale: library.stale)
    }

    private func perform(_ action: CreatorAction, for group: StorageRecommendation) {
        guard !busy, loaded == revision, action == self.action(for: group),
              report?.refreshAt.map({ $0 > Date() }) ?? true else { return }
        switch action {
        case .rescan: if root == nil { choose() } else { rescan() }
        case .connect: page = .cloud
        case .refresh:
            page = .cloud
            library.run("Refreshing catalog…") { try await library.refresh() }
        case .keep: save(group)
        case .inspect, .compare, .dependencies: explore(group, "")
        case .project, .media, .files:
            guard library.canReviewBackup, let account = library.catalog?.accountKey,
                  let root, let scan = snapshot.scan, scan.current else { return }
            let entries = snapshot.entries.filter { group.members.contains($0.id) }
            guard entries.count == group.members.count else { return }
            let guided = GuidedSelection(group: group, snapshot: snapshot, entries: entries, library: library)
            if action == .project {
                let folder = URL(fileURLWithPath: group.folder, isDirectory: true)
                let sessions = entries.filter { $0.category == "DAW sessions" }.map { String($0.id.dropFirst(group.folder.count + 1)) }
                let project = ProjectArchiveReview(folder: folder, account: account, scan: scan, scope: root, required: sessions.sorted())
                upload = BackupSelection(urls: [folder], scope: root, guided: guided, project: project, location: .music)
            } else {
                let media = action == .media ? MediaReview(scope: root, scan: scan, entries: entries) : nil
                upload = BackupSelection(urls: entries.map(\.url), scope: root, guided: guided, media: media)
            }
        }
    }

    @ViewBuilder private func recommendations(_ groups: [StorageRecommendation]) -> some View {
        let inbox = page == .recommendations
        let saved = decisions
        let finished = (try? JSONDecoder().decode([String: String].self, from: completed)) ?? [:]
        let visible = groups.filter { group in
            guard let decision = saved[key(group)] else { return true }
            if decision.excluded { return false }
            return decision.evidence != fingerprint(group) || (decision.until.map { $0 <= now } ?? false)
        }
        let displayed = inbox && showHidden ? groups : visible
        if !inbox {
            HStack {
                Text("Worth a closer look").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if !groups.isEmpty { Button("See All (\(visible.count))") { page = .recommendations } }
            }
        }
        if inbox && visible.count != groups.count {
            Toggle("Include \(groups.count - visible.count) hidden suggestions", isOn: $showHidden)
        }
        if displayed.isEmpty && !groups.isEmpty { Text("You’ve hidden these suggestions. You can bring them back in Recommendations.") }
        else if groups.isEmpty {
            Text("No suggestions this time. You can still check individual files or compare folders. This doesn’t mean everything is backed up.").foregroundStyle(.secondary)
            if snapshot.entries.isEmpty { Button("Choose Another Folder…", action: choose).disabled(busy) }
            else { Button("Browse All Files", systemImage: "doc.text.magnifyingglass") { explore(nil, "") } }
        } else {
            ForEach(displayed.prefix(inbox ? displayed.count : 1)) { group in
                let next = action(for: group)
                RecommendationRow(group: group, next: next, scanned: snapshot.date,
                    blocked: busy || (next == .refresh && library.job != nil) ||
                        ([CreatorAction.project, .media, .files].contains(next) && !library.canReviewBackup),
                    perform: { perform(next, for: group) }, review: { explore(group, "") })
                if group.isProject && inbox {
                    let marked = finished[key(group)].map { $0 == fingerprint(group) } ?? false
                    Toggle("I’ve completed this project · applies only to this evidence, not a cleanup approval", isOn: Binding(
                        get: { marked }, set: { value in
                            var values = finished; values[key(group)] = value ? fingerprint(group) : nil
                            if let data = try? JSONEncoder().encode(values) { completed = data }
                        })).font(.caption)
                    if marked { Text("Review a complete folder backup in Music Projects. Keep local until external assets are checked.").font(.caption) }
                }
                if inbox {
                  HStack {
                    if let decision = saved[key(group)] {
                        Text(decision.excluded ? "Folder excluded for this rule" : decision.evidence != fingerprint(group) ? "Files or backup evidence changed" : decision.until.map { "Reminder: " + $0.formatted() } ?? "Dismissed")
                        Button("Reset") { save(group, reset: true) }
                    }
                    Menu("Review Preferences") {
                        Button("Remind Me in 7 Days") { save(group, days: 7) }
                        Button("Dismiss Until Evidence Changes") { save(group) }
                        Button("Exclude Folder for This Rule") { save(group, exclude: true) }
                    }.fixedSize()
                  }.font(.caption)
                }
            }
        }
        if inbox {
            Button("Back to Overview", systemImage: "chevron.backward") { page = .overview }
        }
    }

    private var emptyScan: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("No files to show here", systemImage: "folder").font(.title2.bold())
            Text("This folder may be empty or contain only files Offload skips, like hidden files and cloud-only items. Try Downloads or a folder with photos.")
            Button("Choose Another Folder…", action: choose).workspaceButton(prominent: true).disabled(busy)
        }.padding(22).guideSurface()
    }

    @ViewBuilder private func scanDetails(_ report: GuidedStorage) -> some View {
        Divider()
        HStack {
            Label("Google Drive backups", systemImage: "icloud").font(.headline)
            Spacer()
            Button("Open Backups") { page = .cloud }.workspaceButton()
        }
        if let verified = report.verifiedBytes, report.indexedBytes > 0 {
            ComparisonBar(fraction: Double(verified) / Double(report.indexedBytes), tint: .teal)
            Text("Verified against backups: \(bytes(verified)) of \(bytes(report.indexedBytes)) scanned (\((Double(verified) / Double(report.indexedBytes)).formatted(.percent.precision(.fractionLength(1))))).")
        } else if library.catalog == nil {
            Text("Optional: open Backups to connect Google Drive or restore a saved copy. Scanning alone doesn’t back up files.").foregroundStyle(.secondary)
        } else {
            Text("Backup coverage is unknown. Open Backups and check the contents of a saved copy.").foregroundStyle(.secondary)
        }
        if library.catalog != nil {
            Button("Preview Drive Organization…", systemImage: "folder.badge.gearshape") { previewDrive = true }
        }
        DisclosureGroup("Disk capacity and scan limits") {
            VStack(alignment: .leading, spacing: 10) {
                if let volume {
                    ProgressView(value: Double(volume.total - volume.available), total: Double(volume.total)) {
                        Text("Entire disk: \(bytes(volume.available)) available of \(bytes(volume.total))")
                    }.accessibilityValue("\(bytes(volume.available)) available of \(bytes(volume.total))")
                } else { Text("Disk capacity unavailable") }
                Text("Scans skip hidden files, system locations, links and cloud-managed items. File sizes aren’t a measure of disk space you can free. Backups keep your originals.")
                    .foregroundStyle(.secondary)
            }.padding(.top, 8)
        }
    }
}

extension StorageRecommendation {
    var explanation: String {
        switch reason {
        case .olderMedia: "Unchanged for over 90 days at scan time. Check whether you need a backup."
        case .largeArchive: "Documents or archives of at least 100 MiB unchanged for over 90 days at scan time."
        case .incomplete: "These files hadn’t changed for over 90 days when scanned. Offload couldn’t confirm their backup status. Open them to see what you still need."
        case .project:
            switch decision.action {
            case .archiveFirst: "Inactive project with unverified members. Review a whole-folder backup in Music Projects and keep the originals."
            case .keep: "Indexed members match current checks. External samples and plug-ins are still unverified."
            default: "Inactive project, but scan or account evidence is incomplete. Check dependencies and keep local."
            }
        case .recentProject: "Recent or undated project files. Keep local; folder membership doesn’t prove project completeness."
        case .pinned: "Includes content pinned to this Mac. Keep local."
        case .conflicting: "A backup check found changes. Compare versions before deciding."
        }
    }

}

private struct RecommendationRow: View {
    let group: StorageRecommendation
    let next: CreatorAction
    let scanned: Date
    let blocked: Bool
    let perform: () -> Void
    let review: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Label((group.folder as NSString).lastPathComponent,
                      systemImage: group.isProject ? "pianokeys" : "photo.on.rectangle")
                    .font(.title3.bold()).lineLimit(1).truncationMode(.middle)
                Text(group.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Text(group.explanation).fixedSize(horizontal: false, vertical: true)
                Text(next.outcome).fixedSize(horizontal: false, vertical: true)
                Text("Scanned \(scanned.formatted()) · \(group.decision.confidence.rawValue) confidence").font(.caption)
                ViewThatFits(in: .horizontal) {
                    HStack { details; Spacer(); action }
                    VStack(alignment: .leading) { details; action }
                }
                DisclosureGroup("Why this suggestion?") {
                    Text("\(group.decision.action.rawValue) · \(group.decision.confidence.rawValue) confidence. Last change: \(group.decision.latest?.formatted() ?? "Unknown"). Files matching backup checks: \(group.decision.verified). Reviewing doesn’t upload or delete anything.")
                        .foregroundStyle(.secondary)
                }.font(.callout)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private var details: some View {
        Text("\(group.members.count) \(group.members.count == 1 ? "file" : "files") · \(bytes(group.logicalBytes))")
            .font(.callout).monospacedDigit()
    }

    private var action: some View {
        HStack {
            Button(next.rawValue, action: perform).workspaceButton(prominent: true).disabled(blocked)
            if ![CreatorAction.inspect, .dependencies, .compare].contains(next) {
                Button("Show Files", action: review).workspaceButton()
            }
        }
    }
}

private struct Volume: Sendable {
    let available, total: Int64

    init?(root: URL) {
        let access = root.startAccessingSecurityScopedResource()
        defer { if access { root.stopAccessingSecurityScopedResource() } }
        guard let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]),
              let free = values.volumeAvailableCapacity, let size = values.volumeTotalCapacity,
              size > 0, free >= 0, free <= size else { return nil }
        available = Int64(free)
        total = Int64(size)
    }
}