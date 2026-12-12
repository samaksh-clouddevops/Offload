import SwiftUI
import OffloadCore

struct TransfersView: View {
    private let library = CloudLibrary.shared
    @State private var review: SaveReviewRequest?
    @State private var exclusions: BackupSchedule?
    @State private var confirmReset = false
    @State private var confirmCompact = false
    private enum Lane: String, CaseIterable {
        case active = "Active", queued = "Queued", attention = "Needs Attention", history = "History"
        init(_ entry: Transfer) {
            if entry.needsRepair { self = .attention }
            else if entry.state.active { self = .active }
            else if entry.state == .queued { self = .queued }
            else if entry.state == .complete || entry.state == .cancelled { self = .history }
            else { self = .attention }
        }
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text(library.catalog?.accountLabel ?? "Sign in through Backups to view this account’s transfers.")
            Text("Uploads resume from Drive’s acknowledged offset. Downloads restart after a fresh destination review.")
                .font(.caption).foregroundStyle(.secondary)
            if !library.status.isEmpty { Text(library.status).foregroundStyle(.secondary) }
            historyControls
            List {
                Section("Automatic backup · while Offload is running") {
                    if library.rules.isEmpty { Text("Off. Enroll a folder in Backups.") }
                    ForEach(library.rules) { rule in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(rule.grant.path).lineLimit(1).truncationMode(.middle)
                                Text(rule.location.rawValue).font(.caption)
                                Text(rule.paused ? "Paused" : "Every \(rule.minutes) min · Next: \(rule.next.formatted())")
                                Text(rule.note).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Review Exclusions…") { exclusions = rule }.disabled(library.job != nil)
                            Button(rule.paused ? "Resume" : "Pause") { library.editRule(rule, remove: false) }
                            Button("Stop") { library.editRule(rule, remove: true) }
                        }
                    }
                }
                if library.transfers.isEmpty { Text("No transfers yet.") }
                ForEach(Lane.allCases, id: \.self) { lane in
                    let jobs = library.transfers.reversed().filter { Lane($0) == lane }
                    if !jobs.isEmpty { Section(lane.rawValue) {
                    ForEach(jobs) { entry in
                        HStack {
                            Image(systemName: entry.upload ? "icloud.and.arrow.up" : "icloud.and.arrow.down")
                                .accessibilityLabel(entry.upload ? "Upload" : "Download")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.target).lineLimit(1).truncationMode(.middle).help(entry.target)
                                if entry.upload { Text(entry.location.rawValue).font(.caption).foregroundStyle(.secondary) }
                                Text("\(entry.state.rawValue.capitalized) · \(bytes(entry.bytes)) of \(bytes(entry.total)) · \(entry.created.formatted())")
                                    .font(.caption).monospacedDigit()
                                if !entry.detail.isEmpty { Text(entry.detail).font(.caption).foregroundStyle(.secondary) }
                                if let approval = entry.approval {
                                    Text("Guided backup · Approved \(approval.approved.formatted()) · Scan \(approval.scan.formatted())").font(.caption)
                                }
                                if entry.state.active { ProgressView(value: Double(entry.bytes), total: Double(max(1, entry.total))) }
                                if entry.state == .running { TransferRate(offset: entry.bytes, total: entry.total).id(entry.id) }
                                if !entry.upload, entry.state.active, let progress = library.progress {
                                    Text("\(progress.verifiedFiles) of \(progress.totalFiles) files verified").font(.caption)
                                }
                            }
                            Spacer()
                            actions(entry)
                        }.padding(.vertical, 4)
                    }
                    } }
                }
            }.buttonStyle(.borderless)
        }.sheet(item: $review) { request in
            RestoreReview(request: request, busy: library.job != nil) { library.save(request.item, using: $0) }
        }.sheet(item: $exclusions) { rule in
            if let account = library.catalog?.accountKey { OutputReview(rule: rule, account: account) }
        }.onChange(of: library.catalog?.accountKey) {
            review = nil; exclusions = nil; confirmReset = false; confirmCompact = false
        }
    }

    @ViewBuilder private var historyControls: some View {
        if let warning = library.historyWarning { Text(warning).foregroundStyle(.orange) }
        HStack {
            if library.unreadableHistory {
                Button("Retry Reading") { library.recoverHistory(reset: false) }
                Button("Recover History…") { confirmReset = true }
                    .confirmationDialog("Preserve the unreadable journal and start a new one?", isPresented: $confirmReset) {
                        Button("Preserve and Start Fresh") { library.recoverHistory(reset: true) }
                    } message: {
                        Text("The original journal stays in this account’s Recovery folder. Its transfers, pins, source associations and schedules won’t be active. Backups and local files won’t change.")
                    }
            } else if library.unsavedHistory {
                Button("Retry Saving History") { library.retryHistoryWrite() }
            } else if !library.transfers.isEmpty {
                Button("Compact History…") { confirmCompact = true }
                    .confirmationDialog("Remove redundant transfer records?", isPresented: $confirmCompact) {
                        Button("Compact History") { library.compactHistory() }
                    } message: {
                        Text("Removes cancelled jobs, completed exports and redundant completed records. Keeps version associations, pending work, repairs, pins and schedules. Files and backups are untouched.")
                    }
            }
        }.disabled(library.job != nil)
        if let job = library.job, !library.transfers.contains(where: { $0.state.active }) {
            Button(job.isCancelled ? "Cancelling…" : "Cancel Operation") { job.cancel() }.disabled(job.isCancelled)
        }
    }

    @ViewBuilder private func actions(_ entry: Transfer) -> some View {
        if entry.needsRepair {
            Menu("Repair Location") {
                Button("Recheck Saved Copy") { library.repair(entry) }
                Button("Choose Saved Copy…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = true
                    panel.prompt = "Verify Copy"
                    if panel.runModal() == .OK, let url = panel.url { library.repair(entry, selected: url) }
                }
            }.disabled(library.job != nil)
        } else if entry.state.active || entry.state == .queued {
            if entry.upload { Button("Pause") { library.control(entry, .paused) } }
            Button("Cancel") { library.control(entry, .cancelled) }
        } else if entry.state != .complete && entry.state != .cancelled {
            if entry.approval != nil && entry.state == .waiting {
                Text("Review again in Recommendations").font(.caption)
            } else if entry.upload {
                Button(entry.state == .paused ? "Resume" : "Retry") { library.control(entry, .queued) }
            } else if let item = library.item(entry.version) {
                Button("Review and Retry…") { review = SaveReviewRequest(item, interrupted: entry) }.disabled(library.job != nil)
            }
            Button("Cancel") { library.control(entry, .cancelled) }
        }
    }
}

