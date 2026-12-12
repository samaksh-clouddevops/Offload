import SwiftUI
import OffloadCore

struct FolderDetails: View {
    let breakdown: FolderBreakdown
    let explore: (URL, Bool) -> Void
    let descend: (URL) -> Void
    @State private var selected: String?
    @State private var remainder = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sort = [KeyPathComparator(\StorageUsage.bytes, order: .reverse)]

    var body: some View {
        let total = breakdown.bytes
        let large = Array(breakdown.groups.prefix(12).prefix { Double($0.bytes) > Double(total) * 0.025 })
        let rest = Array(breakdown.groups.dropFirst(large.count))
        let rows = remainder ? rest : breakdown.groups
        if total > 0 {
            let other = total - large.reduce(Int64(0)) { $0 + $1.bytes }
            Text("Area shows the share of this folder. Select a tile to inspect it below.").foregroundStyle(.secondary)
            GeometryReader { proxy in
                let tiles = FolderMap.tiles(sizes: large.map(\.bytes) + [other], in: proxy.size)
                ZStack(alignment: .topLeading) {
                    ForEach(tiles) { tile in
                        let item = tile.id < large.count ? large[tile.id] : nil
                        cell(tile, name: item?.name ?? "Other (\(rest.count))", value: item?.bytes ?? other,
                             active: item.map { $0.id == selected } ?? remainder) {
                            remainder = item == nil; selected = item?.id
                        }.position(x: tile.frame.midX, y: tile.frame.midY)
                    }
                }
            }.frame(height: 230)
        }
        if remainder { Button("Show All Groups") { remainder = false; selected = nil }.workspaceButton() }
        Table(rows.sorted(using: sort), selection: $selected, sortOrder: $sort) {
            TableColumn("Location", value: \.name)
            TableColumn("Files", value: \.count) { Text(String($0.count)) }
            TableColumn("Logical size", value: \.bytes) { Text(bytes($0.bytes)).monospacedDigit() }
        }.frame(height: 245)
        if let item = rows.first(where: { $0.id == selected }) {
            Text(item.url.path).textSelection(.enabled)
            WorkspaceActionGroup {
                Button("Explore Files", systemImage: "magnifyingglass") { explore(item.url, item.kind == .directFiles) }
                    .workspaceButton(prominent: true)
                if item.kind == .folder { Button("Open Breakdown") { descend(item.url) }.workspaceButton() }
            }
        }
    }

    private func cell(_ tile: FolderMap.Tile, name: String, value: Int64, active: Bool,
                      action: @escaping () -> Void) -> some View {
        let palette: [Color] = [.blue, .teal, .purple, .orange, .pink, .indigo]
        let tint = palette[tile.id % palette.count]
        let shape = RoundedRectangle(cornerRadius: 10)
        return Button(action: action) {
            ViewThatFits {
                VStack(alignment: .leading) { Text(name).font(.headline).lineLimit(2); Text(bytes(value)).font(.callout) }.padding(8)
                Text(name).font(.caption).lineLimit(1).padding(4)
                Color.clear
            }.frame(width: max(0, tile.frame.width - 4), height: max(0, tile.frame.height - 4))
                .background(tint.gradient.opacity(active ? 0.4 : 0.18), in: shape)
                .overlay { shape.strokeBorder(active ? Color.primary : tint.opacity(0.5), lineWidth: active ? 2 : 1) }
                .clipShape(shape).contentShape(shape)
        }.buttonStyle(.plain).help(name + " · " + bytes(value)).accessibilityLabel(name).accessibilityValue(bytes(value))
            .accessibilityAddTraits(active ? .isSelected : [])
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: active)
    }
}