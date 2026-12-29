import SwiftUI
import Charts
import OffloadCore

struct TransfersView: View {
    private let library = CloudLibrary.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            let lanes = Dictionary(grouping: library.transfers.reversed(), by: Lane.init)
            VStack(alignment: .leading, spacing: 8) {
                Label(library.catalog?.accountLabel ?? "Sign in through Backups to view this account’s transfers.",
                      systemImage: "arrow.up.arrow.down.circle").font(.headline)
                if !lanes.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading) {
                        ForEach([Lane.active, .queued, .attention], id: \.self) { lane in
                            let count = lanes[lane]?.count ?? 0
                            Text("\(count) \(lane.rawValue)").font(.callout.bold()).monospacedDigit()
                                .foregroundStyle(lane == .attention && count > 0 ? Color.orange : Color.primary)
                                .contentTransition(reduceMotion ? .identity : .numericText())
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: count)
                        }
                    }
                }
                Text("Uploads resume from Drive’s acknowledged offset. Downloads restart after a fresh destination review.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(14).guideSurface()
            if library.offline {
                Label("Offline · queued uploads and folder checks will wait for a connection.", systemImage: "wifi.slash")
                    .font(.callout)
            }
            if !library.status.isEmpty { Text(library.status).foregroundStyle(.secondary) }
            historyControls
            let pendingCount = library.transfers.count { $0.state.active || $0.state == .queued }
            if pendingCount > 0 {
                Button("Pause All Transfers (\(pendingCount))", systemImage: "pause.fill") {
                    library.pauseAllTransfers()
                }.workspaceButton()
            }
            List {
                BatchProgressRows(jobs: library.transfers)
                Section("Automatic backup · while Offload is running") {
                    if library.rules.isEmpty { Text("Off. Enroll a folder in Backups.") }
                    ForEach(library.rules) { rule in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(rule.grant.path).lineLimit(1).truncationMode(.middle)
                                Text(rule.location.rawValue).font(.caption)
                                if let conditions = rule.conditions {
                                    Text((conditions.waitOnBattery ? "External power" : "Any power source") + " · " +
                                         (conditions.waitOnExpensiveNetwork ? "Unmetered network" : "Any network")).font(.caption)
                                }
                                Text(rule.paused ? "Paused" : "Every \(rule.minutes) min · Next: \(rule.next.formatted())")
                                if library.watchChanges && !rule.paused && library.historyWarning == nil {
                                    Text(library.monitored.contains(rule.id) ? "Watching for changes" : "Timed checks only · watcher not active")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Text(rule.note).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            WorkspaceActionGroup {
                                Button("Review Exclusions…") { exclusions = rule }.workspaceButton().disabled(library.job != nil)
                                Button(rule.paused ? "Resume" : "Pause") { library.editRule(rule, remove: false) }.workspaceButton()
                                Button("Stop") { library.editRule(rule, remove: true) }.workspaceButton()
                            }.controlSize(.small)
                        }
                    }
                }
                if library.transfers.isEmpty { Text("No transfers yet.") }
                ForEach(Lane.allCases, id: \.self) { lane in
                    if let jobs = lanes[lane] { Section(lane.rawValue) {
                    ForEach(jobs) { entry in
                        HStack {
                            Image(systemName: entry.upload ? "icloud.and.arrow.up" : "icloud.and.arrow.down")
                                .font(.title2).foregroundStyle(entry.upload ? Color.teal : Color.blue)
                                .accessibilityLabel(entry.upload ? "Upload" : "Download")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.target).lineLimit(1).truncationMode(.middle).help(entry.target)
                                if entry.upload { Text(entry.location.rawValue).font(.caption).foregroundStyle(.secondary) }
                                Text("\(entry.phase) · \(bytes(entry.bytes)) of \(bytes(entry.total)) · \(entry.created.formatted())")
                                    .font(.caption).monospacedDigit()
                                if let batch = entry.batchID { Text("Batch " + String(batch.uuidString.prefix(8))).font(.caption) }
                                if !entry.detail.isEmpty { Text(entry.detail).font(.caption).foregroundStyle(.secondary) }
                                if let approval = entry.approval {
                                    Text("Guided backup · Approved \(approval.approved.formatted()) · Scan \(approval.scan.formatted())").font(.caption)
                                }
                                if entry.state.active {
                                    if entry.total > 0 && entry.state == .running {
                                        ProgressView(value: Double(entry.bytes), total: Double(entry.total))
                                            .tint(entry.upload ? .teal : .blue)
                                            .animation(reduceMotion ? nil : .linear(duration: 0.2), value: entry.bytes)
                                            .accessibilityLabel("Bytes transferred")
                                    } else {
                                        ProgressView(entry.phase).controlSize(.small)
                                    }
                                }
                                if entry.state == .running { TransferRate(offset: entry.bytes, total: entry.total).id(entry.id) }
                                if !entry.upload, entry.state.active, let progress = library.progress {
                                    Text("\(progress.verifiedFiles) of \(progress.totalFiles) files verified").font(.caption)
                                }
                            }
                            Spacer()
                            if lane != .history {
                                WorkspaceActionGroup { actions(entry) }.controlSize(.small)
                            }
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
        }.workspaceButton().workspaceGlassGroup().disabled(library.job != nil)
        if let job = library.job, !library.transfers.contains(where: { $0.state.active }) {
            Button(job.isCancelled ? "Cancelling…" : "Cancel Operation") { job.cancel() }.workspaceButton().disabled(job.isCancelled)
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
            if entry.upload { Button("Pause", systemImage: "pause.fill") { library.control(entry, .paused) }.workspaceButton() }
            Button("Cancel") { library.control(entry, .cancelled) }.workspaceButton()
        } else if entry.state != .complete && entry.state != .cancelled {
            if entry.input?.project != nil && entry.state == .waiting {
                Text("Rescan and review in Music Projects").font(.caption)
            } else if entry.approval != nil && entry.state == .waiting {
                Text("Review again in Recommendations").font(.caption)
            } else if entry.upload {
                Button(entry.state == .paused ? "Resume" : "Retry") { library.control(entry, .queued) }
                    .workspaceButton(prominent: true)
            } else if let item = library.item(entry.version) {
                Button("Review and Retry…") { review = SaveReviewRequest(item, interrupted: entry) }
                    .workspaceButton(prominent: true).disabled(library.job != nil)
            }
            Button("Cancel") { library.control(entry, .cancelled) }.workspaceButton()
        }
    }
}

private struct BatchProgressRows: View {
    let jobs: [Transfer]

    var body: some View {
        let batches = Dictionary(grouping: jobs.filter { $0.batchID != nil }, by: { $0.batchID!.uuidString })
        ForEach(batches.keys.sorted(), id: \.self) { key in
            if let items = batches[key], items.contains(where: { $0.state != .complete && $0.state != .cancelled }) {
                let done = items.count { $0.state == .complete }
                let total = items.reduce(Int64(0)) { $0 + $1.total }
                let sent = items.reduce(Int64(0)) { $0 + $1.bytes }
                VStack(alignment: .leading) {
                    Text("Batch \(String(key.prefix(8))) · \(done) of \(items.count) verified · \(bytes(sent)) of \(bytes(total))")
                    if items.contains(where: { $0.state == .running }),
                       items.allSatisfy({ $0.state == .complete || $0.state == .queued || $0.state.active }) {
                        TransferRate(offset: sent, total: total)
                    }
                }
            }
        }
    }
}

struct TransferRate: View {
    let offset: Int64
    let total: Int64
    private let library = CloudLibrary.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 10) {
                let samples = library.samples
                let speed = samples.current(at: ProcessInfo.processInfo.systemUptime)
                let rates = speed == nil ? [] : samples.rates
                if rates.count >= 2 {
                    Chart(rates.indices, id: \.self) { index in
                        BarMark(x: .value("Sample", index + 1), y: .value("Bytes per second", rates[index]))
                            .foregroundStyle(Color.teal.gradient).cornerRadius(2)
                    }.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 76, height: 26)
                        .accessibilityLabel("Recent transfer rates in bytes per second")
                }
                if let speed, offset < total {
                    let seconds = ceil(Double(total - offset) / speed)
                    let rate = speed < 10_486 ? "<0.01" : String(format: "%.2f", speed / 1_048_576)
                    Text("\(rate) MiB/s · about \(seconds, specifier: "%.0f") s left for bytes")
                        .font(.caption).monospacedDigit()
                } else if offset < total {
                    Text(rates.count < 3 ? "Measuring speed…" : "No steady speed yet")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Waiting for confirmation…").font(.caption).foregroundStyle(.secondary)
                }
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
