import SwiftUI
import OffloadCore

struct MediaGrid: View {
    let files: [IndexedFile]
    let root: URL?
    let side: CGFloat
    @Binding var selected: Set<String>
    let open: (Entry) -> Void
    @State private var anchor: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: side + 24))], spacing: 12) {
                ForEach(files) { file in
                    let marked = selected.contains(file.id)
                    Button { select(file) } label: {
                        VStack {
                            FileThumbnail(entry: file.entry, root: root, side: side)
                                .overlay(alignment: .topTrailing) {
                                    if marked {
                                        Image(systemName: "checkmark.circle.fill").font(.title2)
                                            .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                                            .padding(4).accessibilityHidden(true)
                                    }
                                }
                            Text(file.name).lineLimit(1).truncationMode(.middle)
                            Text(bytes(file.size)).font(.caption).foregroundStyle(.secondary)
                        }.padding(8).frame(maxWidth: .infinity)
                            .background(marked ? Color.accentColor.opacity(0.14) : .clear,
                                        in: RoundedRectangle(cornerRadius: 14))
                            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(marked ? Color.accentColor : .clear, lineWidth: 2) }
                            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: marked)
                    }.buttonStyle(.plain).help(file.id)
                    .accessibilityAddTraits(marked ? .isSelected : [])
                    .simultaneousGesture(TapGesture(count: 2).onEnded { open(file.entry) })
                    .id(file.id)
                }
            }.padding(6)
        }
    }

    private func select(_ file: IndexedFile) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor, let start = files.firstIndex(where: { $0.id == anchor }),
           let end = files.firstIndex(where: { $0.id == file.id }) {
            selected = Set(files[min(start, end)...max(start, end)].map(\.id)); return
        }
        anchor = file.id
        if flags.contains(.command) {
            if !selected.insert(file.id).inserted { selected.remove(file.id) }
        } else { selected = [file.id] }
    }
}

struct ProjectLibrary: View {
    let files: [IndexedFile]
    let reviews: [String: ProjectReview]
    let families: [String: [RevisionFamily]]
    let snapshot: Snapshot
    let root: URL?
    @Binding var upload: BackupSelection?
    let canUpload: Bool
    let visit: (WorkspaceRoute) -> Void
    let preview: (Entry) -> Void
    @Binding var selected: Set<String>
    @Binding var requirements: [String: String]
    private let library = CloudLibrary.shared

    private var eligible: Set<String> {
        let pending = Set(library.transfers.filter { $0.upload && ($0.state.active || $0.state == .queued) }.map(\.target))
        return Set(reviews.keys).subtracting(pending)
    }

    private func choose(_ paths: Set<String>, automatic: Bool) {
        guard canUpload, !library.stale, let root, let scan = snapshot.scan, scan.current,
              let account = library.catalog?.accountKey, !paths.isEmpty, paths.isSubset(of: eligible) else { return }
        let requests = paths.sorted().map { path in
            let sessions = reviews[path]?.sessions.map { String($0.id.dropFirst(path.count + 1)) } ?? []
            let declared = (requirements[path] ?? "").split(whereSeparator: \.isNewline).map(String.init)
            return ProjectArchiveReview(folder: URL(fileURLWithPath: path, isDirectory: true), account: account,
                                        scan: scan, scope: root, required: Set(sessions + declared).sorted())
        }
        upload = BackupSelection(urls: requests.map(\.folder), scope: root, automatic: automatic,
                                 projects: requests, location: .music)
    }

    private func batchControls(_ visible: Set<String>, allowed: Set<String>) -> some View {
        let chosen = selected.intersection(allowed)
        return VStack(alignment: .leading, spacing: 6) {
            WorkspaceActionGroup {
                Button("Select Visible") { selected = visible.intersection(allowed) }
                Button("Select All Eligible (\(allowed.count))") { selected = allowed }
                Button("Clear Selection") { selected = [] }.disabled(selected.isEmpty)
            }
            Text("\(chosen.count) selected · \(chosen.subtracting(visible).count) outside filters. Whole folders, including hidden files, are checked before approval.").font(.caption)
            WorkspaceActionGroup {
                Button("Back Up Selected Projects…") { choose(chosen, automatic: false) }.workspaceButton(prominent: true)
                Button("Automatically Back Up Music Projects…") { choose(chosen, automatic: true) }
                    .workspaceButton().disabled(snapshot.scan?.coverage.status != .withinPolicy)
            }.disabled(!canUpload || chosen.isEmpty || library.stale || snapshot.scan?.current != true)
        }
        .onChange(of: allowed, initial: true) { selected.formIntersection(allowed) }
    }

