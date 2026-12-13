import SwiftUI
import QuickLook
import OffloadCore

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount:n,countStyle:.file) }
struct OffloadApp: App {
    @AppStorage("menuBar") private var menuBar = false
    var body: some Scene {
        WindowGroup("Offload", id: "workspace", for: String.self) { initial in
            Workspace(start: initial.wrappedValue.flatMap(SectionName.init(rawValue:)) ?? .overview)
        }
            .defaultSize(width: 1040, height: 680).commands { WorkspaceCommands() }
        Settings { OffloadSettings() }
        Window("Offload Help", id: "help") { OffloadHelp() }.defaultSize(width: 510, height: 420)
        MenuBarExtra("Offload", systemImage: "externaldrive", isInserted: $menuBar) { Companion() }
    }
}

struct WorkspaceRoute {
    var page: SectionName = .overview
    var query = ExplorerQuery()
    var group: StorageRecommendation?
    var projectScope: String?
    var selected = Set<String>()
    var anchor: String?
    var trail: [URL] = []
}

struct Workspace: View {
    init(start: SectionName) {
        _route = State(initialValue: WorkspaceRoute(page: start))
    }
    @State private var root: URL?
    @State private var snapshot: Snapshot?
    @State private var survey: ApplicationSurvey?
    @State private var route = WorkspaceRoute()
    @State private var back: [WorkspaceRoute] = []
    @State private var forward: [WorkspaceRoute] = []
    @State private var compared = Set<String>()
    @State private var previewScope: URL?
    @AppStorage("restoreScope") private var restoreScope = true
    @AppStorage("projectScanInvalidation") private var invalidation = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var message = ""
    @State private var worker: Task<Snapshot,Error>?
    @State private var preview: URL?
    @State private var duplicates: [[Entry]] = []
    @State private var comparisonMessage = ""
    @State private var hashing = false
    @State private var upload: BackupSelection?
    private let library = CloudLibrary.shared
    private func database() throws -> Index {
        let dir = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("Offload")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        return Index(path:dir.appendingPathComponent("Index.sqlite").path)
    }
    private var page: SectionName { route.page }
    private var destination: Binding<SectionName?> {
        Binding(get: { page }, set: { if let next = $0, next != page { visit(WorkspaceRoute(page: next)) } })
    }
    private func visit(_ next: WorkspaceRoute) {
        upload = nil
        back = Array((back + [route]).suffix(32)); forward = []; route = next
        preview = nil
    }
    private func navigate(_ previous: Bool) {
        upload = nil
        if previous, let next = back.popLast() { forward.append(route); route = next }
        else if !previous, let next = forward.popLast() { back.append(route); route = next }
        preview = nil
    }
    private func explore(_ folder: URL, direct: Bool) {
        var next = WorkspaceRoute(page: .explorer)
        next.query.folder = folder; next.query.direct = direct
        visit(next)
    }
    private var busy: Bool { worker != nil || hashing }
    private func refresh() {
        if page == .cloud { library.run("Refreshing catalog…") { try await library.refresh() } }
        else if let root, !busy { scan(root) }
    }
    private var canRefresh: Bool {
        page == .cloud ? library.signedIn && library.job == nil : page != .transfers && root != nil && !busy
    }
    private func showPreview(_ entry: Entry) {
        if preview == entry.url { preview = nil; return }
        releasePreview()
        if let root, root.startAccessingSecurityScopedResource() { previewScope = root }
        guard entry.availableLocally else {
            releasePreview(); message = "File unavailable or changed. Choose Folder to renew access or rescan."; return
        }
        preview = entry.url
    }
    private func releasePreview() {
        previewScope?.stopAccessingSecurityScopedResource(); previewScope = nil
    }
    @ViewBuilder private var pageContent: some View {
        if page == .cloud { CloudView() }
        else if page == .transfers { TransfersView() }
        else if page == .projects && snapshot == nil {
            ScrollView { ProjectRecords() }
            Button("Scan Folder…", action: choose).disabled(busy)
        } else if page == .analysis {
            StorageDashboard(root: root, snapshot: snapshot, survey: $survey, trail: $route.trail, explore: explore).id(snapshot?.date)
        } else if let snapshot {
            if page != .overview && page != .recommendations {
                Text(root?.path ?? "").foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            }
            if worker != nil { Label("Showing the previous completed scan", systemImage: "clock") }
            if page == .overview || page == .recommendations {
                GuidedHome(snapshot: snapshot, root: root, page: destination, choose: choose, busy: busy) { group, filter in
                    var next = WorkspaceRoute(page: .explorer, group: group)
                    next.query.members = group?.members
                    if !filter.isEmpty { next.query.kinds = [filter] }
                    visit(next)
                }.id(snapshot.date)
            } else if page == .duplicates {
                Button("Compare same-sized files") { compare(snapshot) }.disabled(busy)
                if hashing { ProgressView("Comparing file contents…") }
                if !comparisonMessage.isEmpty { Text(comparisonMessage).foregroundStyle(.secondary) }
                duplicateBrowser
            } else {
                Explorer(snapshot: snapshot, root: root, route: $route, upload: $upload,
                         message: $message, preview: showPreview, visit: visit, refresh: refresh,
                         canRefresh: canRefresh).id(page).id(snapshot.date).disabled(worker != nil)
            }
        } else {
            ScanPanel(page: page, root: root, scanning: worker != nil, progress: message, choose: choose,
                      openBackups: { destination.wrappedValue = .cloud }) {
                if let worker { worker.cancel() } else { scanMac() }
            }
        }
    }

