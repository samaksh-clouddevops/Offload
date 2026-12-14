import SwiftUI
import ServiceManagement
import UserNotifications
import OffloadCore

struct Companion: View {
    @Environment(\.openWindow) private var openWindow
    private let library = CloudLibrary.shared
    var body: some View {
        Text("\(library.transfers.count { $0.state.active }) active · \(library.transfers.count { $0.state == .queued }) queued")
        if library.offline { Text("Offline · waiting for a connection") }
        if let entry = library.transfers.first(where: { $0.state.active }) {
            Text("\(entry.phase) · \(bytes(entry.bytes)) of \(bytes(entry.total))")
            if entry.state == .running, let rate = library.samples.current(at: ProcessInfo.processInfo.systemUptime) {
                Text("\(rate / 1_048_576, specifier: "%.1f") MiB/s")
            }
            if entry.upload { Button("Pause Current Upload") { library.control(entry, .paused) } }
        }
        if let entry = library.transfers.first(where: { $0.upload && $0.state == .paused }) {
            Button("Resume \((entry.target as NSString).lastPathComponent)") { library.control(entry, .queued) }
                .disabled(library.historyWarning != nil)
        }
        Button("Check Scheduled Folders Now") { library.checkSchedulesNow() }
            .disabled(library.historyWarning != nil || !library.rules.contains { !$0.paused })
        if library.historyWarning != nil || library.transfers.contains(where: { $0.state == .failed || $0.state == .waiting || $0.needsRepair }) {
            Text("Transfers need attention")
        }
        Button("Open Offload") { openWindow(id: "workspace"); NSApp.activate(ignoringOtherApps: true) }
        Button("Transfers") { openWindow(id: "workspace", value: SectionName.transfers.rawValue); NSApp.activate(ignoringOtherApps: true) }
        Divider()
        Text("Closing windows keeps backups running. Quit stops them.")
        SettingsLink { Text("Settings…") }
        Button("Quit Offload") { NSApp.terminate(nil) }
    }
}

@MainActor enum TransferAlerts {
    static let identifier = "Offload.transferAttention"
    static func notify() {
        guard UserDefaults.standard.bool(forKey: "transferAlerts"), Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Offload needs attention"
        content.body = "Open Transfers to review interrupted work."
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 4, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) { _ in }
    }
}

struct OffloadSettings: View {
    @Environment(\.openWindow) private var openWindow
    @AppStorage("menuBar") private var menuBar = false
    @AppStorage("restoreScope") private var restore = true
    @AppStorage("thumbnailSize") private var side = 110.0
    @AppStorage("showOlderVersions") private var older = false
    @AppStorage("transferAlerts") private var alerts = false
    @AppStorage("reviewPreferences") private var decisions = Data()
    @AppStorage("layoutRevision") private var layout = 0
    @State private var denied = false
    @State private var confirm = false

    var body: some View {
        Form {
            Section("General") {
                Toggle("Show Offload in the menu bar", isOn: $menuBar)
                Slider(value: $side, in: 72...180, step: 12) { Text("Media thumbnails") }
                Button("Reset Explorer Layout") { side = 110; layout += 1 }
                Text("Resets columns, grid and inspector in open windows. Grants and history stay intact.").font(.caption)
            }
            Section("Scanning") {
                Toggle("Reopen the last scan location in new windows", isOn: $restore)
                Text("Restores the last saved index. This does not start a scan.").font(.caption)
            }
            Section("Google Drive") {
                Toggle("Show earlier versions in Backups", isOn: $older)
                Button("Manage Connection…") { openWindow(id: "workspace", value: SectionName.cloud.rawValue) }
                    .workspaceButton()
            }
            Section("Background Backups") {
                BackgroundSettings()
                Button("Manage Schedules and Exclusions…") { openWindow(id: "workspace", value: SectionName.transfers.rawValue) }
                    .workspaceButton()
                Text("Closing windows keeps Offload running. Quit stops transfers and checks until the next launch.").font(.caption)
            }
            Section("Transfers") {
                Toggle("Notify me about interrupted transfers", isOn: $alerts)
                    .disabled(Bundle.main.bundleIdentifier == nil)
                    .onChange(of: alerts) { _, enabled in
                        if enabled { Task { await requestAlerts() } }
                        else {
                            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [TransferAlerts.identifier])
                        }
                    }
                if denied { Text("Notifications unavailable. Allow Offload in System Settings or check Transfers in the app.") }
                Button("Review Transfer History…") { openWindow(id: "workspace", value: SectionName.transfers.rawValue) }
            }
            Section("Privacy") {
                Text("Notifications never include account details or file paths. Recommendation preferences are local to this Mac.")
                Button("Reset Recommendation Preferences…") { confirm = true }.disabled(decisions.isEmpty)
                    .confirmationDialog("Show hidden recommendations for all scopes and accounts on this Mac?", isPresented: $confirm) {
                        Button("Reset Preferences") { decisions = Data() }
                    }
            }
        }.formStyle(.grouped).frame(width: 540, height: 620)
    }

    private func requestAlerts() async {
        let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        denied = allowed != true
        if denied { alerts = false }
    }
}

