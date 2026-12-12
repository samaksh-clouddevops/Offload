import SwiftUI
import OffloadCore

struct DrivePreview: View {
    let catalog: BackupCatalog
    private let library = CloudLibrary.shared
    @Environment(\.dismiss) private var dismiss
    private enum Page: String, CaseIterable { case selection = "Selected items", backups = "Protected backups", history = "Plan history" }
    private enum Request: Identifiable {
        case apply(OrganizationPreview, [String: String])
        case resume(OrganizationPlan, undo: Bool)
        var id: String {
            switch self {
            case .apply: "Apply Selected"
            case .resume(_, let undo): undo ? "Undo Moves" : "Resume Moves"
            }
        }
        var summary: String {
            switch self {
            case let .apply(_, choices): "Move \(choices.count) files to \(Set(choices.values).count) folders."
            case let .resume(plan, undo): "\(undo ? "Reverse completed moves" : "Recheck pending moves") from \(plan.approvedAt.formatted()). \(plan.summary)."
            }
        }
    }
    @State private var page = Page.selection
    @State private var search = ""
    @State private var input = ""
    @State private var preview: OrganizationPreview?
    @State private var choices = [String: String]()
    @State private var history = [OrganizationPlan]()
    @State private var pending: Request?
    @State private var message = ""
    @State private var working = false

    private var blocked: Bool {
        !OrganizationPlan.writesEnabled || library.stale || library.historyWarning != nil ||
        library.job != nil || catalog.unreadable > 0 || library.catalog?.accountKey != catalog.accountKey
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(OrganizationPlan.writesEnabled ? "Organize Drive" : "Organization Preview · Read Only",
                  systemImage: "folder.badge.gearshape").font(.title2.bold())
            Text(catalog.accountLabel).font(.headline)
            Text("Partial inventory · drive.file only shows items authorized for Offload. Other files, name conflicts and project dependencies may be invisible.")
            Picker("View", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).disabled(working)
            switch page {
            case .backups: managed
            case .selection: selection
            case .history: plans
            }
            if OrganizationPlan.writesEnabled && page != .backups && library.job == nil {
                if let warning = library.historyWarning { Text(warning).foregroundStyle(.orange) }
                else if library.stale || catalog.unreadable > 0 {
                    Text("Refresh the backup catalog and resolve unreadable records before moving files.").foregroundStyle(.orange)
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                if working {
                    ProgressView().controlSize(.small)
                    Button("Stop") { library.job?.cancel() }.workspaceButton()
                } else if library.job != nil { Text("Waiting for another cloud operation.") }
                Spacer()
                Button("Done") { dismiss() }.workspaceButton().keyboardShortcut(.cancelAction).disabled(working)
            }
        }.padding(20).frame(minWidth: 620, idealWidth: 780, minHeight: 480, idealHeight: 600)
        .interactiveDismissDisabled(working)
        .task(id: page) {
            guard page == .history else { return }
            do { history = try await library.cloud.organizationHistory(account: catalog.accountKey) }
            catch { history = []; message = error.localizedDescription }
        }
        .alert(item: $pending) { request in
            Alert(title: Text(request.id + "?"),
                  message: Text("\(catalog.accountLabel) · \(request.summary) File contents and IDs stay unchanged. Nothing is deleted. Some moves may require another review."),
                  primaryButton: .default(Text(request.id)) { execute(request) }, secondaryButton: .cancel())
        }
    }

    @ViewBuilder private var managed: some View {
        Text("Last catalog refresh: \(catalog.lastRefresh?.formatted() ?? "Never") · \(catalog.unreadable) unreadable records").foregroundStyle(.secondary)
        TextField("Filter managed versions", text: $search)
        List(catalog.versions.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { item in
            HStack {
                VStack(alignment: .leading) {
                    Label(item.name, systemImage: item.isFolder ? "folder" : "doc")
                    Text("Archived \(item.archived.formatted()) · \(bytes(item.bytes))").font(.caption)
                }
                Spacer()
                Label("Protected · Keep in place", systemImage: "lock")
            }
        }
    }

    @ViewBuilder private var selection: some View {
        if let preview {
            OrganizationRows(preview: preview, choices: $choices).disabled(working)
            HStack {
                Button("Change Selection") { self.preview = nil; choices = [:] }.workspaceButton().disabled(working)
                Spacer()
                Button("Apply Selected (\(choices.count))…") { pending = .apply(preview, choices) }
                    .disabled(blocked || choices.isEmpty || preview.unavailable != 0 ||
                        preview.items.contains { preview.conflict($0, selections: choices) != nil })
            }
        } else {
            Text("Include each file, its current folder, the destination and their parent folders up to (but not including) My Drive. Links alone do not grant access.")
            if let url = DriveSelection.pickerURL(Bundle.main.object(forInfoDictionaryKey: "OffloadPickerURL") as? String) {
                Link("Open Google Picker at \(url.host ?? "")…", destination: url)
                Text("Use the same Google account. Copy the selection result back here.").font(.caption)
            }
            Text("Paste authorized Drive links, IDs or a Google Picker result (up to 100 items)").font(.headline)
            TextEditor(text: $input).accessibilityLabel("Drive selection").disabled(working)
            Button("Preview Selection") { loadSelection() }.workspaceButton(prominent: true).disabled(input.isEmpty || library.job != nil)
        }
    }

    private var plans: some View {
        List {
            if history.isEmpty { Text("No organization plans for this account on this Mac.") }
            ForEach(history) { plan in
                DisclosureGroup("\(plan.approvedAt.formatted()) · \(plan.summary)") {
                    ForEach(plan.rows) { row in
                        VStack(alignment: .leading) {
                            Text("\(row.source.name) · \(row.state.rawValue)").bold()
                            Text("\(plan.folderLabel(row.original)) → \(plan.folderLabel(row.target))").font(.caption)
                        }
                    }
                    HStack {
                        Button("Resume…") { pending = .resume(plan, undo: false) }.disabled(!plan.canResume)
                        Button("Undo…") { pending = .resume(plan, undo: true) }.disabled(!plan.canUndo)
                    }.disabled(blocked)
                }
            }
        }
    }

    private func loadSelection() {
        guard library.job == nil else { return }
        working = true; message = ""
        library.run("Reading selected Drive items…") {
            defer { working = false }
            do {
                let selection = try DriveSelection(input)
                let result = try await library.cloud.previewOrganization(selection, account: catalog.accountKey)
                try Task.checkCancellation()
                choices = [:]; preview = result
            } catch { message = Task.isCancelled ? "Preview cancelled." : error.localizedDescription }
        }
    }

    private func execute(_ request: Request) {
        guard !blocked else { message = "Refresh the catalog and review again."; return }
        working = true; message = ""
        library.run("Checking Drive moves…") {
            defer { working = false }
            do {
                switch request {
                case let .apply(snapshot, selected): try await library.cloud.applyOrganization(snapshot, selected: selected)
                case let .resume(plan, undo): try await library.cloud.resumeOrganization(plan.id, account: catalog.accountKey, undo: undo)
                }
            } catch { message = Task.isCancelled ? "Stopped. Check Plan History before resuming." : error.localizedDescription }
            preview = nil; choices = [:]; page = .history
            do { history = try await library.cloud.organizationHistory(account: catalog.accountKey) }
            catch { history = []; message = "Could not reload plan history. " + error.localizedDescription }
        }
    }
}