private struct TransferRate: View {
    let offset: Int64
    let total: Int64
    @State private var samples = TransferSamples()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Group {
                if let speed = samples.speed, offset < total {
                    Text("\(bytes(Int64(speed))) / s · about \(Int(ceil(Double(total - offset) / speed))) s left for bytes")
                        .font(.caption).monospacedDigit()
                } else { Color.clear.frame(height: 0) }
            }.onChange(of: context.date, initial: true) {
                samples.record(offset, at: ProcessInfo.processInfo.systemUptime)
            }
        }
    }
}

private struct OutputReview: View {
    let rule: BackupSchedule
    let account: String
    @Environment(\.dismiss) private var dismiss
    @State private var paths: [String] = []
    @State private var message = "Checking exclusions…"
    @State private var busy = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Automatic Backup Exclusions").font(.headline)
            Text(rule.grant.path).textSelection(.enabled)
            Text("These saved copies or exports overlap this folder. Exclusions apply across accounts on this Mac. Move outputs outside the scheduled folder before forgetting a missing path. This never deletes files.")
            List(paths, id: \.self) { path in
                HStack {
                    Text(path).textSelection(.enabled)
                    Spacer()
                    Button("Forget Missing Path") { Task { await refresh(forget: path) } }.disabled(busy)
                }
            }.frame(height: 150)
            Text(message).foregroundStyle(.secondary)
            HStack {
                Button("Check Again") { Task { await refresh() } }.disabled(busy)
                Spacer()
                Button("Done") { dismiss() }
            }
        }.frame(width: 520).padding(20).task { await refresh() }
    }

    private func refresh(forget: String? = nil) async {
        busy = true
        defer { busy = false }
        do {
            paths = try await CloudWorkspace.shared.outputConflicts(rule, account: account, forget: forget)
            message = paths.isEmpty ? "No overlapping outputs. The next scheduled check can proceed." : "\(paths.count) overlapping outputs."
        } catch { message = error.localizedDescription }
    }
}