    var body: some View {
        let groups = Dictionary(grouping: files, by: \.project)
        let allowed = eligible
        batchControls(Set(groups.keys), allowed: allowed)
        Text("Open a project to compare sessions or review a folder backup. Dates and names don’t prove a final version. External samples, plug-ins and licenses are not verified.")
            .font(.callout).foregroundStyle(.secondary)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ProjectRecords()
                ForEach(groups.keys.sorted(), id: \.self) { path in
                    if let members = groups[path], let review = reviews[path] {
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle("Select \(path)", isOn: Binding(get: { selected.contains(path) }, set: { value in
                                if value { selected.insert(path) } else { selected.remove(path) }
                            })).toggleStyle(.checkbox).disabled(!allowed.contains(path))
                            project(path, members, review)
                            ProjectPanel(folder: URL(fileURLWithPath: path, isDirectory: true), review: review,
                                         families: families[path] ?? [], snapshot: snapshot, root: root,
                                         upload: $upload, canUpload: canUpload, dependencies: Binding(
                                            get: { requirements[path] ?? "" }, set: { requirements[path] = $0 }))
                        }.padding(16).guideSurface(tint: .purple)
                    }
                }
            }.padding(4)
        }
    }

    private func project(_ path: String, _ members: [IndexedFile], _ review: ProjectReview) -> some View {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let matches = Set(members.map(\.id))
        let summary = FileSelection(visible: members, ids: matches)
        let changed = members.compactMap(\.entry.modified).max()?.formatted() ?? "Unknown"
        let sessions = review.sessions.filter { matches.contains($0.id) }
        return DisclosureGroup {
          VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text(path).textSelection(.enabled).foregroundStyle(.secondary)
            Text("Whole indexed project: \(review.sessions.count) sessions · \(review.audio) audio files · \(review.otherAssets) other assets")
            if review.pinned { Label("Keep local · contains a pinned item", systemImage: "pin") }
            if review.conflicting { Label("Compare changed backup contents first", systemImage: "exclamationmark.triangle") }
            if review.audio == 0 { Text("No indexed audio found. External or missing samples cannot be ruled out.") }
            WorkspaceActionGroup {
                Button("Inspect Matching Files") {
                    var route = WorkspaceRoute(page: .explorer)
                    route.query.members = matches; route.query.folder = folder
                    route.projectScope = path
                    visit(route)
                }.workspaceButton(prominent: true)
                if CloudLibrary.shared.catalog == nil {
                    Button("Connect Google Drive…") { visit(WorkspaceRoute(page: .cloud)) }.workspaceButton()
                }
            }
            Text("Folder backup includes unfiltered and hidden files. Keep the local project until dependencies are checked.").font(.caption)
            if sessions.isEmpty {
                Text(review.sessions.isEmpty ? "No individual session files indexed in this folder." : "No sessions match your filters. Clear filters to see the timeline.")
            } else {
                Text("Matching sessions · newest modification first").font(.headline)
                ForEach(sessions) { file in session(file, review) }
            }
          }.padding(.top, 6).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(spacing: 14) {
                projectArtwork(folder, review)
                VStack(alignment: .leading, spacing: 4) {
                    Text(folder.lastPathComponent).font(.title3.bold()).lineLimit(1).truncationMode(.middle).help(path)
                    Text("\(daw(folder, review.sessions)) · \(members.count) matching files · \(summary.logical.map(bytes) ?? "Unknown size")")
                    Text("Last matching change: \(changed)").font(.callout).foregroundStyle(.secondary)
                    Text("\(summary.verified) of \(members.count) matching files verified").font(.caption)
                    if summary.verified > 0 {
                        ComparisonBar(fraction: Double(summary.verified) / Double(members.count), tint: .purple)
                            .frame(maxWidth: 220)
                    }
                    if review.conflicting {
                        Label("Backup differs · compare before archiving", systemImage: "exclamationmark.triangle").font(.callout)
                    } else if review.pinned {
                        Label("Pinned files · keep local", systemImage: "pin.fill").font(.callout)
                    } else {
                        Label("Check external samples and plug-ins", systemImage: "checklist").font(.callout)
                    }
                }
            }.padding(.vertical, 4)
        }
    }

    private func projectArtwork(_ folder: URL, _ review: ProjectReview) -> some View {
        let format = folder.pathExtension.lowercased() == "logicx" ? "logicx" : review.sessions.first?.entry.url.pathExtension.lowercased()
        let style: (symbol: String, color: Color) = switch format {
        case "als": ("slider.vertical.3", .indigo)
        case "flp": ("pianokeys", .orange)
        case "logicx": ("waveform", .blue)
        default: ("music.note.list", .purple)
        }
        return Image(systemName: style.symbol).font(.title).foregroundStyle(.white)
            .frame(width: 60, height: 60).background(style.color.gradient, in: RoundedRectangle(cornerRadius: 16))
            .accessibilityHidden(true)
    }

    private func session(_ file: IndexedFile, _ review: ProjectReview) -> some View {
        HStack(spacing: 12) {
            Rectangle().fill(Color.purple.opacity(0.3)).frame(width: 2)
                .overlay { Circle().fill(Color.purple).frame(width: 9, height: 9) }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(file.entry.modified?.formatted() ?? "Unknown date").font(.caption).monospacedDigit()
                Text(file.name).font(.headline).lineLimit(1).truncationMode(.middle).help(file.id)
                Text("\(bytes(file.size)) · \(file.backup)").font(.callout)
                Text(review.assessment(file)).font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 4)
            Spacer()
            Button("Quick Look") { preview(file.entry) }.workspaceButton().accessibilityLabel("Quick Look: \(file.name)")
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func daw(_ folder: URL, _ sessions: [IndexedFile]) -> String {
        let names = ["flp": "FL Studio", "als": "Ableton Live", "logicx": "Logic Pro"]
        let types = Set(([folder] + sessions.map(\.entry.url)).compactMap { names[$0.pathExtension.lowercased()] })
        return types.isEmpty ? "Music project" : types.sorted().joined(separator: ", ")
    }
}