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
            let existing = Set(try await cloud.versions().map(\.id))
            if try await !cloud.connected() { try await cloud.connect() }
            try await cloud.archive(source)
            let versions = try await cloud.versions().filter { !existing.contains($0.id) && $0.name == source.lastPathComponent }
            guard versions.count == 1, let version = versions.first else { throw CocoaError(.fileReadCorruptFile) }
            try await cloud.restore(version,into:destination)
            print("Restored verified archive \(version.id)")
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8))
            exit(1)
        }
    }
}