    var body: some View { workspaceScene }

    private var workspaceScene: some View {
        NavigationSplitView {
            WorkspaceSidebar(page: destination)
        } detail: {
            VStack(alignment:.leading,spacing:16) {
                pageContent
                Spacer()
                workspaceFooter
            }.padding(16).quickLookPreview($preview).navigationTitle(page.rawValue)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: page)
        }
        .task { await restoreSavedScope() }
        .sheet(item: $upload) { BackupReview(selection: $0) }
        .onChange(of: page) {
            upload = nil
            if worker == nil { message = "" }
        }
        .onChange(of: preview) { if preview == nil { releasePreview() } }
        .onChange(of: invalidation) {
            worker?.cancel(); invalidateHistory(); snapshot = nil; duplicates = []; comparisonMessage = ""
            message = "Rescan to update local storage totals."
        }
        .onChange(of: route.selected) { preview = nil }
        .onDisappear { releasePreview() }
        .onChange(of: library.catalog?.accountKey) {
            upload = nil; invalidateHistory()
        }
        .focusedSceneValue(\.workspaceActions, sceneActions)
        .onAppear { library.open() }.toolbar { workspaceToolbar }
    }

    private var sceneActions: WorkspaceActions {
        let chooseAction: (() -> Void)? = busy ? nil : { choose() }
        let scanAction: (() -> Void)? = busy ? nil : { scanMac() }
        let refreshAction: (() -> Void)? = canRefresh ? { refresh() } : nil
        let backAction: (() -> Void)? = back.isEmpty ? nil : { navigate(true) }
        let forwardAction: (() -> Void)? = forward.isEmpty ? nil : { navigate(false) }
        let goAction: (SectionName) -> Void = { destination.wrappedValue = $0 }
        return WorkspaceActions(choose: chooseAction, scan: scanAction, refresh: refreshAction,
                                back: backAction, forward: forwardAction, go: goAction)
    }

    @ToolbarContentBuilder private var workspaceToolbar: some ToolbarContent {
            ToolbarItemGroup(placement: .navigation) {
                ControlGroup {
                    Button("Back", systemImage: "chevron.backward") { navigate(true) }.disabled(back.isEmpty)
                    Button("Forward", systemImage: "chevron.forward") { navigate(false) }.disabled(forward.isEmpty)
                }
            }
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) { ToolbarSpacer(.fixed, placement: .navigation) }
            #endif
            ToolbarItem(placement: .navigation) {
                Menu {
                    ForEach(SectionName.allCases) { section in
                        Button(section.rawValue, systemImage: section.icon) { destination.wrappedValue = section }
                    }
                } label: { Label("Go to", systemImage: "square.grid.2x2") }
                    .help("Jump to a workspace even when the sidebar is hidden")
            }
            ToolbarItemGroup(placement: .primaryAction) {
              if page != .cloud && page != .transfers && (snapshot != nil || page == .analysis) {
                Menu {
                    Button("Choose Folder…", systemImage: "folder.badge.plus", action: choose)
                    Button("Scan This Mac", systemImage: "internaldrive", action: scanMac)
                } label: { Label("Choose Folder", systemImage: "folder.badge.plus") }
                  primaryAction: { choose() }
                    .disabled(busy).help("Choose a folder or scan this Mac")
              }
              if let worker {
                if snapshot != nil || page == .analysis || page == .cloud || page == .transfers {
                    Button("Cancel scan", systemImage: "stop.circle") { worker.cancel() }.disabled(worker.isCancelled)
                }
              } else if let root, page != .cloud && page != .transfers {
                Button("Rescan",systemImage:"arrow.clockwise") { scan(root) }.disabled(hashing)
              }
            }
    }

    private func restoreSavedScope() async {
        guard restoreScope, root == nil else { return }
        if UserDefaults.standard.bool(forKey: "wholeMac") {
            let disk = URL(fileURLWithPath: "/", isDirectory: true)
            root = disk
            await loadSnapshot(disk)
            return
        }
        guard let data = UserDefaults.standard.data(forKey: "folder") else { return }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale else { message = "Select the folder again to renew access."; return }
            root = url
            await loadSnapshot(url)
        } catch {
            message = error.localizedDescription
        }
    }
    private func loadSnapshot(_ url: URL) async {
        do {
            let saved = try await database().load(url)
            if root == url, worker == nil, snapshot == nil, !Task.isCancelled { snapshot = saved }
        } catch { if root == url, worker == nil { message = error.localizedDescription } }
    }

    private func invalidateHistory() {
        upload = nil
        back = []; forward = []; preview = nil; route.selected = []; route.anchor = nil; compared = []
        if route.group != nil { route = WorkspaceRoute(page: .recommendations) }
        if route.projectScope != nil { route = WorkspaceRoute(page: .projects) }
    }

    @ViewBuilder private var statusMessage: some View {
        if !message.isEmpty && (snapshot != nil || worker == nil) {
            Text(message).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private var workspaceFooter: some View {
        HStack {
            statusMessage
            Spacer()
            activeTransferButton
        }
        .font(.caption)
    }

    @ViewBuilder private var activeTransferButton: some View {
        if page != .transfers, let active = library.transfers.first(where: { $0.state.active }) {
            Button { destination.wrappedValue = .transfers } label: {
                Label("\(active.state.rawValue.capitalized) · \(bytes(active.bytes)) / \(bytes(active.total))",
                      systemImage: active.upload ? "icloud.and.arrow.up" : "icloud.and.arrow.down")
                    .monospacedDigit()
            }.workspaceButton().help("Show active transfer")
        }
    }

    private func compare(_ scan: Snapshot) {
        hashing = true; compared = []; duplicates = []; comparisonMessage = ""
        let folder = root
        Task {
            defer { hashing = false }
            do {
                let matches = try await Task.detached(priority: .utility) {
                    let access = folder?.startAccessingSecurityScopedResource() == true
                    defer { if access { folder?.stopAccessingSecurityScopedResource() } }
                    return try DuplicateDetector.groups(scan.entries, includeLinks: true)
                }.value
                guard root == folder, snapshot?.date == scan.date else { return }
                duplicates = matches
                comparisonMessage = "\(matches.count) byte-identical groups. Shared APFS extents may reduce reclaimable space."
            } catch { comparisonMessage = error.localizedDescription }
        }
    }

    @ViewBuilder private var duplicateBrowser: some View {
        Text("Choose two members of one group to compare. Repeated disk identities are counted once; APFS sharing is unknown.").font(.callout)
        List {
            ForEach(duplicates.indices, id: \.self) { i in
                let members = duplicates[i]
                Section("Identical content · " + bytes(members.first?.size ?? 0)) {
                    ForEach(members) { file in
                        HStack {
                            Button(compared.contains(file.id) ? "Remove from comparison" : "Compare") {
                                if compared.contains(file.id) { compared.remove(file.id) }
                                else {
                                    if compared.count == 2 || !compared.isSubset(of: members.map(\.id)) { compared = [] }
                                    compared.insert(file.id)
                                }
                            }
                            row(file)
                            if members.first(where: { $0.identity == file.identity })?.id != file.id {
                                Label("Hard link", systemImage: "link").font(.caption)
                            }
                        }
                    }
                    if compared.count == 2, compared.isSubset(of: members.map(\.id)) {
                        HStack(alignment: .top) {
                            ForEach(members.filter { compared.contains($0.id) }) { file in
                                VStack(alignment: .leading) {
                                    FileThumbnail(entry: file, root: root, side: 100)
                                    Text(file.id).textSelection(.enabled)
                                    Text(file.project ?? "No indexed project")
                                    Text(file.modified?.formatted() ?? "Unknown modification date")
                                    TimelineView(.periodic(from: .now, by: 15)) { Text(library.label(file, at: $0.date)) }
                                    Button("Quick Look") { showPreview(file) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }.buttonStyle(.borderless)
    }

    func row(_ e: Entry) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(e.url.lastPathComponent).fontWeight(.medium)
                Text(e.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Text(e.advice).font(.caption)
                Text("Modified: " + (e.modified?.formatted() ?? "Unknown")).font(.caption).foregroundStyle(.secondary)
                Text("Last accessed: " + (e.accessed?.formatted() ?? "Unknown")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(bytes(e.size)).monospacedDigit()
                if library.catalog != nil {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(library.label(e, at: context.date)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .contextMenu {
            Button("Save to Google Drive…") {
                upload = BackupSelection(urls: [e.url], scope: root)
            }
            Button("Back Up Containing Folder…") { upload = BackupSelection(urls: [e.url.deletingLastPathComponent()], scope: root) }
            if let transfer = library.associated(e), let version = library.item(transfer.version) {
                Button("Check Backup Contents") { library.verify([version]) }.disabled(library.job != nil)
                Button(library.pins.contains(version.id) ? "Unpin \(version.name)" : "Keep \(version.name) on This Mac") {
                    library.togglePin(version)
                }.disabled(library.job != nil)
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([e.url]) }
            Button("Quick Look") { showPreview(e) }
        }
    }
    func scanMac() {
        let disk = URL(fileURLWithPath:"/",isDirectory:true)
        UserDefaults.standard.set(true,forKey:"wholeMac"); beginScope(disk)
    }
    func choose() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.prompt = "Scan Folder"
        panel.message = "Choose a folder to see what’s taking up space. Nothing will be uploaded or deleted."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { let grant = try url.bookmarkData(options:[.withSecurityScope,.securityScopeAllowOnlyReadAccess],includingResourceValuesForKeys:nil,relativeTo:nil); UserDefaults.standard.set(grant,forKey:"folder"); UserDefaults.standard.set(false,forKey:"wholeMac"); beginScope(url) } catch { message = error.localizedDescription }
    }
    private func beginScope(_ url: URL) {
        let target: SectionName = page == .cloud || page == .transfers ? .overview : page
        invalidateHistory()
        if root != url { snapshot = nil }
        root = url; route = WorkspaceRoute(page: target); scan(url)
    }
    func scan(_ url: URL) {
        guard worker == nil else { return }
        let db: Index
        do { db = try database() }
        catch { message = error.localizedDescription; return }
        upload = nil; comparisonMessage = ""
        route.selected = []; duplicates = []; compared = []; message = "Scanning…"
        let task = Task.detached(priority:.utility) {
            let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
            let result = try Scanner.scan(url) { count in
                Task { @MainActor in
                    if worker != nil, root == url { message = "Scanned \(count) files…" }
                }
            }
            return try await db.save(result, root: url)
        }
        worker = task
        Task {
            defer { worker = nil }
            do {
                let saved = try await task.value
                guard saved.date.timeIntervalSince1970 > invalidation else { return }
                invalidateHistory(); snapshot = saved; message = "Scan complete."
                if !library.projects.isEmpty { await library.loadProjects(reconcile: true) }
            }
            catch { message = task.isCancelled ? "Scan cancelled." : error.localizedDescription }
        }
    }
}
