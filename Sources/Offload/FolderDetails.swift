import SwiftUI
import OffloadCore

struct FolderDetails: View {
    let breakdown: FolderBreakdown
    let explore: (URL, Bool) -> Void
    let descend: (URL) -> Void
    @State private var selected: String?
    @State private var remainder = false
    @State private var sort = [KeyPathComparator(\StorageUsage.bytes, order: .reverse)]

    var body: some View {
        let total = breakdown.bytes
        let large = breakdown.groups.prefix(12).prefix { Double($0.bytes) > Double(total) * 0.025 }
        let rest = Array(breakdown.groups.dropFirst(large.count))
        let rows = remainder ? rest : breakdown.groups
        if total > 0 {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(large) { item in
                        tile(item.name, value: item.bytes, width: proxy.size.width, active: item.id == selected) {
                            remainder = false; selected = item.id
                        }
                    }
                    let other = rest.reduce(Int64(0)) { $0 + $1.bytes }
                    if other > 0 {
                        tile("Other (\(rest.count))", value: other, width: proxy.size.width, active: remainder) {
                            selected = nil; remainder = true
                        }
                    }
                }
            }.frame(height: 90)
        }
        if remainder { Button("Show All Groups") { remainder = false; selected = nil } }
        Table(rows.sorted(using: sort), selection: $selected, sortOrder: $sort) {
            TableColumn("Location", value: \.name)
            TableColumn("Files", value: \.count) { Text(String($0.count)) }
            TableColumn("Logical size", value: \.bytes) { Text(bytes($0.bytes)).monospacedDigit() }
        }.frame(height: 245)
        if let item = rows.first(where: { $0.id == selected }) {
            Text(item.url.path).textSelection(.enabled)
            HStack {
                Button("Explore Files") { explore(item.url, item.kind == .directFiles) }
                if item.kind == .folder { Button("Open Breakdown") { descend(item.url) } }
            }
        }
    }

    private func tile(_ name: String, value: Int64, width: CGFloat, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).lineLimit(2).frame(width: width * CGFloat(value) / CGFloat(breakdown.bytes), height: 90)
                .background(Color.accentColor.opacity(active ? 0.36 : 0.12)).border(.background)
        }.buttonStyle(.plain).help(name + " · " + bytes(value)).accessibilityValue(bytes(value))
    }
}