import SwiftUI

struct WorkspaceActions {
    let choose, scan, refresh, back, forward: (() -> Void)?
    let go: (SectionName) -> Void
}

struct FileActions {
    let find, inspector: () -> Void
    let backup: (() -> Void)?
    let grid: ((Bool) -> Void)?
    let enclosing: (() -> Void)?
}

struct BackupActions {
    let save, check: () -> Void
}

extension FocusedValues {
    @Entry var workspaceActions: WorkspaceActions?
    @Entry var fileActions: FileActions?
    @Entry var backupActions: BackupActions?
}

struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspaceActions) private var window
    @FocusedValue(\.fileActions) private var file
    @FocusedValue(\.backupActions) private var backup
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        SidebarCommands()
        CommandGroup(after: .newItem) {
            Button("Choose Folder…") { window?.choose?() }.keyboardShortcut("o").disabled(window?.choose == nil)
            Button("Scan This Mac") { window?.scan?() }.disabled(window?.scan == nil)
            Button("Rescan or Refresh") { window?.refresh?() }.keyboardShortcut("r").disabled(window?.refresh == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Find in Indexed Paths") { file?.find() }.keyboardShortcut("f").disabled(file == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("Toggle Inspector") { file?.inspector() }.keyboardShortcut("i", modifiers: [.command, .option]).disabled(file == nil)
            Button("As Icons") { file?.grid?(true) }.keyboardShortcut("1").disabled(file?.grid == nil)
            Button("As Table") { file?.grid?(false) }.keyboardShortcut("2").disabled(file?.grid == nil)
        }
        CommandMenu("Go") {
            Button("Back") { window?.back?() }.keyboardShortcut("[").disabled(window?.back == nil)
            Button("Forward") { window?.forward?() }.keyboardShortcut("]").disabled(window?.forward == nil)
            Button("Enclosing Folder") { file?.enclosing?() }.keyboardShortcut(.upArrow).disabled(file?.enclosing == nil)
            Divider()
            Button("Overview") { window?.go(.overview) }.disabled(window == nil)
            Button("Backups") { window?.go(.cloud) }.disabled(window == nil)
            Button("Show Transfers") { window?.go(.transfers) }.disabled(window == nil)
        }
        CommandMenu("Backup") {
            Button("Save to Google Drive…") { file?.backup?() }.disabled(file?.backup == nil)
            Button("Save Locally…") { backup?.save() }.disabled(backup == nil)
            Button("Check Contents") { backup?.check() }.disabled(backup == nil)
        }
        CommandGroup(replacing: .help) {
            Button("Offload Help") { openWindow(id: "help") }.keyboardShortcut("?", modifiers: .command)
        }
    }
}