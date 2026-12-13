import SwiftUI
import OffloadCore

struct LocalCopySelection: Identifiable {
    let id = UUID()
    let files: [Entry]
    let installers: Bool
}

/// Evidence only. No local removal adapter is available for individual files.
struct LocalCopyReview: View {
    let selection: LocalCopySelection
    private let library = CloudLibrary.shared
    @Environment(\.dismiss) private var dismiss

    private var uploads: [String: UUID] {
        let account = library.catalog?.accountKey
        return library.transfers.reduce(into: [:]) { result, job in
            if job.upload && job.state == .complete && job.verified != nil && job.account == account {
                result[job.target] = job.version
            }
        }
    }

    var body: some View {
        let receipts = uploads
        let versions = Set(selection.files.compactMap { receipts[$0.id] })
        let items = library.catalog?.versions.filter { versions.contains($0.id) } ?? []
        let visible = Set(items.map(\.id))
        VStack(alignment: .leading, spacing: 12) {
            Text(selection.installers ? "Installer Review" : "Review Local Copies").font(.title2.bold())
            Text("\(selection.files.count) selected · Logical sizes are not guaranteed savings. APFS and hard links may share storage.")
            if selection.installers {
                Text("Publisher, signature, installation and replacement availability are unverified. Neither age nor name proves an installer is redundant.")
            }
            TimelineView(.periodic(from: .now, by: 15)) { time in
                List(selection.files) { file in
                    VStack(alignment: .leading) {
                        Text(file.id).textSelection(.enabled)
                        Text("\(file.type) · \(bytes(file.size)) indexed").font(.caption)
                        if !library.stale, library.historyWarning == nil, let version = receipts[file.id],
                           visible.contains(version), let check = library.checks[version],
                           check.path == file.id, check.status(for: file, at: time.date) == .backed {
                            Text("Matched local and Drive checks · \(version.uuidString)")
                            if let estimate = check.reviewBytes(for: file, at: time.date), !library.pins.contains(version) {
                                Text("Verified logical size: \(bytes(estimate)) · Actual space recovered may be smaller.").font(.caption)
                            }
                        } else { Text("No current matching Drive and local check. Keep this copy.").foregroundStyle(.orange) }
                        if file.project != nil { Text("Project asset · inspect dependencies before any local change.") }
                        Text(library.label(file, at: time.date)).font(.caption)
                    }
                }
            }
            Text("Move to Trash is unavailable until local recovery checks pass. Nothing will be removed.").font(.callout)
            HStack {
                Button("Recheck Local and Drive Copies") {
                    library.verify(items)
                }.disabled(items.isEmpty || library.job != nil || !library.signedIn)
                Button("Move to Trash…") {}.disabled(true)
                Spacer()
                Button("Keep Local") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(minWidth: 520, minHeight: 420)
    }
}