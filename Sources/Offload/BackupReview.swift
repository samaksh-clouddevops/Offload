import SwiftUI
import OffloadCore

struct BackupSelection: Identifiable {
    let id = UUID()
    let urls: [URL]
    var scope: URL? = nil
    var automatic = false

    @MainActor static func choose(automatic: Bool = false) -> Self? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !automatic; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = !automatic; panel.prompt = "Review"
        guard panel.runModal() == .OK else { return nil }
        return Self(urls: panel.urls, automatic: automatic)
    }
}

struct BackupReview: View {
    let selection: BackupSelection
    @Environment(\.dismiss) private var dismiss
    @State private var batch: BackupBatch?
    @State private var issue = ""
    @State private var minutes = 60
    @State private var progress: InspectionProgress?
    @State private var elapsed: TimeInterval?
    private let library = CloudLibrary.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(selection.automatic ? "Automatically Back Up" : "Save to Google Drive").font(.title2.bold())
            if let batch {
                Text("\(batch.label) · \(batch.items.count) items · \(bytes(batch.bytes))").font(.headline)
                Text("Google storage available: \(batch.available.map(bytes) ?? "Unknown")")
                if let elapsed { Text("Reviewed in \(elapsed, specifier: "%.1f") seconds").font(.caption) }
                if let available = batch.available, available < batch.bytes {
                    Text("The selection exceeds available storage. New versions may fail. Verified unchanged items need no new upload.").foregroundStyle(.orange)
                }
                List {
                    ForEach(batch.items) { item in
                        VStack(alignment: .leading) {
                            Text(item.id).lineLimit(2).truncationMode(.middle)
                            Text("\(item.files) files · \(bytes(item.bytes))").font(.caption)
                        }
                    }
                    ForEach(batch.skipped, id: \.self) { Text("Skipped: " + $0).foregroundStyle(.orange) }
                }.frame(height: 155)
                if selection.automatic {
                    Picker("Check while Offload is running", selection: $minutes) {
                        Text("Every 15 minutes").tag(15); Text("Hourly").tag(60); Text("Daily").tag(1440)
                    }
                    Text("Start now and upload future stable changes, including new hidden files. Keep exports outside this folder. Pause or stop in Transfers. No deletion sync.")
                }
            } else if issue.isEmpty {
                ProgressView("Checking account, selection and file contents…")
                if let progress {
                    Text("Current source: \(progress.name) · \(progress.files) files · \(bytes(progress.bytes)) read · \(Int(progress.seconds))s")
                        .font(.caption).lineLimit(2)
                }
                Text("Cancel stops inspection. Nothing uploads until you confirm.").font(.caption)
            }
            Text("Folders include hidden files and empty folders. Nested selections count once. Links and cloud-managed items block the containing selection. Extended attributes, permissions, external samples, plugins and licenses require separate backup.")
                .foregroundStyle(.secondary).font(.callout)
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(selection.automatic ? "Enable Automatic Backup" : "Save to Google Drive") {
                    guard let batch else { return }
                    do { try library.enqueue(batch, minutes: selection.automatic ? minutes : nil); dismiss() }
                    catch { issue = error.localizedDescription }
                }.disabled(batch?.items.isEmpty != false || batch?.account != library.catalog?.accountKey || library.job != nil)
            }
        }.padding(24).frame(width: 550)
        .task {
            guard library.catalog != nil else { issue = "Connect Google Drive in Cloud Archive first."; return }
            if let warning = library.historyWarning { issue = warning; return }
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let result = try await CloudWorkspace.shared.review(selection.urls, under: selection.scope) { event in
                    Task { @MainActor in progress = event }
                }
                try Task.checkCancellation()
                elapsed = ProcessInfo.processInfo.systemUptime - start
                batch = result
            }
            catch is CancellationError { return }
            catch { issue = error.localizedDescription }
        }
    }
}