private struct BackgroundSettings: View {
    private let library = CloudLibrary.shared
    @State private var login = SMAppService.Status.notRegistered
    @State private var errorMessage: String?
    private var packaged: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    var body: some View {
        Toggle("Open Offload at login", isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: setLogin))
            .disabled(!packaged)
            .onAppear { if packaged { login = SMAppService.mainApp.status } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if packaged { login = SMAppService.mainApp.status }
            }
        if !packaged { Text("Open at login requires the packaged Offload app.").font(.caption) }
        if login == .requiresApproval || errorMessage != nil {
            Text(errorMessage ?? "Approve Offload in Login Items to finish setup.").font(.caption)
            Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
        }
        Toggle("Check scheduled folders when files change", isOn: Binding(
            get: { library.watchChanges }, set: library.setWatching))
        Text("Applies to enrolled folders only. Checks after changes settle, in addition to timed checks.").font(.caption)
        Toggle("Retry uploads after network interruptions", isOn: Binding(
            get: { library.retryUploads }, set: library.setRetryUploads))
        Text("Up to three retries. Paused uploads, guided approvals and interrupted downloads still need your review.").font(.caption)
    }

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            errorMessage = nil
        } catch { errorMessage = "Couldn’t update Open at Login. Check the app location and Login Items permissions." }
        login = SMAppService.mainApp.status
    }
}

struct OffloadHelp: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Getting Started").font(.title2.bold())
                Text("1. Choose Folder (⌘O), select Downloads and click Scan Folder. You don’t need a Google account.")
                Text("2. In Overview, choose a category and click Explore to see its biggest files first. Select a file and press Space to preview it, or click Show in Finder to see where it lives.")
                Text("3. To keep a copy on Google Drive, connect in Backups and choose Back Up Files. Pick destinations, click Review Backup, then confirm with Save to Google Drive. Look in Transfers for progress.")
                Text("To bring a backup back to your Mac, open Backups, select a version and choose Save Locally.")
                Text("Comparing scans and projects").font(.headline)
                Text("Rescan the same folder to compare up to 30 scans in Overview. Smart Storage → Map & Table shows which subfolders take up the most space. In Music Projects, expand a card to compare session dates. A folder backup includes more than the files matching your search.")
                Text("Use ⌘F to search, ⌥⌘I for details and ⌘[ or ⌘] to go back or forward.")
                Text("In a narrow window, hover over an icon in the bottom action bar to see its name. Use the toolbar to switch Media Library between grid and table.")
                Text("Scan exclusions").font(.headline)
                Text("Hidden files, links, cloud-managed content, system folders, application bundles and common dependency folders are excluded. Inaccessible paths can leave a partial index. App storage is a separate optional survey.")
                Text("Backup safety").font(.headline)
                Text("Backups (formerly Cloud Archive) lists Offload-managed versions only. Review the account and exact roots before uploading. A selected folder may include hidden and unindexed files. Save Locally never replaces or merges existing items.")
                Text("Troubleshooting").font(.headline)
                Text("Choose Folder again to renew access. Use Check Contents to refresh expired evidence. In Transfers, resume interrupted uploads or review a new download destination. Repair Location checks an installed copy without downloading again.")
                Button("About Offload") { NSApp.orderFrontStandardAboutPanel(nil) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20).textSelection(.enabled)
        }
    }
}