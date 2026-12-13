import SwiftUI
import OffloadCore
import UniformTypeIdentifiers

struct Explorer: View {
    let snapshot: Snapshot
    let root: URL?
    @Binding var route: WorkspaceRoute
    @Binding var upload: BackupSelection?
    @Binding var message: String
    let preview: (Entry) -> Void
    let visit: (WorkspaceRoute) -> Void
    let refresh: () -> Void
    let canRefresh: Bool
    private let library = CloudLibrary.shared
    @SceneStorage("fileColumns") private var columns = TableColumnCustomization<IndexedFile>()
    @SceneStorage("fileInspector") private var inspector = false
    @SceneStorage("mediaGrid") private var grid = true
    @State private var requirements = [String: String]()
    @State private var selectedProjects = Set<String>()
    @State private var localReview: LocalCopySelection?
    @State private var showingVersions = false
    @AppStorage("thumbnailSize") private var side = 110.0
    @AppStorage("layoutRevision") private var layout = 0
    @FocusState private var searching: Bool
    @Namespace private var fileActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var files = [IndexedFile]()
    @State private var projects = [String: ProjectReview]()
    @State private var families = [String: [RevisionFamily]]()
    @State private var loaded: Revision?
    @State private var issue: String?
    @State private var clock = Date()

    private struct Revision: Equatable {
        let scan: Date
        let query: ExplorerQuery
        let account: String?
        let checks: [UUID: Date]
        let pins: Set<UUID>
        let reliable: Bool
        let clock: Date
    }
    private var revision: Revision {
        var query = route.query
        switch route.page {
        case .projects: query.collection = .projects
        case .media: query.collection = .media
        case .review: query.collection = .installers
        default: break
        }
        return Revision(scan: snapshot.date, query: query, account: library.catalog?.accountKey,
                        checks: library.checks.mapValues(\.checked), pins: library.pins,
                        reliable: library.catalog != nil && !library.stale && library.historyWarning == nil, clock: clock)
    }
    private var canUpload: Bool { library.canReviewBackup && upload == nil }
    private var showingGrid: Bool { route.page == .media && grid }
    private var folder: URL? { route.query.folder }

