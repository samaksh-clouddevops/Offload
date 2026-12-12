import AppKit
import OffloadCore

@main
enum Launcher {
    @MainActor static func main() async {
        let args = CommandLine.arguments
        guard args.dropFirst().first == "--test-drive-round-trip" else {
            OffloadApp.main()
            return
        }
        do {
            guard args.count == 4 else { throw CocoaError(.fileReadInvalidFileName) }
            let source = URL(fileURLWithPath:args[2],isDirectory:true)
            let destination = URL(fileURLWithPath:args[3],isDirectory:true)
            let cloud = CloudWorkspace.shared
            if try await !cloud.connected() { try await cloud.connect() }
            let batch = try await cloud.review([source])
            guard let input = batch.items.first else { throw CocoaError(.fileReadNoPermission) }
            let upload = Transfer(input, account: batch.account, series: UUID())
            let id = try await cloud.archive(upload, previous: nil) { _ in }
            guard let version = try await cloud.cachedCatalog()?.versions.first(where: { $0.id == id }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try await cloud.restore(version,into:destination)
            print("Restored verified archive \(version.id)")
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8))
            exit(1)
        }
    }
}
