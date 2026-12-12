import SwiftUI
import OffloadCore

// Retry keeps the user's choices, never an old comparison or space estimate.
struct SaveReviewRequest: Identifiable {
    let id = UUID()
    let item: BackupSummary
    let destination: RestoreDestination?
    let customName: String?

    init(_ item: BackupSummary, retrying plan: RestorePlan? = nil) {
        self.item = item
        destination = plan?.destination
        if case .saveAs(let name)? = plan?.mode { customName = name }
        else { customName = nil }
    }

    init(_ item: BackupSummary, interrupted job: Transfer) {
        self.item = item
        destination = try? job.retryDestination()
        customName = job.export ? (job.target as NSString).lastPathComponent : nil
    }
}

struct RestoreReview: View {
    let item: BackupSummary
    let busy: Bool
    let save: (RestorePlan) -> Void
    @Environment(\.dismiss) private var dismiss
    private let cloud = CloudWorkspace.shared
    @State private var destination: RestoreDestination?
    @State private var customName: String?
    @State private var plan: RestorePlan?
    @State private var revision = 0
    @State private var checking = true
    @State private var message = ""
    @State private var preference: Bool?

    init(request: SaveReviewRequest, busy: Bool, save: @escaping (RestorePlan) -> Void) {
        item = request.item
        self.busy = busy
        self.save = save
        _destination = State(initialValue: request.destination)
        _customName = State(initialValue: request.customName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(customName == nil ? "Save Locally" : "Save As", systemImage: "icloud.and.arrow.down").font(.title2.bold())
            ScrollView {
            VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.name).lineLimit(2).truncationMode(.middle).font(.headline)
                Text("\(item.archived.formatted()) · \(bytes(item.bytes)) · \(item.fileCount) files").foregroundStyle(.secondary)
                Text("Your Drive backup stays in place. Existing files won’t be replaced.").font(.callout)
            }.padding(14).guideSurface(tint: .blue)
            Text("1 · Choose where to save").font(.headline)
            if let destination {
                let original = destination.isOriginal(for: item)
                let label = original ? "Original folder" : destination.isDefault ? "Default folder" : "Selected folder"
                Text(destination.savedName == nil ? label : "Last verified location").font(.headline)
                Text(destination.folder.path).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
                if customName == nil {
                    WorkspaceActionGroup {
                        Button("Set as Default Folder") { check(remember: true) }.workspaceButton()
                        if original { Button("Remember Original Folder") { check(remember: false) }.workspaceButton() }
                    }.disabled(checking || busy)
                }
            }
            WorkspaceActionGroup {
                Button("Choose Folder…", systemImage: "folder") { choose(saveAs: false) }.workspaceButton()
                if customName == nil { Button("Save As…") { choose(saveAs: true) }.workspaceButton() }
                else { Button("Save Locally Instead") { customName = nil; check() }.workspaceButton() }
                if destination != nil { Button("Check Again") { check() }.workspaceButton() }
            }.disabled(checking || busy)
            if let customName {
                TextField("Save as", text: Binding(get: { customName }, set: { value in
                    self.customName = value
                    check()
                }))
                Text("This export won’t change the remembered location.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Offload will remember the verified location for this backup on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("2 · Check the result before saving").font(.headline)
            if checking { ProgressView("Checking destination and file contents…").controlSize(.small) }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            if let plan { preview(plan) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Cancel") { dismiss() }.workspaceButton().keyboardShortcut(.cancelAction)
                Spacer()
                if let plan, plan.result == .identical {
                    Button("Use This Copy") {
                        save(plan)
                        dismiss()
                    }.workspaceButton(prominent: true).disabled(checking || busy).keyboardShortcut(.defaultAction)
                } else {
                    let label = customName == nil ? "Save Locally" : "Save As"
                    Button(plan?.result == .keepBoth ? "Keep Both" : label) {
                        guard let plan, plan.canDownload, !busy, !checking else { return }
                        save(plan)
                        dismiss()
                    }.workspaceButton(prominent: true).disabled(plan?.canDownload != true || checking || busy).keyboardShortcut(.defaultAction)
                }
            }.workspaceGlassGroup()
        }.padding(24).frame(minWidth: 510, idealWidth: 565, minHeight: 365, idealHeight: 510)
        .task(id: revision) { await review() }
    }

    @ViewBuilder private func preview(_ plan: RestorePlan) -> some View {
        switch plan.result {
        case .ready: Label("A new copy will be saved here", systemImage: "doc.badge.plus")
        case .identical: Label("Already on This Mac — no download needed.", systemImage: "checkmark.circle")
        case .keepBoth:
            Label("An existing item differs or couldn’t be verified. Keep Both saves a separate copy here:", systemImage: "doc.on.doc")
        }
        Text(plan.target.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        ForEach(plan.space.indices, id: \.self) { index in
            let space = plan.space[index]
            let label = switch space.location {
            case .combined: "Destination + temporary files"
            case .destination: "Destination"
            case .temporary: "Temporary disk"
            }
            Text("\(label): about \(bytes(space.required)) needed · \(space.available.map(bytes) ?? "unknown") free")
            if let shortage = space.shortfall, shortage > 0 {
                Text("\(label) is short by \(bytes(shortage)). Free space and check again.").foregroundStyle(.red)
            } else if space.available == nil {
                Text("Free space could not be verified. The download may fail.").foregroundStyle(.orange)
            }
        }
    }

    private func choose(saveAs: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destination = RestoreDestination(selected: url)
        if saveAs { customName = item.name }
        check()
    }

    private func check(remember: Bool? = nil) {
        plan = nil
        checking = true
        message = ""
        preference = remember
        revision += 1
    }

    private func review() async {
        let current = revision
        defer { if current == revision { checking = false } }
        do {
            if destination == nil {
                let suggestion = try await cloud.suggestedDestination(for: item)
                try Task.checkCancellation()
                destination = suggestion
            }
            guard let destination else { message = "Choose a folder to preview the destination."; return }
            if let preference {
                try await cloud.remember(destination, for: item, asDefault: preference)
                message = preference ? "Default folder saved for this account." : "Original folder remembered for this backup."
            }
            if customName != nil { try await Task.sleep(for: .milliseconds(300)) }
            let mode = customName.map(RestoreMode.saveAs) ?? .saveLocally
            let result = try await cloud.plan(item, into: destination, mode: mode)
            try Task.checkCancellation()
            if current == revision { plan = result }
        } catch {
            if current == revision && !Task.isCancelled { message = error.localizedDescription }
        }
    }
}