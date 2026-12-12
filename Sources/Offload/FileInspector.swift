import SwiftUI
import OffloadCore

struct FileFilters: View {
    @Binding var query: ExplorerQuery
    private var labels: [String] {
        var result = query.kinds.sorted()
        if query.minimum > 0 { result.append("≥ " + bytes(query.minimum)) }
        if query.recentDays > 0 { result.append("\(query.recentDays) days") }
        if query.projectOnly { result.append("Project") }
        if query.pinnedOnly { result.append("Pinned") }
        if let status = query.status { result.append(status.rawValue) }
        return result
    }
    var body: some View {
        Menu {
            Menu("Kind") {
                ForEach(["Images", "Audio", "Video", "Archives", "Documents", "DAW sessions", "Installers", "Other"], id: \.self) { kind in
                    Toggle(kind, isOn: Binding(get: { query.kinds.contains(kind) }, set: { on in
                        if on { query.kinds.insert(kind) } else { query.kinds.remove(kind) }
                    }))
                }
            }
            Picker("Minimum size", selection: $query.minimum) {
                ForEach([Int64(0), 10_000_000, 100_000_000, 1_000_000_000], id: \.self) { Text($0 == 0 ? "Any size" : bytes($0)) }
            }
            Picker("Modified before scan", selection: $query.recentDays) {
                Text("Any date").tag(0)
                ForEach([7, 30, 90, 365], id: \.self) { Text("Last \($0) days") }
            }
            Picker("Backup evidence", selection: $query.status) {
                Text("Any").tag(nil as BackupStatus?)
                ForEach([BackupStatus.backed, .unknown, .changed, .conflict], id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }
            Toggle("Project members", isOn: $query.projectOnly)
            Toggle("Known pins", isOn: $query.pinnedOnly)
        } label: { Label(labels.isEmpty ? "Filters" : labels.joined(separator: ", "), systemImage: "line.3.horizontal.decrease.circle").lineLimit(1) }
        .help(labels.joined(separator: ", ")).frame(maxWidth: 190)
        if !labels.isEmpty || !query.text.isEmpty {
            Button("Clear Filters") {
                var fresh = ExplorerQuery(); fresh.sort = query.sort; fresh.members = query.members
                fresh.folder = query.folder; fresh.direct = query.direct; query = fresh
            }
        }
    }
}

struct FileInspector: View {
    let selection: FileSelection
    let snapshot: Snapshot
    let root: URL?
    let folder: URL?
    let group: StorageRecommendation?
    let refresh: () -> Void
    let canRefresh: Bool
    let preview: (Entry) -> Void
    let backup: () -> Void
    let canUpload: Bool
    private let library = CloudLibrary.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if selection.rows.isEmpty {
                    Label("Scan details", systemImage: "folder").font(.headline)
                    Text((folder ?? root)?.path ?? "No location").textSelection(.enabled)
                    Text(snapshot.date.formatted())
                    Text("Entire scan: \(snapshot.entries.count) files · \(snapshot.skipped) skipped or inaccessible")
                    if let rule = library.rules.first(where: { $0.grant.path == (folder ?? root)?.path }) {
                        Text(rule.paused ? "Automatic backup paused" : "Backs up every \(rule.minutes) minutes while running")
                    }
                    Button("Rescan", systemImage: "arrow.clockwise", action: refresh).workspaceButton().disabled(!canRefresh)
                } else if selection.rows.count == 1, let file = selection.rows.first {
                    FileThumbnail(entry: file.entry, root: root, side: 160).frame(maxWidth: .infinity)
                    Text(file.name).font(.headline).textSelection(.enabled)
                    Text(file.parent).textSelection(.enabled).foregroundStyle(.secondary)
                    WorkspaceActionGroup {
                        Button("Quick Look", systemImage: "eye") { preview(file.entry) }.workspaceButton()
                        Button("Reveal in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([file.entry.url])
                        }.workspaceButton()
                    }
                    Divider()
                    LabeledContent("Kind", value: file.kind)
                    LabeledContent("Size", value: bytes(file.size))
                    LabeledContent("Allocated", value: bytes(file.allocated))
                    LabeledContent("Modified", value: file.entry.modified?.formatted() ?? "Unknown")
                    DisclosureGroup("More information") {
                        LabeledContent("Type", value: file.entry.type)
                        LabeledContent("Created", value: file.entry.created?.formatted() ?? "Unknown")
                        LabeledContent("Last accessed", value: file.entry.accessed?.formatted() ?? "Unknown")
                    }
                    if let project = file.entry.project { Text("Project: " + project) }
                    Text(group?.explanation ?? file.entry.advice).foregroundStyle(.secondary)
                    Divider()
                    Text(file.backup).font(.headline)
                    Text("Checked: " + (file.checked?.formatted() ?? "No current check"))
                    if let transfer = library.associated(file.entry), let item = library.item(transfer.version) {
                        Button("Check Backup Contents") { library.verify([item]) }.workspaceButton().disabled(library.job != nil)
                    }
                } else {
                    Text("\(selection.rows.count) selected").font(.headline)
                    Text(selection.logical.map(bytes) ?? "Size unavailable")
                    ForEach(selection.kinds.keys.sorted(), id: \.self) { kind in
                        LabeledContent(kind, value: String(selection.kinds[kind] ?? 0))
                    }
                    Text("\(selection.verified) verified · \(selection.rows.count - selection.verified) not verified")
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding()
        }.workspaceBar {
            if !selection.rows.isEmpty {
                Button("Review Backup…", systemImage: "icloud.and.arrow.up", action: backup)
                    .workspaceButton(prominent: true).disabled(!canUpload)
            }
        }
    }
}