import Foundation
import Network
import IOKit.ps
import OffloadCore

/// Supplies signals only; CloudLibrary owns polling, queue dispatch and manual controls.
@MainActor final class ProjectConditionsMonitor {
    private var monitor: NWPathMonitor?
    private var expensive: Bool?

    private(set) var online: Bool?

    func start(_ changed: @escaping @MainActor @Sendable () -> Void) {
        guard monitor == nil else { return }
        let path = NWPathMonitor()
        path.pathUpdateHandler = { [weak self] value in
            let connected = value.status == .satisfied
            let cost: Bool? = connected ? value.isExpensive : nil
            Task { @MainActor [weak self] in
                guard let self, self.online != connected || self.expensive != cost else { return }
                self.online = connected
                self.expensive = cost
                changed()
            }
        }
        path.start(queue: DispatchQueue(label: "Offload.ProjectNetwork"))
        monitor = path
    }

    func reason(_ conditions: ProjectConditions) -> String? {
        var battery: Bool?
        if conditions.waitOnBattery, let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
            switch source as String {
            case kIOPSACPowerValue: battery = false
            case kIOPSBatteryPowerValue: battery = true
            // Unknown sources (including UPS) keep external-power-only jobs waiting.
            default: break
            }
        }
        return conditions.waitingReason(battery: battery, expensive: expensive)
    }
}