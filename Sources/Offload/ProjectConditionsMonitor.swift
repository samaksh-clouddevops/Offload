import Foundation
import Network
import IOKit.ps
import OffloadCore

/// Supplies signals only; CloudLibrary owns polling, queue dispatch and manual controls.
@MainActor final class ProjectConditionsMonitor {
    private var monitor: NWPathMonitor?
    private var expensive: Bool?

    func reason(_ conditions: ProjectConditions) -> String? {
        if conditions.waitOnExpensiveNetwork, monitor == nil {
            let path = NWPathMonitor()
            path.pathUpdateHandler = { [weak self] value in
                let cost: Bool? = value.status == .satisfied ? value.isExpensive : nil
                Task { @MainActor in self?.expensive = cost }
            }
            path.start(queue: DispatchQueue(label: "Offload.ProjectNetwork"))
            monitor = path
        }
        var battery: Bool?
        if conditions.waitOnBattery, let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
            switch source as String {
            case kIOPSACPowerValue: battery = false
            case kIOPSBatteryPowerValue, kIOPSUPSPowerValue: battery = true
            default: break
            }
        }
        return conditions.waitingReason(battery: battery, expensive: expensive)
    }
}