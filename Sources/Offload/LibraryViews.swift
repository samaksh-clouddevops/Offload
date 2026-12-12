import SwiftUI
import OffloadCore

struct MediaGrid: View {
    let files: [IndexedFile]
    let root: URL?
    let side: CGFloat
    @Binding var selected: Set<String>
    let open: (Entry) -> Void
    @State private var anchor: String?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: side + 24))], spacing: 12) {
                ForEach(files) { file in
                    Button { select(file) } label: {
                        VStack {
                            FileThumbnail(entry: file.entry, root: root, side: side)
                            Text(file.name).lineLimit(1).truncationMode(.middle)
                            Text(bytes(file.size)).font(.caption).foregroundStyle(.secondary)
                        }.padding(8).frame(maxWidth: .infinity)
                            .background(selected.contains(file.id) ? Color.accentColor.opacity(0.22) : .clear,
                                        in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(.plain).help(file.id)
                    .accessibilityAddTraits(selected.contains(file.id) ? .isSelected : [])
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
    let root: URL?
    @Binding var upload: BackupSelection?
    let canUpload: Bool
    let visit: (WorkspaceRoute) -> Void
    let preview: (Entry) -> Void

    var body: some View {
        let groups = Dictionary(grouping: files, by: \.project)
        Text("Folder association only. Dates and names do not establish a final version. External samples, plug-ins and licenses are not verified.")
            .font(.callout).foregroundStyle(.secondary)
        List(groups.keys.sorted(), id: \.self) { path in
            if let members = groups[path], let review = reviews[path] { project(path, members, review) }
        }.buttonStyle(.borderless)
    }

    private func project(_ path: String, _ members: [IndexedFile], _ review: ProjectReview) -> some View {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let summary = FileSelection(visible: members, ids: Set(members.map(\.id)))
        let changed = members.compactMap(\.entry.modified).max()?.formatted() ?? "Unknown"
        let matches = Set(members.map(\.id))
        let sessions = review.sessions.filter { matches.contains($0.id) }
        return DisclosureGroup {
            Text(path).textSelection(.enabled)
            Text("Whole indexed project: \(review.sessions.count) sessions · \(review.audio) audio files · \(review.otherAssets) other assets")
            if review.pinned { Label("Keep local · contains a pinned item", systemImage: "pin") }
            if review.conflicting { Label("Compare changed backup contents first", systemImage: "exclamationmark.triangle") }
            if review.audio == 0 { Text("No indexed audio found. External or missing samples cannot be ruled out.") }
            HStack {
                Button("Inspect Matching Members") {
                    var route = WorkspaceRoute(page: .explorer)
                    route.query.members = Set(members.map(\.id)); route.query.folder = folder
                    route.projectScope = path
                    visit(route)
                }
                Button("Back Up Entire Folder…") { upload = BackupSelection(urls: [folder], scope: root, location: .music) }.disabled(!canUpload)
            }
            Text("Folder backup includes unfiltered and hidden files. Keep the local project until dependencies are checked.").font(.caption)
            if !sessions.isEmpty { Text("Related sessions · newest modification first").font(.headline) }
            ForEach(sessions) { file in
                HStack {
                    VStack(alignment: .leading) {
                        Text(file.name).help(file.id)
                        Text(review.assessment(file)).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(file.entry.modified?.formatted() ?? "Unknown")
                    Spacer(); Text(bytes(file.size)); Text(file.backup)
                    Button("Quick Look") { preview(file.entry) }
                }
            }
        } label: {
            VStack(alignment: .leading) {
                Label(folder.lastPathComponent, systemImage: "pianokeys").font(.headline)
                Text("\(daw(folder, sessions)) · \(members.count) matching files · \(summary.logical.map(bytes) ?? "Unknown size") · \(summary.verified) verified")
                Text("Latest known change: \(changed)").foregroundStyle(.secondary)
            }.padding(.vertical, 4)
        }
    }

    private func daw(_ folder: URL, _ sessions: [IndexedFile]) -> String {
        let names = ["flp": "FL Studio", "als": "Ableton Live", "logicx": "Logic Pro"]
        let types = Set(([folder] + sessions.map(\.entry.url)).compactMap { names[$0.pathExtension.lowercased()] })
        return types.isEmpty ? "Music project" : types.sorted().joined(separator: ", ")
    }
}