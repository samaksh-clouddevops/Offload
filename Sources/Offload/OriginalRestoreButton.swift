import SwiftUI
import OffloadCore

struct OriginalRestoreButton: View {
    let item: BackupSummary
    let alternate: () -> Void
    private let library = CloudLibrary.shared
    @State private var issue = ""
    @State private var preparing = false

    var body: some View {
        if let source = library.transfers.last(where: {
            $0.upload && $0.version == item.id && $0.state == .complete && $0.verified != nil
        }) {
            VStack(alignment: .leading) {
                Text(source.target).font(.caption).textSelection(.enabled)
                Button(preparing ? "Checking Original Location…" : "Restore to Original Location") { preparing = true }
                    .workspaceButton().disabled(preparing || library.job != nil || !library.signedIn || library.historyWarning != nil)
                if !issue.isEmpty {
                    Text(issue).foregroundStyle(.orange)
                    Button("Save to Another Folder…", action: alternate).workspaceButton()
                }
            }
            .task(id: preparing) {
                guard preparing else { return }
                defer { preparing = false }
                issue = ""
                do {
                    let plan = try await library.cloud.originalPlan(item)
                    try Task.checkCancellation()
                    guard library.item(item.id) == item, library.job == nil, library.historyWarning == nil,
                          library.catalog?.accountKey == source.account else { throw GuidedSelection.Changed() }
                    library.save(item, using: plan)
                } catch { if !Task.isCancelled { issue = error.localizedDescription } }
            }
        }
    }
}