import Foundation
import CoreServices

/// One recursive stream per approved root. No event path is used as a file grant.
/// Resolve bookmarks and manage the streams off the UI actor.
public actor ScheduleWatcher {
    private var running = [UUID: Stream]()
    private var revision = 0
    public init() {}

    public func update(_ schedules: [BackupSchedule], revision: Int, restart: Bool,
                       changed: @escaping @Sendable (UUID) -> Void) -> Set<UUID> {
        guard revision > self.revision else { return [] }
        self.revision = revision
        let enabled = schedules.filter { !$0.paused }
        let ids = Set(enabled.map(\.id))
        if restart { running.removeAll() }
        running = running.filter { ids.contains($0.key) }
        for rule in enabled where running[rule.id] == nil {
            let id = rule.id
            running[id] = try? Stream(rule) { changed(id) }
        }
        return Set(running.keys)
    }

    private final class Callback: Sendable {
        let notify: @Sendable () -> Void
        init(_ notify: @escaping @Sendable () -> Void) { self.notify = notify }
    }

    private final class Stream {
        private let handle: FSEventStreamRef
        private let scoped: URL?

        init(_ rule: BackupSchedule, changed: @escaping @Sendable () -> Void) throws {
            let folder = try rule.grant.resolve()
            let access = try rule.grant.start(folder)
            do {
                try rule.validateScope(for: folder)
                let callback = Callback(changed)
                var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
                    retain: { pointer in
                        guard let pointer else { return nil }
                        _ = Unmanaged<Callback>.fromOpaque(pointer).retain()
                        return pointer
                    }, release: { pointer in
                        if let pointer { Unmanaged<Callback>.fromOpaque(pointer).release() }
                    }, copyDescription: nil)
                let stream = withExtendedLifetime(callback) {
                    FSEventStreamCreate(nil, { _, info, _, _, _, _ in
                        guard let info else { return }
                        Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue().notify()
                    }, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                    2, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
                }
                guard let stream else { throw CocoaError(.fileReadUnknown) }
                FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
                guard FSEventStreamStart(stream) else {
                    FSEventStreamInvalidate(stream)
                    FSEventStreamRelease(stream)
                    throw CocoaError(.fileReadUnknown)
                }
                handle = stream
                scoped = access ? folder : nil
            } catch {
                if access { folder.stopAccessingSecurityScopedResource() }
                throw error
            }
        }

        deinit {
            FSEventStreamStop(handle)
            FSEventStreamInvalidate(handle)
            FSEventStreamRelease(handle)
            scoped?.stopAccessingSecurityScopedResource()
        }
    }
}