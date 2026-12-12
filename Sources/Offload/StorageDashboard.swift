import SwiftUI
import OffloadCore

struct StorageDashboard: View {
    let root: URL?
    let snapshot: Snapshot?
    @Binding var survey: ApplicationSurvey?
    @Binding var trail: [URL]
    let explore: (URL, Bool) -> Void
    @State private var detailed = false
    @State private var breakdown: FolderBreakdown?
    @State private var scanning = false
    @State private var failure: String?
    @State private var tab = Tab.folders
    @State private var upload: BackupSelection?
    private let library = CloudLibrary.shared

    private enum Tab: String, CaseIterable {
        case folders = "Folders", apps = "Apps & caches", review = "Review"
    }
    private var folder: URL? { trail.last ?? root }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Analysis", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if let failure { Text(failure).foregroundStyle(.red) }
            if tab != .folders { surveyControls }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    switch tab {
                    case .folders: folderChart
                    case .apps:
                        if let survey { ranking(survey.locations) }
                    case .review: recommendations
                    }
                }.padding(4)
            }.id(tab)
            Text("Read-only • Bars compare logical sizes with the largest item in each list.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(item: $upload) { BackupReview(selection: $0) }
        .onChange(of: library.catalog?.accountKey) { upload = nil }
        .task(id: folder) {
            breakdown = nil; failure = nil
            guard let snapshot, let folder else { return }
            let task = Task.detached(priority: .utility) { try FolderBreakdown(snapshot: snapshot, folder: folder) }
            do {
                let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                if !Task.isCancelled { breakdown = result }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        .task(id: scanning) {
            guard scanning else { return }
            let task = Task.detached(priority: .utility) { try ApplicationSurvey.scan() }
            do {
                let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                if !Task.isCancelled { survey = result }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            if !Task.isCancelled { scanning = false }
        }
    }

    private var surveyControls: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Mac app storage", systemImage: "app.badge").font(.headline)
                    Spacer()
                    if scanning { ProgressView().controlSize(.small) }
                    Button(scanning ? "Cancel" : (survey == nil ? "Scan app storage" : "Refresh app storage")) {
                        failure = nil
                        scanning.toggle()
                    }.workspaceButton(prominent: !scanning && survey == nil)
                }
                Text("Separate from your selected folder. Checks Applications, user caches, npm, Xcode build data and VS Code/Cursor workspace storage. Only totals are kept, in memory.")
                    .font(.callout).foregroundStyle(.secondary)
                if let survey {
                    Text("\(survey.locations.count) locations · \(survey.skipped) skipped or inaccessible")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(6)
        }
    }

    @ViewBuilder private var folderChart: some View {
        if let snapshot, let folder {
            HStack {
                Button("Up", systemImage: "arrow.up") { trail.removeLast() }.workspaceButton().disabled(trail.isEmpty)
                Menu("Path") {
                    if let root { Button(root.path) { trail.removeAll() } }
                    ForEach(trail.indices, id: \.self) { i in
                        Button(trail[i].lastPathComponent) { trail = Array(trail.prefix(i + 1)) }
                    }
                }.fixedSize()
                Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
                Spacer()
                Picker("Folder view", selection: $detailed) {
                    Text("Ranking").tag(false)
                    Text("Map & Table").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                if let breakdown { Text(bytes(breakdown.bytes)).font(.headline) }
            }
            Text("Indexed files only · \(snapshot.skipped) skipped or inaccessible in scan · \(snapshot.date.formatted())")
                .font(.caption).foregroundStyle(.secondary)
            if let breakdown {
                if detailed {
                    FolderDetails(breakdown: breakdown, explore: explore, descend: { trail.append($0) }).id(folder)
                } else { ranking(breakdown.groups) }
            } else if failure == nil { ProgressView() }
        } else {
            ContentUnavailableView("Choose a folder or scan this Mac", systemImage: "folder")
        }
    }

    @ViewBuilder private var recommendations: some View {
        if let snapshot {
            BackupReviewPanel(snapshot: snapshot)
        }
        if let survey {
            Text("Cache allocation for review: \(bytes(survey.estimatedBytes))").font(.title2.bold())
            Text("Allocated bytes in known package caches with one link. APFS sharing can reduce actual savings. Nothing is deleted.")
                .foregroundStyle(.secondary)
            ranking(survey.locations.filter { $0.kind != .application && $0.kind != .cache })
        }
        if let breakdown, let folder {
            Text("Old temporary files · review only").font(.headline)
            Text(folder.path).font(.caption).foregroundStyle(.secondary)
            ranking(breakdown.temporary)
        }
    }

    @ViewBuilder private func ranking(_ groups: [StorageUsage]) -> some View {
        if groups.isEmpty { Text("No matching items found.").foregroundStyle(.secondary) }
        ForEach(groups) { item in
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.url.path).font(.caption).textSelection(.enabled)
                    Text(item.kind.explanation)
                    if item.estimatedBytes > 0 { Text("Allocation for review: \(bytes(item.estimatedBytes))") }
                    WorkspaceActionGroup {
                        if item.kind == .folder || item.kind == .directFiles {
                            Button("Explore Files") { explore(item.url, item.kind == .directFiles) }.workspaceButton(prominent: true)
                        }
                        if item.kind == .folder {
                            Button("Open Breakdown") { trail.append(item.url) }.workspaceButton()
                            Button("Back Up…") { upload = BackupSelection(urls: [item.url], scope: root) }
                                .workspaceButton().disabled(library.job != nil)
                        }
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }.workspaceButton()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
            } label: {
                HStack(spacing: 12) {
                    let style = usageStyle(item.kind)
                    Image(systemName: style.icon).font(.title2).foregroundStyle(style.color.gradient)
                        .frame(width: 38, height: 38).background(style.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                        .accessibilityHidden(true)
                    VStack(spacing: 8) {
                        HStack {
                            Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text("\(item.count.formatted()) \(item.count == 1 ? "file" : "files")").font(.caption).foregroundStyle(.secondary)
                            Text(bytes(item.bytes)).fontWeight(.semibold).monospacedDigit()
                        }
                        ComparisonBar(fraction: Double(item.bytes) / Double(max(1, groups.first?.bytes ?? 0)), tint: style.color)
                    }
                }.contentShape(Rectangle())
            }.padding(12).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func usageStyle(_ kind: StorageUsage.Kind) -> (icon: String, color: Color) {
        switch kind {
        case .folder: ("folder.fill", .blue)
        case .directFiles: ("doc.on.doc.fill", .indigo)
        case .application: ("app.fill", .purple)
        case .temporary: ("clock.fill", .orange)
        case .workspace, .build: ("hammer.fill", .teal)
        case .cache, .pip, .npm, .homebrew: ("shippingbox.fill", .brown)
        }
    }
}

private struct BackupReviewPanel: View {
    let snapshot: Snapshot
    private let library = CloudLibrary.shared
    @State private var report: BackupStorageReview?
    @State private var issue = ""

    private struct Revision: Equatable {
        let account: String?
        let checks: [UUID: Date]
        let pins: Set<UUID>
    }

    var body: some View {
        let revision = Revision(account: library.catalog?.accountKey, checks: library.checks.mapValues(\.checked), pins: library.pins)
        GroupBox("Google Drive · File contents") {
            VStack(alignment: .leading, spacing: 8) {
                Button("Check Backup Contents") { library.verify(library.catalog?.versions ?? []) }
                    .workspaceButton().disabled(library.job != nil || library.catalog?.versions.isEmpty != false)
                Text("Reads local files and verifies Drive receipts. Checks expire after 15 minutes. Rescan after edits.")
                if library.unreadableHistory {
                    Text("Estimates are hidden until pin history is recovered in Transfers.").foregroundStyle(.orange)
                } else if let report {
                    Text("\(report.count) indexed files verified · \(bytes(report.logical)) logical").font(.headline)
                    Text("Estimated local allocation for review: \(bytes(report.estimated))")
                    Text("Pinned files, hard links, unverified content and projects are excluded from this estimate. Shared APFS blocks can reduce actual savings.")
                    Text("\(report.projects.count) projects with verified files · External samples, plugins and licenses: unknown. File checks do not verify project dependencies.")
                }
                if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
                if !library.status.isEmpty { Text(library.status).foregroundStyle(.secondary) }
                if let job = library.job {
                    Button("Cancel Current Operation") { job.cancel() }.disabled(job.isCancelled)
                }
            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }.task(id: revision) {
            report = nil; issue = ""
            let checks = library.checks, pins = library.pins
            do {
                while !Task.isCancelled {
                    let task = Task.detached(priority: .utility) {
                        try BackupStorageReview(snapshot: snapshot, checks: checks, pins: pins)
                    }
                    let next = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                    try Task.checkCancellation()
                    report = next
                    try await Task.sleep(for: .seconds(30))
                }
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}