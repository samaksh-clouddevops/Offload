import SwiftUI
import OffloadCore

/// Virtual records are deliberately separate from the local Explorer query and byte totals.
struct ProjectRecords: View {
    private let library = CloudLibrary.shared
    @State private var request: SaveReviewRequest?

    var body: some View {
        if let issue = library.projectIssue { Text("Needs attention · " + issue).foregroundStyle(.orange) }
        if library.catalog == nil || library.stale {
            Text("Drive status unavailable · Connect or refresh Backups to check archived projects.")
        }
        TimelineView(.periodic(from: .now, by: 15)) { time in
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(library.projects.filter { $0.state != .archived }) { record in
                    row(record, now: time.date).padding(14).guideSurface(tint: .teal)
                }
            }
        }
        .sheet(item: $request) { request in
            RestoreReview(request: request, busy: library.job != nil) { plan in
                guard library.item(request.item.id) == request.item else { return }
                library.save(request.item, using: plan)
            }
        }
        .onChange(of: library.catalog?.accountKey) { request = nil }
    }

    private func row(_ record: ProjectArchive, now: Date) -> some View {
        let verified = library.verified(record, at: now)
        let uncertain = record.state == .moving || record.state == .attention
        return VStack(alignment: .leading, spacing: 6) {
            Label(record.name, systemImage: "icloud").font(.headline)
            if uncertain {
                Text("Needs attention · Check the original folder and Trash. No move will be retried.").foregroundStyle(.orange)
            } else if !verified {
                Text("Drive status unavailable · Verify this version to refresh its status.")
            } else if record.state == .cloudOnly {
                Text("In Google Drive · Not on this Mac")
            } else {
                Text("Available locally · Drive backup verified")
            }
            Text("\(record.files) archived files · \(bytes(record.bytes)) in Drive · \(record.archived.formatted())")
            Text("Original location: " + record.source.root).textSelection(.enabled)
            Text(record.location.rawValue + " · " + record.id.uuidString).font(.caption).textSelection(.enabled)
            DisclosureGroup("Archive inventory and dependency warnings") { ProjectInventory(source: record.source) }
            if let item = library.item(record.id) {
                if verified && !uncertain {
                    OriginalRestoreButton(item: item) { request = SaveReviewRequest(item) }
                }
                WorkspaceActionGroup {
                    Button("Verify in Drive") { library.verify([item]) }.workspaceButton().disabled(library.job != nil || library.stale)
                    Button("Save to Another Folder…") { request = SaveReviewRequest(item) }
                        .workspaceButton(prominent: true).disabled(library.job != nil || !verified)
                    if verified, let link = record.driveURL { Link("Show in Drive", destination: link) }
                }
            }
        }
    }
}

#if OFFLOAD_LOCAL_CLEANUP
struct RemovalReview: View {
    let item: BackupSummary
    let stamp: ScanStamp
    let scope: URL
    let selected: URL
    private let library = CloudLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var review: ArchiveRemoval?
    @State private var accepted = false
    @State private var confirm = false
    @State private var issue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Remove Local Copy…").font(.title2.bold())
            if let review {
                let record = review.record
                Text("Move this entire folder to macOS Trash: " + record.source.root).textSelection(.enabled)
                Text("Verified in Drive · \(record.location.rawValue) · \(record.archived.formatted())")
                Text("\(record.files) files · \(bytes(record.bytes)) · No omitted items. Drive stays unchanged.")
                ProjectInventory(source: record.source)
                Toggle("I understand this archive may not reopen without those items", isOn: $accepted)
                Button("Review Move to Trash…") { confirm = true }
                    .disabled(!accepted || library.job != nil || !library.verified(record, at: Date()))
                    .confirmationDialog("Move \(record.name) (\(record.files) files) to Trash?", isPresented: $confirm, titleVisibility: .visible) {
                        Button("Move to Trash", role: .destructive) {
                            guard accepted, library.job == nil, library.verified(record, at: Date()) else { return }
                            library.run("Rechecking the project and Drive…") {
                                try await library.cloud.moveToTrash(review, acknowledged: true)
                            }
                            dismiss()
                        }
                        Button("Cancel", role: .cancel) {}
                    }
            } else if issue.isEmpty { ProgressView("Comparing this folder with the complete Drive archive…") }
            if !issue.isEmpty { Text("Needs attention · " + issue + " Review a new archive if the project changed.") }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(24).frame(width: 590)
        .task {
            do {
                review = try await library.cloud.reviewRemoval(item, selected: selected, stamp: stamp, scope: scope)
            } catch { issue = error.localizedDescription }
        }
    }
}
#endif