import SwiftUI
import Charts
import OffloadCore

struct ScanTrends: View {
    let history: ScanHistory?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Scanned size over time", systemImage: "chart.xyaxis.line").font(.headline)
            if let history, history.points.count > 1 {
                if let change = history.change {
                    Text(change == 0 ? "Same size as the previous scan" :
                         "\(bytes(abs(change))) \(change > 0 ? "more" : "less") than the previous scan")
                        .font(.title3.bold()).monospacedDigit()
                } else {
                    Text("One of the last two scans skipped items. Their sizes may not be comparable.")
                }
                Chart(history.points.indices, id: \.self) { index in
                    let point = history.points[index]
                    BarMark(x: .value("Scan", index + 1),
                            y: .value("Scanned bytes", point.bytes))
                        .foregroundStyle(point.skipped > 0 ? Color.orange : Color.indigo)
                        .cornerRadius(3)
                        .accessibilityLabel(Text(point.date.formatted()))
                        .accessibilityValue(Text("\(bytes(point.bytes)), \(point.files) files, \(point.skipped) skipped"))
                }.chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 80)
                Text("Last \(history.points.count) scans, oldest first. File sizes, not free space. Orange bars include skips.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Compare individual scans") {
                    ForEach(history.points.reversed()) { point in
                        LabeledContent(point.date.formatted(date: .abbreviated, time: .standard),
                                       value: "\(bytes(point.bytes)) · \(point.files) files · \(point.skipped) skipped")
                    }.font(.callout).monospacedDigit()
                }
            } else {
                Text(history == nil ? "No history for this scan. Comparisons require a consistent folder and disk identity." :
                        "Use Rescan on this folder later to compare with this scan.")
                    .foregroundStyle(.secondary)
            }
        }.padding(16).guideSurface(tint: .indigo)
    }
}