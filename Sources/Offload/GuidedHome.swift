import SwiftUI
import Charts
import CryptoKit
import OffloadCore

struct GuidedHome: View {
    let snapshot: Snapshot
    let root: URL?
    @Binding var page: SectionName?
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
            LazyVStack(alignment: .leading, spacing: 16) {
                Text("\(snapshot.entries.count) indexed files · \(snapshot.skipped) skipped or inaccessible · \(snapshot.date.formatted())")
                    .font(.callout).foregroundStyle(.secondary)
                if let report, loaded == current {
                    recommendations(report.groups)
                    if page != .recommendations {
                        if let verified = report.verifiedBytes {
                            Text("Verified share of indexed bytes: \(bytes(verified)) of \(bytes(report.indexedBytes)) · \((Double(verified) / Double(report.indexedBytes)).formatted(.percent.precision(.fractionLength(1))))")
                        } else { Text("Verified share unavailable · Check backup contents in Smart Storage.").foregroundStyle(.secondary) }
                        Text("Excludes hidden files, system locations, links and cloud-managed items. Indexed sizes are not volume usage.").font(.caption)
                        overview(report.categories)
                    }
                } else if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                } else {
                    ProgressView("Reviewing indexed files…")
                }
            }.padding(3)
        }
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
        let projects = visible.count { $0.isProject }
        let managed = library.catalog?.versions.count ?? 0
        ViewThatFits(in: .horizontal) {
            HStack { shortcuts(media: visible.count - projects, projects: projects, managed: managed) }
            VStack(alignment: .leading) { shortcuts(media: visible.count - projects, projects: projects, managed: managed) }
        }
        if !inbox {
            HStack {
                Text("Recommended for review").font(.title2.bold())
                Spacer()
                Button("See All (\(visible.count))") { page = .recommendations }
            }
        }
        if inbox && visible.count != groups.count {
            Toggle("Include \(groups.count - visible.count) hidden suggestions", isOn: $showHidden)
        }
        if displayed.isEmpty && !groups.isEmpty { Text("Suggestions are hidden by your review preferences.") }
        else if groups.isEmpty {
            Text("No matching review groups in this scan. This does not confirm backup coverage.")
                .foregroundStyle(.secondary)
        } else {
            Text("Reviewing files won’t upload or remove them. Sizes are indexed bytes, not space freed.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(displayed.prefix(inbox ? displayed.count : 1)) { group in
                RecommendationRow(group: group) { explore(group, "") }
                if group.isProject {
                    let marked = finished[key(group)].map { $0 == fingerprint(group) } ?? false
                    Toggle("I’ve completed this project · applies only to this evidence, not a cleanup approval", isOn: Binding(
                        get: { marked }, set: { value in
                            var values = finished; values[key(group)] = value ? fingerprint(group) : nil
                            if let data = try? JSONEncoder().encode(values) { completed = data }
                        })).font(.caption)
                    if marked { Text("Review a complete folder backup in Music Projects. Keep local until external assets are checked.").font(.caption) }
                }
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
        if inbox {
            Button("Back to Overview", systemImage: "chevron.backward") { page = .overview }
        }
    }

    @ViewBuilder private func shortcuts(media: Int, projects: Int, managed: Int) -> some View {
        Button("Backup reviews (\(media))", systemImage: "externaldrive") { page = .recommendations }
        Button("Organize Drive · \(managed) managed versions", systemImage: "folder.badge.gearshape") {
            if library.catalog == nil { page = .cloud } else { previewDrive = true }
        }
        Button("Local projects (\(projects))", systemImage: "pianokeys") { page = .projects }
    }

    @ViewBuilder private func overview(_ categories: [String: Int64]) -> some View {
        Divider()
        if let volume {
            ProgressView(value: Double(volume.total - volume.available), total: Double(volume.total)) {
                Text("Volume · \(bytes(volume.available)) available of \(bytes(volume.total))")
            }.accessibilityValue("\(bytes(volume.available)) available of \(bytes(volume.total))")
        } else { Text("Volume capacity unavailable").foregroundStyle(.secondary) }
        Text("Indexed storage").font(.title2.bold())
        if categories.isEmpty {
            Text("No files were indexed in this location.")
        } else {
            let keys = categories.keys.sorted()
            Chart(keys, id: \.self) { key in
                BarMark(x: .value("Logical bytes", categories[key] ?? 0), y: .value("Category", key))
                    .foregroundStyle(CategoryButton.appearance(key).1)
            }.frame(height: CGFloat(keys.count) * 26).accessibilityHidden(true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165))], spacing: 8) {
                ForEach(keys, id: \.self) { key in
                    CategoryButton(name: key, size: bytes(categories[key] ?? 0)) { explore(nil, key) }
                }
            }
        }
        Button("Explore large folders and app caches", systemImage: "chart.bar.xaxis") { page = .analysis }
    }
}

extension StorageRecommendation {
    var explanation: String {
        switch reason {
        case .olderMedia: "Unchanged for over 90 days at scan time. Check whether you need a backup."
        case .largeArchive: "Documents or archives of at least 100 MiB unchanged for over 90 days at scan time."
        case .incomplete: "Scan or backup evidence is incomplete. Check these files before deciding."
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
    let review: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Label(group.decision.action.rawValue + (group.isProject ? " · Music project" : " · Older files"),
                      systemImage: group.isProject ? "pianokeys" : "photo.on.rectangle")
                    .font(.headline)
                Text(group.folder).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Text(group.explanation).font(.callout).foregroundStyle(.secondary)
                Text("Last indexed change: \(group.decision.latest?.formatted() ?? "Unknown") · \(group.decision.verified) matching checks").font(.caption)
                ViewThatFits(in: .horizontal) {
                    HStack { details; Spacer(); action }
                    VStack(alignment: .leading) { details; action }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private var details: some View {
        Text("\(group.members.count) files · \(bytes(group.logicalBytes)) · \(group.decision.confidence.rawValue) confidence")
            .font(.callout).monospacedDigit()
    }

    private var action: some View {
        Button("Review Files", action: review).accessibilityLabel("Review files in \(group.folder)")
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