    var body: some View {
        let current = revision
        let ready = loaded == current
        let selection = FileSelection(visible: ready ? files : [], ids: route.selected)
        VStack(alignment: .leading, spacing: 8) {
            controls
            if ready && route.page == .media {
                WorkspaceActionGroup {
                    Button("Back Up Selected…") { backup(selection.rows) }.workspaceButton(prominent: true)
                        .disabled(!canUpload || selection.rows.isEmpty || snapshot.scan?.current != true)
                    Button("Back Up All Eligible Media…") {
                        mediaBackup(snapshot.entries.filter { ["Audio", "Images", "Video"].contains($0.category) })
                    }.workspaceButton().disabled(!canUpload || snapshot.scan?.current != true)
                    Button("Review Local Copies…") {
                        localReview = LocalCopySelection(files: selection.rows.map(\.entry), installers: false)
                    }.workspaceButton().disabled(selection.rows.isEmpty)
                }
                Text("All eligible media includes files outside these filters in the scanned folder. Local copies stay on this Mac.").font(.caption)
            }
            if ready && route.page == .review {
                Button("Review Selected Installers…") {
                    localReview = LocalCopySelection(files: selection.rows.map(\.entry), installers: true)
                }.workspaceButton().disabled(selection.rows.isEmpty)
            }
            if ready && route.page == .explorer { versionGroups }
            if let issue { ContentUnavailableView(issue, systemImage: "exclamationmark.triangle") }
            else if !ready { ProgressView("Filtering indexed files…").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if files.isEmpty {
                if route.page == .projects { ScrollView { ProjectRecords() } }
                emptyResults
            } else {
                content(selection)
                    .workspaceBar { selectionBar(selection) }
            }
        }
        .sheet(item: $localReview) { LocalCopyReview(selection: $0) }
        .onChange(of: library.catalog?.accountKey) { localReview = nil; requirements = [:]; selectedProjects = [] }
        .onChange(of: route.projectScope, initial: true) { showingVersions = route.projectScope != nil }
        .inspector(isPresented: $inspector) {
            FileInspector(selection: selection, snapshot: snapshot, root: root, folder: folder, group: route.group,
                          refresh: refresh, canRefresh: canRefresh, preview: preview, backup: { backup(selection.rows) },
                          canUpload: canUpload).inspectorColumnWidth(min: 250, ideal: 290, max: 360)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if route.page == .media {
                    Button(grid ? "Table" : "Grid", systemImage: grid ? "list.bullet" : "square.grid.2x2") { grid.toggle() }
                }
                if route.page != .projects {
                    Button("Save to Google Drive…", systemImage: "icloud.and.arrow.up") { backup(selection.rows) }
                        .disabled(selection.rows.isEmpty || !canUpload)
                }
            }
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Toggle("Inspector", systemImage: "sidebar.trailing", isOn: $inspector)
                    .help(inspector ? "Hide inspector" : "Show inspector")
            }
        }
        .focusedSceneValue(\.fileActions, FileActions(find: { searching = true }, inspector: { inspector.toggle() },
            backup: canUpload && !selection.rows.isEmpty ? { backup(selection.rows) } : nil,
            grid: route.page == .media ? { grid = $0 } : nil,
            enclosing: selection.rows.count == 1 ? { enter(selection.rows[0].entry.url.deletingLastPathComponent()) } : nil))
        .dropDestination(for: URL.self) { urls, _ in
            guard canUpload, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            upload = BackupSelection(urls: urls); return true
        }
        .task(id: current) { await load(current) }
        .onChange(of: layout) { columns = TableColumnCustomization<IndexedFile>(); inspector = false; grid = true }
    }

    private var emptyResults: some View {
        ContentUnavailableView {
            Label(snapshot.entries.isEmpty ? "No files in this scan" : "No matching files",
                  systemImage: "doc.text.magnifyingglass")
        } description: {
            if snapshot.entries.isEmpty {
                Text("Try another folder with Choose Folder (⌘O), or rescan if you’ve added files.")
            } else if !route.query.text.isEmpty {
                Text("Clear the search to keep your current filters and folder.")
            } else {
                Text("Try a different filter or look through all the files from this scan.")
            }
        } actions: {
            if snapshot.entries.isEmpty {
                Button("Rescan", action: refresh).disabled(!canRefresh)
            } else if !route.query.text.isEmpty {
                Button("Clear Search") { route.query.text = "" }
            } else {
                Button("Show All Scanned Files") { visit(WorkspaceRoute(page: .explorer)) }
            }
        }
    }

    private func selectionBar(_ selection: FileSelection) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                selectionSummary(selection).font(.callout).workspaceCapsule("summary", in: fileActions)
                nextActions(selection)
            }.workspaceGlassGroup()
            VStack(spacing: 8) {
                selectionSummary(selection).font(.caption).multilineTextAlignment(.center)
                HStack(spacing: 10) { nextActions(selection) }
                    .labelStyle(.iconOnly).workspaceGlassGroup()
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: min(2, selection.rows.count))
    }

    @ViewBuilder private func selectionSummary(_ selection: FileSelection) -> some View {
        if route.page == .projects {
            Text("Open a project to check its sessions and related files.")
        } else if selection.rows.isEmpty {
            Text("\(files.count) \(files.count == 1 ? "file" : "files") · Select a file, then press Space to preview.")
        } else {
            Text("\(selection.rows.count) selected · \(selection.logical.map(bytes) ?? "Size unavailable")")
                .fontWeight(.medium).monospacedDigit()
        }
    }

    @ViewBuilder private func nextActions(_ selection: FileSelection) -> some View {
        if selection.rows.count == 1, let file = selection.rows.first {
            Button { preview(file.entry) } label: {
                Label("Preview", systemImage: "eye").workspaceCapsule("preview", in: fileActions, interactive: true)
            }.buttonStyle(.plain).help("Quick Look (Space)")
            Button { NSWorkspace.shared.activateFileViewerSelecting([file.entry.url]) } label: {
                Label("Show in Finder", systemImage: "folder").workspaceCapsule("finder", in: fileActions, interactive: true)
            }.buttonStyle(.plain).help("Show in Finder")
        }
        if let warning = library.historyWarning {
            Button("Check Transfers", systemImage: "exclamationmark.triangle") { visit(WorkspaceRoute(page: .transfers)) }
                .workspaceButton().help(warning).accessibilityHint(warning)
        } else if library.job != nil {
            Button("View Transfers") { visit(WorkspaceRoute(page: .transfers)) }.workspaceButton()
        } else if library.catalog == nil {
            Button("Set Up Backups") { visit(WorkspaceRoute(page: .cloud)) }.workspaceButton()
                .help("Open Backups to connect Google Drive. Nothing is uploaded.")
        } else if !selection.rows.isEmpty {
            Button("Review Backup…", systemImage: "icloud.and.arrow.up") { backup(selection.rows) }
                .workspaceButton(prominent: true).disabled(!canUpload)
                .help("Check the selected files and destination before you upload.")
        }
    }

    private func load(_ current: Revision) async {
        issue = nil
        let checks = library.checks, snapshot = self.snapshot, scope = root
        do {
            if !current.query.text.isEmpty { try await Task.sleep(for: .milliseconds(130)) }
            let now = Date()
            let task = Task.detached(priority: .userInitiated) {
                let rows = try current.query.results(snapshot, checks: checks, pins: current.pins, now: now)
                var reviews = [String: ProjectReview]()
                var families = [String: [RevisionFamily]]()
                if (current.query.collection == .projects || current.query.collection == .all) && !rows.isEmpty {
                    // Filtering must not hide a newer session or pin from a project's assessment.
                    let paths = Set(rows.compactMap(\.entry.project))
                    var all = ExplorerQuery(); all.collection = .projects; all.sort = []
                    let members = try all.results(snapshot, checks: checks, pins: current.pins, now: now)
                    for (path, group) in Dictionary(grouping: members, by: \.project) where current.query.collection == .projects || paths.contains(path) {
                        try Task.checkCancellation()
                        reviews[path] = ProjectReview(members: group)
                        if let scope, paths.contains(path) {
                            let related = try RevisionFamily.groups(group.map(\.entry), under: scope)
                            if !related.isEmpty { families[path] = related }
                        }
                    }
                }
                return (rows, reviews, families)
            }
            let (rows, reviews, related) = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            guard current == revision else { return }
            route.selected.formIntersection(rows.lazy.map(\.id))
            files = rows; projects = reviews; families = related; loaded = current
            let expiry = checks.values.flatMap { [$0.checked, $0.remoteVerified].compactMap { $0 } }
                .map { $0.addingTimeInterval(BackupCheck.lifetime) }.filter { $0 > now }.min()
            if let expiry {
                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                if !Task.isCancelled { clock = Date() }
            }
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }

    @ViewBuilder private var versionGroups: some View {
        let paths = route.projectScope.map { [$0] } ?? families.keys.sorted()
        if !paths.isEmpty {
            DisclosureGroup("Review versions · Whole projects, including filtered sessions", isExpanded: $showingVersions) {
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(paths, id: \.self) { path in
                            if let review = projects[path] {
                                Text(path).font(.headline).textSelection(.enabled)
                                ProjectPanel(folder: URL(fileURLWithPath: path, isDirectory: true), review: review,
                                             families: families[path] ?? [], snapshot: snapshot, root: root,
                                             upload: $upload, canUpload: canUpload, dependencies: Binding(
                                                get: { requirements[path] ?? "" }, set: { requirements[path] = $0 }))
                            }
                        }
                    }
                }.frame(maxHeight: 240)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if let project = route.projectScope {
            HStack {
                Text("Project members · " + project).lineLimit(1).truncationMode(.middle)
                Button("Show All Files") { visit(WorkspaceRoute(page: .explorer)) }
            }
        }
        if let group = route.group {
            HStack {
                Button("Recommendations", systemImage: "chevron.backward") { visit(WorkspaceRoute(page: .recommendations)) }
                Text(group.folder).lineLimit(1).truncationMode(.middle)
                Button("Show All Files") { visit(WorkspaceRoute(page: .explorer)) }
            }
        } else if route.page == .explorer && !route.query.kinds.isEmpty {
            HStack {
                Text(route.query.kinds.sorted().joined(separator: ", ")).font(.headline).lineLimit(1)
                Button("Show All Files") { visit(WorkspaceRoute(page: .explorer)) }
            }
        }
        if let folder {
            HStack {
                Button("Up", systemImage: "arrow.up") { enter(folder.deletingLastPathComponent()) }.disabled(folder.path == root?.path)
                Text(folder.path + (route.query.direct ? " · Files here" : " · Including subfolders"))
                    .lineLimit(1).truncationMode(.middle).help(folder.path)
                Button("Clear Folder") { var next = route; next.query.folder = nil; next.query.direct = false; visit(next) }
            }
        }
        if route.page == .review { Text("Installer publishers and replacement availability are unverified.").font(.callout) }
        HStack {
            TextField("Search indexed paths", text: $route.query.text).focused($searching).textFieldStyle(.roundedBorder)
            FileFilters(query: $route.query)
            if showingGrid { Slider(value: $side, in: 72...180, step: 12).frame(width: 100).accessibilityLabel("Thumbnail size") }
            Menu("More") {
                Button("Choose Files or Folders…") { upload = BackupSelection.choose() }.disabled(!canUpload)
                Button("Check Backups") { library.verify(library.catalog?.versions ?? []) }
                    .disabled(library.catalog?.versions.isEmpty != false || library.job != nil)
            }.fixedSize()
        }
        if library.catalog != nil && !revision.reliable {
            Text("Backup information may be out of date. Refresh it in Backups.").font(.caption)
        }
    }

    @ViewBuilder private func content(_ selection: FileSelection) -> some View {
        if route.page == .projects {
            ProjectLibrary(files: files, reviews: projects, families: families, snapshot: snapshot,
                           root: root, upload: $upload, canUpload: canUpload, visit: visit, preview: preview,
                           selected: $selectedProjects, requirements: $requirements)
        } else {
            ScrollViewReader { reader in
                Group {
                    if showingGrid {
                        MediaGrid(files: files, root: root, side: side, selected: $route.selected, open: open)
                    } else { table }
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    actions(files.filter { ids.contains($0.id) })
                } primaryAction: { ids in
                    if ids.count == 1, let file = files.first(where: { ids.contains($0.id) }) { open(file.entry) }
                }
                .onKeyPress(.space) {
                    guard !searching, selection.rows.count == 1 else { return .ignored }
                    preview(selection.rows[0].entry); return .handled
                }
                .onAppear { if let anchor = route.anchor { reader.scrollTo(anchor) } }
                .onChange(of: route.selected) { route.anchor = route.selected.sorted().first }
            }
        }
    }

    private var table: some View {
        Table(files, selection: $route.selected, sortOrder: $route.query.sort, columnCustomization: $columns) {
            TableColumn("Name", value: \.name) { file in
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(for: UTType(file.entry.type) ?? .data))
                        .resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(file.name).lineLimit(1).truncationMode(.middle)
                        Text(file.parent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }.help(file.id)
            }.width(min: 150, ideal: 220).customizationID("name")
            TableColumn("Size", value: \.size) { Text(bytes($0.size)).monospacedDigit() }.width(min: 70, ideal: 90).customizationID("size")
            TableColumn("Kind", value: \.kind).customizationID("kind")
            TableColumn("Modified", value: \.modified) { Text($0.entry.modified?.formatted(date: .numeric, time: .omitted) ?? "Unknown") }.customizationID("modified")
            TableColumn("Backup", value: \.backup) { file in
                VStack(alignment: .leading) {
                    Text(file.backup)
                    if let job = library.transfers.first(where: { ($0.state.active || $0.state == .queued) && (file.id == $0.target || file.id.hasPrefix($0.target + "/")) }) {
                        Text(job.state.rawValue.capitalized).font(.caption)
                    }
                }
            }.width(min: 100, ideal: 150).customizationID("backup")
            TableColumn("Location", value: \.parent).customizationID("parent").defaultVisibility(.hidden)
            TableColumn("Last Accessed", value: \.accessed) { Text($0.entry.accessed?.formatted() ?? "Unknown") }.customizationID("accessed").defaultVisibility(.hidden)
            TableColumn("Allocated", value: \.allocated) { Text(bytes($0.allocated)) }.customizationID("allocated").defaultVisibility(.hidden)
            TableColumn("Project", value: \.project).customizationID("project").defaultVisibility(.hidden)
        }
    }

    @ViewBuilder private func actions(_ rows: [IndexedFile]) -> some View {
        if !rows.isEmpty {
            Button("Save \(rows.count) to Google Drive…") { backup(rows) }.disabled(!canUpload)
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(rows.map(\.id).joined(separator: "\n"), forType: .string)
            }
        }
        if rows.count == 1, let file = rows.first {
            let entry = file.entry
            Button("Quick Look") { preview(entry) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            Button("Show Containing Folder") { enter(entry.url.deletingLastPathComponent()) }
            Button("Back Up Containing Folder…") { upload = BackupSelection(urls: [entry.url.deletingLastPathComponent()], scope: root) }.disabled(!canUpload)
            if let job = library.associated(entry), let item = library.item(job.version) {
                Button("Check Backup Contents") { library.verify([item]) }.disabled(library.job != nil)
                Button(library.pins.contains(item.id) ? "Unpin" : "Keep on This Mac") { library.togglePin(item) }.disabled(!canUpload)
            }
        }
    }
    private func enter(_ folder: URL) {
        var next = route; next.query.folder = folder; next.query.direct = false
        next.selected = []; next.anchor = nil; visit(next)
    }
    private func mediaBackup(_ entries: [Entry]) {
        guard canUpload, let root, let scan = snapshot.scan, scan.current, !entries.isEmpty else {
            message = "Rescan this folder before backing up media."; return
        }
        upload = BackupSelection(urls: entries.map(\.url), scope: root, media: MediaReview(scope: root, scan: scan, entries: entries))
    }
    private func backup(_ rows: [IndexedFile]) {
        guard canUpload, !rows.isEmpty, loaded == revision else { return }
        if route.page == .media { mediaBackup(rows.map(\.entry)); return }
        var selection = BackupSelection(urls: rows.map(\.entry.url), scope: root)
        if let group = route.group {
            selection.guided = GuidedSelection(group: group, snapshot: snapshot, entries: rows.map(\.entry), library: library)
        }
        upload = selection
    }
    private func open(_ entry: Entry) {
        let access = root?.startAccessingSecurityScopedResource() == true
        defer { if access { root?.stopAccessingSecurityScopedResource() } }
        guard entry.availableLocally, NSWorkspace.shared.open(entry.url) else {
            message = "Unable to open this file. Choose Folder to renew access or rescan."; return
        }
    }
}