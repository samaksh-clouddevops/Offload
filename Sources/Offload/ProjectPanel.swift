import SwiftUI
import OffloadCore

/// This panel always uses all indexed sessions, not just the current search results.
struct ProjectPanel: View {
    let folder: URL
    let review: ProjectReview
    let families: [RevisionFamily]
    let snapshot: Snapshot
    let root: URL?
    @Binding var upload: BackupSelection?
    let canUpload: Bool
    private let library = CloudLibrary.shared
    @State private var comparing = false
    @State private var evidence = [String: DuplicateDetector.Evidence]()
    @State private var issue = ""
    @State private var dependencies = ""
    @AppStorage("keptProjects") private var kept = Data()
    #if OFFLOAD_LOCAL_CLEANUP
    @State private var selected: URL?
    #endif

    private var paths: Set<String> { (try? JSONDecoder().decode(Set<String>.self, from: kept)) ?? [] }
    private var ready: Bool {
        canUpload && !library.stale && root != nil && snapshot.scan?.current == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkspaceActionGroup {
                Button("Archive Project to Drive…") { archive(folder) }.workspaceButton(prominent: true).disabled(!ready)
                Button("Choose Collected Folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "Review Archive"
                    if panel.runModal() == .OK, let url = panel.url { archive(url, collected: true) }
                }.workspaceButton().disabled(!ready)
                comparisonControls
            }
            if snapshot.scan?.current != true { Text("Rescan this folder before archiving.") }
            else if library.stale { Text("Connect or refresh Backups before archiving.") }
            DisclosureGroup("Required samples and other files…") {
                Text("Optional: enter one required path per line, relative to the folder you’ll archive. Missing or external paths block local removal. Offload won’t open files outside that folder.")
                TextEditor(text: $dependencies).frame(height: 68).accessibilityLabel("Required paths")
            }.font(.callout)
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            if let job = library.transfers.last(where: { $0.input?.project?.root == folder.path }) {
                archiveStatus(job)
            }
            if comparing { ProgressView("Checking session contents…") }
            if families.isEmpty && !evidence.isEmpty {
                ForEach(review.sessions) { file in Text(file.name + " · " + label(file.id)) }
            }
            ForEach(families) { family in
                DisclosureGroup("Review versions · \(family.stem) · \(family.members.count) likely revisions") {
                    familyDetail(family)
                }
            }
        }
        .task(id: comparing) { if comparing { await compare() } }
    }

    @ViewBuilder private func archiveStatus(_ job: Transfer) -> some View {
        if job.state == .complete, let record = library.projects.first(where: { $0.id == job.version }),
           let item = library.item(record.id) {
            TimelineView(.periodic(from: .now, by: 15)) { time in
                VStack(alignment: .leading, spacing: 6) {
                    if library.verified(record, at: time.date), record.matchesOriginal(library.checks[record.id], at: time.date) {
                        Text("Archived · \(record.files)/\(record.files) files verified · \(record.location.rawValue) · \(record.archived.formatted())")
                        if let url = record.driveURL { Link("Show in Drive", destination: url) }
                        #if OFFLOAD_LOCAL_CLEANUP
                        if let root, let stamp = snapshot.scan, stamp.current, record.source.eligible, dependencies.isEmpty,
                           !paths.contains(folder.path), library.pins.isEmpty {
                            Button("Remove Local Copy…") {
                                let panel = NSOpenPanel()
                                panel.canChooseDirectories = true; panel.canChooseFiles = false
                                panel.directoryURL = folder.deletingLastPathComponent(); panel.prompt = "Review Local Copy"
                                if panel.runModal() == .OK { selected = panel.url }
                            }.disabled(!ready)
                            .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
                                if let selected { RemovalReview(item: item, stamp: stamp, scope: root, selected: selected) }
                            }
                        }
                        #endif
                    } else if library.verified(record, at: time.date), record.state == .archived,
                              library.checks[record.id]?.local == .changed {
                        Text("Needs attention · The local project changed. Review a new archive to include those changes.")
                    } else if record.state == .archived {
                        Text("Needs attention · Verify the project and check the Drive status.")
                        Button("Verify in Drive") { library.verify([item]) }.disabled(!ready)
                    }
                }
            }
        } else {
            Text("Needs attention · \(job.state.rawValue) · \(job.detail)").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var comparisonControls: some View {
        Button(comparing ? "Cancel Comparison" : "Compare Contents") {
            issue = ""; evidence = [:]; comparing.toggle()
        }.workspaceButton().disabled(review.sessions.isEmpty).help("Compare all indexed sessions in this project")
        Toggle("Keep on This Mac", isOn: Binding(get: { paths.contains(folder.path) }, set: { value in
            var next = paths
            if value { next.insert(folder.path) } else { next.remove(folder.path) }
            if let data = try? JSONEncoder().encode(next) { kept = data }
        })).toggleStyle(.button).help("Keep the entire local project. This does not start a transfer.")
    }

    private func familyDetail(_ family: RevisionFamily) -> some View {
        let files = Dictionary(uniqueKeysWithValues: review.sessions.map { ($0.id, $0) })
        let verified = family.members.count { files[$0.id]?.status == .backed && !library.stale }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Offload suggestion · Review \(family.members.count) revisions · \(family.bytes.map(bytes) ?? "Unknown size") indexed · \(verified) verified in Drive")
            Text("Moderate confidence from similar names in one folder. Dates indicate chronology, not which version to keep.")
            Text(folder.path + " · Scanned " + snapshot.date.formatted()).textSelection(.enabled)
            ForEach(family.members) { member in
                VStack(alignment: .leading) {
                    Text(member.url.lastPathComponent).fontWeight(.medium).textSelection(.enabled)
                    Text([member.chronology?.formatted() ?? "Date unknown", bytes(member.size),
                          library.stale ? "Drive status unavailable" : (files[member.id]?.backup ?? "Unverified"),
                          label(member.id)].joined(separator: " · ")).foregroundStyle(.secondary)
                }
            }
            Text("Archive review includes the entire project, not just these revisions.")
            WorkspaceActionGroup {
                Button("Review Archive…") { archive(folder) }.workspaceButton().disabled(!ready)
                comparisonControls
            }
        }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(8)
    }

    private func label(_ id: String) -> String {
        switch evidence[id] ?? .unchecked {
        case .match(let other): "Content matches (SHA-256) · " + other
        case .sharedIdentity: "Hard link · same local file"
        case .different: "Different contents"
        case .unchecked: "Content not checked"
        }
    }

    private func compare() async {
        guard let root, let stamp = snapshot.scan else { comparing = false; issue = "Rescan before comparing."; return }
        let entries = review.sessions.map(\.entry)
        let task = Task.detached(priority: .utility) {
            let access = root.startAccessingSecurityScopedResource()
            defer { if access { root.stopAccessingSecurityScopedResource() } }
            try stamp.validate(root)
            let result = try DuplicateDetector.compare(entries)
            try stamp.validate(root)
            return result
        }
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            evidence = result
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        if !Task.isCancelled { comparing = false }
    }

    private func archive(_ url: URL, collected: Bool = false) {
        guard ready, let root, let scan = snapshot.scan, let account = library.catalog?.accountKey else { return }
        let sessions = review.sessions.map { String($0.id.dropFirst(folder.path.count + 1)) }
        let declared = dependencies.split(whereSeparator: \.isNewline).map(String.init)
        let required = Set(sessions + declared).sorted()
        let project = ProjectArchiveReview(folder: url, account: account, scan: scan, scope: root,
                                           required: required, collected: collected)
        upload = BackupSelection(urls: [url], scope: root, project: project, location: .music)
    }
}