import SwiftUI
import QuickLook
import Charts
import OffloadCore

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount:n,countStyle:.file) }
enum SectionName: String, CaseIterable, Identifiable {
    case overview = "Overview", analysis = "Smart Storage", explorer = "Storage Explorer", projects = "Music Projects", media = "Media Library", review = "Installer Review", duplicates = "Duplicates", cloud = "Cloud Archive"
    case transfers = "Transfers"
    var id: Self { self }
    var icon: String { switch self { case .overview: "chart.bar"; case .analysis: "chart.bar.xaxis"; case .explorer: "internaldrive"; case .projects: "pianokeys"; case .media: "photo.on.rectangle"; case .review: "shippingbox"; case .duplicates: "square.on.square"; case .cloud: "icloud"; case .transfers: "arrow.up.arrow.down" } }
}
struct OffloadApp: App {
    var body: some Scene { WindowGroup("Offload") { Workspace() }.defaultSize(width:1040,height:680) }
}
struct Workspace: View {
    @State private var root: URL?
    @State private var snapshot: Snapshot?
    @State private var survey: ApplicationSurvey?
    @State private var page: SectionName? = .overview
    @State private var query = ""
    @State private var message = ""
    @State private var worker: Task<Snapshot,Error>?
    @State private var preview: URL?
    @State private var duplicates: [[Entry]] = []
    @State private var hashing = false
    @State private var category = ""
    @State private var ordering = "Largest first"
    @State private var reviewOnly = false
    @State private var selected: Set<String> = []
    @State private var upload: BackupSelection?
    private let library = CloudLibrary.shared
    private func database() throws -> Index {
        let dir = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("Offload")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        return Index(path:dir.appendingPathComponent("Index.sqlite").path)
    }
    var visible: [Entry] {
        (snapshot?.entries ?? []).filter { e in
            (!reviewOnly || e.advice.hasPrefix("Archive candidate")) && (query.isEmpty || e.url.path.localizedCaseInsensitiveContains(query)) && (category.isEmpty || e.category == category) &&
            (page != .projects || e.project != nil) && (page != .review || e.category == "Installers") && (page != .media || ["Images","Audio","Video"].contains(e.category))
        }.sorted {
            switch ordering {
            case "Largest first": return $0.size > $1.size
            case "Least recently accessed": return ($0.accessed ?? .distantFuture) < ($1.accessed ?? .distantFuture)
            default: return $0.id.localizedStandardCompare($1.id) == .orderedAscending
            }
        }
    }
    var body: some View {
        NavigationSplitView {
            List(selection:$page) {
                Section("Workspace") {
                    ForEach(SectionName.allCases.filter { $0 != .cloud && $0 != .transfers }) { item in
                        Label(item.rawValue,systemImage:item.icon).tag(item)
                    }
                }
                Section("Cloud") {
                    Label(SectionName.cloud.rawValue,systemImage:"icloud").tag(SectionName.cloud)
                    Label(SectionName.transfers.rawValue,systemImage:SectionName.transfers.icon).tag(SectionName.transfers)
                }
            }.listStyle(.sidebar).navigationSplitViewColumnWidth(min:176,ideal:200)
            .navigationTitle("Offload")
        } detail: {
            VStack(alignment:.leading,spacing:16) {
                Text(page?.rawValue ?? "Overview").font(.largeTitle.bold())
                if page == .cloud { CloudView() }
                else if page == .transfers { TransfersView() }
                else if page == .analysis {
                    StorageDashboard(root: root, snapshot: snapshot, survey: $survey).id(snapshot?.date)
                } else if let snapshot {
                    Text(root?.path ?? "").foregroundStyle(.secondary).textSelection(.enabled)
                    if page == .overview {
                        let groups = Dictionary(grouping:snapshot.entries,by: \.category).mapValues { $0.reduce(Int64(0)) { $0 + $1.size } }
                        let candidates = snapshot.entries.filter { $0.advice.hasPrefix("Archive candidate") }
                        ScrollView { VStack(alignment:.leading,spacing:14) {
                        Button("Explore large folders and app caches", systemImage: "chart.bar.xaxis") { page = .analysis }
                        if !candidates.isEmpty {
                            Button("Review \(candidates.count) older media files for archival?") { reviewOnly = true; category = ""; query = ""; page = .explorer }
                        }
                        Text("Indexed storage").font(.title2)
                        Chart(groups.keys.sorted(),id: \.self) { key in BarMark(x:.value("Logical bytes",groups[key] ?? 0),y:.value("Category",key)).foregroundStyle(CategoryButton.appearance(key).1) }.frame(height:160)
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:165))],spacing:8) {
                            ForEach(groups.keys.sorted(),id: \.self) { key in
                                CategoryButton(name:key,size:bytes(groups[key] ?? 0)) {
                                    reviewOnly = false; query = ""; page = .explorer; category = key
                                }
                            }
                        }
                        if let root, let v = try? root.resourceValues(forKeys:[.volumeAvailableCapacityKey,.volumeTotalCapacityKey]) { Text("\(bytes(Int64(v.volumeAvailableCapacity ?? 0))) available of \(bytes(Int64(v.volumeTotalCapacity ?? 0)))") }
                        Text("\(snapshot.entries.count) files · \(snapshot.skipped) skipped or inaccessible · \(snapshot.date.formatted())").font(.caption)
                        }.padding(2) }
                    } else if page == .duplicates {
                        Button("Compare same-sized files") {
                            hashing = true
                            let folder = root
                            Task {
                                defer { hashing = false }
                                do {
                                    duplicates = try await Task.detached(priority:.utility) {
                                        let access = folder?.startAccessingSecurityScopedResource() == true
                                        defer { if access { folder?.stopAccessingSecurityScopedResource() } }
                                        return try DuplicateDetector.groups(snapshot.entries)
                                    }.value
                                    message = "\(duplicates.count) byte-identical groups. Shared APFS extents may reduce reclaimable space."
                                } catch { message = error.localizedDescription }
                            }
                        }.disabled(hashing)
                        List { ForEach(duplicates.indices,id: \.self) { i in Section("Identical content · "+bytes(duplicates[i][0].size)) { ForEach(duplicates[i]) { row($0) } } } }
                    } else {
                        HStack { TextField("Search paths",text:$query); Picker("Sort",selection:$ordering) { ForEach(["Largest first","Name","Least recently accessed"],id: \.self) { Text($0) } }; if reviewOnly { Button("Show all files") { reviewOnly = false } }; if !category.isEmpty { Button("Clear "+category) { category = "" } } }
                        if page == .projects {
                            let groups = Dictionary(grouping:visible) { $0.project ?? "" }
                            List(groups.keys.sorted(),id: \.self) { key in DisclosureGroup(URL(fileURLWithPath:key).lastPathComponent+" · "+String(groups[key]?.count ?? 0)+" files") { ForEach(groups[key] ?? []) { row($0) } } }
                        } else {
                            if page == .explorer {
                                HStack {
                                    Button("Save to Google Drive…") {
                                        upload = BackupSelection(urls: visible.filter { selected.contains($0.id) }.map(\.url), scope: root)
                                    }.disabled(selected.isEmpty || library.job != nil)
                                    Button("Choose Files or Folders…") { upload = BackupSelection.choose() }
                                    Button("Check Backups") { library.verify(library.catalog?.versions ?? []) }
                                        .disabled(library.catalog == nil || library.job != nil)
                                }
                            }
                            List(visible, selection: $selected) { row($0).tag($0.id) }
                        }
                    }
                } else {
                    ScanPanel(scanning:worker != nil,progress:message) {
                        if let worker { worker.cancel() } else { scanMac() }
                    }
                }
                Spacer()
                if !message.isEmpty && (snapshot != nil || worker == nil || page == .cloud) { Text(message).foregroundStyle(.secondary).accessibilityLabel(message) }
            }.padding(24).quickLookPreview($preview)
        }.sheet(item: $upload) { BackupReview(selection: $0) }
        .onChange(of: page) { selected.removeAll() }
        .onChange(of: query) { selected.removeAll() }
        .onAppear { library.open() }.toolbar {
            Button("Scan This Mac",systemImage:"internaldrive",action:scanMac).disabled(worker != nil || hashing)
            Button("Choose Folder",systemImage:"folder.badge.plus",action:choose).disabled(worker != nil || hashing)
            if let worker { Button("Cancel scan") { worker.cancel() } }
            else if let root { Button("Rescan",systemImage:"arrow.clockwise") { scan(root) }.disabled(hashing) }
        }.task {
            if UserDefaults.standard.bool(forKey:"wholeMac") {
                let disk = URL(fileURLWithPath:"/",isDirectory:true); root = disk
                do { snapshot = try await database().load(disk) } catch { message = error.localizedDescription }; return
            }
            guard let data = UserDefaults.standard.data(forKey:"folder") else { return }
            do {
                var stale = false
                let url = try URL(resolvingBookmarkData:data,options:[.withSecurityScope,.withoutUI],relativeTo:nil,bookmarkDataIsStale:&stale)
                guard !stale else { message = "Select the folder again to renew access."; return }
                root = url; snapshot = try await database().load(url)
            } catch { message = error.localizedDescription }
        }
    }
    func row(_ e: Entry) -> some View {
        HStack { VStack(alignment:.leading) { Text(e.url.lastPathComponent).fontWeight(.medium); Text(e.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary); Text(e.advice).font(.caption); Text("Last accessed: "+(e.accessed?.formatted() ?? "Unknown")).font(.caption).foregroundStyle(.secondary) }; Spacer(); Text(bytes(e.size)).monospacedDigit() }
        .overlay(alignment: .bottomTrailing) {
            if page == .explorer {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(library.label(e, at: context.date)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .contextMenu {
            Button("Save to Google Drive…") {
                let urls = selected.contains(e.id) ? visible.filter { selected.contains($0.id) }.map(\.url) : [e.url]
                upload = BackupSelection(urls: urls, scope: root)
            }
            Button("Back Up Containing Folder…") { upload = BackupSelection(urls: [e.url.deletingLastPathComponent()], scope: root) }
            if let transfer = library.associated(e), let version = library.item(transfer.version) {
                Button("Check Backup Contents") { library.verify([version]) }.disabled(library.job != nil)
                Button(library.pins.contains(version.id) ? "Unpin \(version.name)" : "Keep \(version.name) on This Mac") {
                    library.togglePin(version)
                }.disabled(library.job != nil)
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([e.url]) }
            Button("Quick Look") { preview = e.url }
        }
    }
    func scanMac() {
        let disk = URL(fileURLWithPath:"/",isDirectory:true)
        UserDefaults.standard.set(true,forKey:"wholeMac"); root = disk; snapshot = nil; reviewOnly = false; category = ""; scan(disk)
    }
    func choose() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { let grant = try url.bookmarkData(options:[.withSecurityScope,.securityScopeAllowOnlyReadAccess],includingResourceValuesForKeys:nil,relativeTo:nil); UserDefaults.standard.set(grant,forKey:"folder"); UserDefaults.standard.set(false,forKey:"wholeMac"); reviewOnly = false; root = url; snapshot = nil; category = ""; scan(url) } catch { message = error.localizedDescription }
    }
    func scan(_ url: URL) {
        guard worker == nil else { return }
        selected.removeAll(); duplicates = []; message = "Scanning…"
        let task = Task.detached(priority:.utility) {
            let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try Scanner.scan(url) { count in Task { @MainActor in message = "Scanned \(count) files…" } }
        }
        worker = task
        Task {
            defer { worker = nil }
            do { let result = try await task.value; try await database().save(result,root:url); snapshot = result; message = "Scan complete." }
            catch { message = task.isCancelled ? "Scan cancelled." : error.localizedDescription }
        }
    }
}
