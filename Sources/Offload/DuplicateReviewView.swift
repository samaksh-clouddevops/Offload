import SwiftUI
import CryptoKit
import OffloadCore

struct DuplicateReviewView<Row: View>: View {
    let snapshot: Snapshot
    let root: URL?
    let preview: (Entry) -> Void
    let row: (Entry) -> Row
    private let library = CloudLibrary.shared
    @AppStorage("duplicateReviewHistory") private var stored = Data()
    @State private var report: DuplicateReport?
    @State private var compared = Set<String>()
    @State private var running = false
    @State private var issue = ""
    @State private var showAll = false

    private var history: DuplicateReviewHistory {
        (try? JSONDecoder().decode(DuplicateReviewHistory.self, from: stored)) ?? DuplicateReviewHistory()
    }

    private var context: Data {
        var data = library.pinDigest
        data.append(contentsOf: (library.catalog?.accountKey ?? "offline").utf8)
        return Data(SHA256.hash(data: data))
    }

    var body: some View {
        WorkspaceActionGroup {
            Button(running ? "Cancel Comparison" : "Compare same-sized files") {
                report = nil; compared = []; issue = ""; running.toggle()
            }.workspaceButton(prominent: !running)
            if running { ProgressView("Comparing file contents…").controlSize(.small) }
            if report != nil { Toggle("Show reviewed and deferred groups", isOn: $showAll) }
        }
        .task(id: running) { if running { await compare() } }
        Text("Choose two paths in one group to compare. Hard links share one file. Matching content does not guarantee reclaimable space.")
            .font(.callout).foregroundStyle(.secondary)
        if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
        if let report {
            TimelineView(.periodic(from: .now, by: 30)) { time in
                if snapshot.scan?.current == true {
                    results(report, now: time.date)
                } else { Text("This scan is out of date. Rescan before comparing again.") }
            }
        }
    }

    private func compare() async {
        guard let root, snapshot.scan != nil else { running = false; issue = "Rescan before comparing."; return }
        let scan = snapshot
        let work = Task.detached(priority: .utility) {
            let access = root.startAccessingSecurityScopedResource()
            defer { if access { root.stopAccessingSecurityScopedResource() } }
            return try DuplicateDetector.review(scan, under: root)
        }
        do {
            let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            try Task.checkCancellation()
            report = result
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        if !Task.isCancelled { running = false }
    }

    @ViewBuilder private func results(_ report: DuplicateReport, now: Date) -> some View {
        let saved = history, current = context
        let visible = showAll ? report.groups : report.groups.filter {
            saved.decision(for: $0, context: current, now: now) == nil
        }
        Text("\(report.groups.count) byte-identical groups · \(visible.count) shown · \(report.unverified.count) unverified paths")
        if !report.unverified.isEmpty {
            DisclosureGroup("Changed or unreadable · Rescan to retry") {
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(report.unverified) { file in Text(file.id).textSelection(.enabled) }
                    }
                }.frame(maxHeight: 140)
            }
        }
        List(visible) { group in
            DisclosureGroup {
                controls(group, decision: saved.decision(for: group, context: current, now: now))
                ForEach(group.members) { file in member(file, in: group) }
                if compared.count == 2, compared.isSubset(of: group.members.map(\.id)) {
                    HStack(alignment: .top) {
                        ForEach(group.members.filter { compared.contains($0.id) }) { file in
                            VStack(alignment: .leading) {
                                FileThumbnail(entry: file, root: root, side: 100)
                                Text(file.id).textSelection(.enabled)
                                Text(file.project ?? "No indexed project")
                                Text(file.modified?.formatted() ?? "Unknown modification date")
                                Text(library.label(file, at: now))
                                Button("Quick Look") { preview(file) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            } label: {
                Text("\(group.members[0].url.lastPathComponent) · \(bytes(group.members[0].size)) each · \(group.independent) independent files · \(group.members.count) paths")
            }
        }.buttonStyle(.borderless)
    }

    @ViewBuilder private func controls(_ group: DuplicateReport.Group, decision: DuplicateReviewHistory.Decision?) -> some View {
        if group.reviewKey == nil {
            Text("Incomplete comparison. Resolve access gaps and rescan before saving a decision.").foregroundStyle(.orange)
        } else {
            WorkspaceActionGroup {
                switch decision {
                case .reviewed: Text("Reviewed")
                case .remind(let date): Text("Remind me on " + date.formatted())
                case nil:
                    Button("Mark Reviewed") { save(.reviewed, group) }
                    Button("Remind Me in 7 Days") { save(.remind(Date().addingTimeInterval(7 * 86400)), group) }
                }
                if decision != nil { Button("Reopen Review") { save(nil, group) } }
            }
        }
    }

    private func save(_ decision: DuplicateReviewHistory.Decision?, _ group: DuplicateReport.Group) {
        guard snapshot.scan?.current == true else { issue = "Rescan before saving a decision."; return }
        var updated = history
        updated.set(decision, for: group, context: context, now: Date())
        do { stored = try JSONEncoder().encode(updated); compared = [] }
        catch { issue = error.localizedDescription }
    }

    private func member(_ file: Entry, in group: DuplicateReport.Group) -> some View {
        HStack {
            Button(compared.contains(file.id) ? "Remove from comparison" : "Compare") {
                if compared.remove(file.id) != nil { return }
                if compared.count == 2 || !compared.isSubset(of: group.members.map(\.id)) { compared = [] }
                compared.insert(file.id)
            }
            row(file)
            if file.project != nil { Label("Project", systemImage: "music.note").font(.caption) }
            if group.members.first(where: { $0.identity == file.identity })?.id != file.id {
                Label("Hard link", systemImage: "link").font(.caption)
            }
        }
    }
}