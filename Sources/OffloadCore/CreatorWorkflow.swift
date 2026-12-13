import Foundation

public struct ProjectConditions: Codable, Equatable, Sendable {
    public let waitOnBattery: Bool
    public let waitOnExpensiveNetwork: Bool

    public init(waitOnBattery: Bool = false, waitOnExpensiveNetwork: Bool = false) {
        self.waitOnBattery = waitOnBattery
        self.waitOnExpensiveNetwork = waitOnExpensiveNetwork
    }

    public func waitingReason(battery: Bool?, expensive: Bool?) -> String? {
        if waitOnBattery {
            guard let battery else { return "Power source unavailable" }
            if battery { return "Waiting for external power" }
        }
        if waitOnExpensiveNetwork {
            guard let expensive else { return "Network cost unavailable" }
            if expensive { return "Waiting for an unmetered network" }
        }
        return nil
    }
}

public enum CreatorAction: String, Sendable {
    case rescan = "Rescan Folder"
    case refresh = "Refresh Drive"
    case connect = "Connect Google Drive…"
    case project = "Back Up Project…"
    case media = "Back Up Media…"
    case files = "Back Up Files…"
    case dependencies = "Inspect Dependencies"
    case compare = "Compare Revisions"
    case inspect = "Inspect Changed Files"
    case keep = "Keep Local"

    public var outcome: String {
        switch self {
        case .rescan: "Scan evidence is incomplete or out of date. Rebuild the folder index before continuing."
        case .refresh: "Drive evidence is unavailable. Refresh the backup catalog before choosing a backup."
        case .connect: "Open Backups to select an account. Nothing uploads."
        case .project: "Check the entire folder, including hidden items, before confirming a Drive backup. Originals stay here."
        case .media, .files: "Check these files and choose Drive destinations. Upload starts only after confirmation; originals stay here."
        case .dependencies: "Inspect this project's sessions and required paths. External files are not included automatically."
        case .compare: "Open this project to compare session contents. No version is selected for removal."
        case .inspect: "Open just the affected paths to check their backup status. Nothing is overwritten."
        case .keep: "Hide this suggestion until its evidence changes. Files, pins and schedules stay unchanged."
        }
    }
}

extension StorageRecommendation {
    public func nextAction(current: Bool, connected: Bool, stale: Bool) -> CreatorAction {
        guard current else { return .rescan }
        if decision.action == .keep { return .keep }
        if reason == .conflicting { return isProject ? .compare : .inspect }
        guard connected else { return .connect }
        guard !stale else { return .refresh }
        if decision.action == .inspect { return isProject ? .dependencies : .inspect }
        if isProject { return .project }
        return reason == .olderMedia ? .media : .files
    }
}