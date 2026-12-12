import SwiftUI
import Charts
import OffloadCore

struct StorageOverview: View {
    let highlights: StorageHighlights
    let total: Int64
    let count: Int
    let browse: (String) -> Void
    let folders: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: Double?

    private var selected: StorageHighlights.Category? {
        angle.flatMap { highlights.category(atByteOffset: $0) }
    }

    private var focus: StorageHighlights.Category? { selected ?? highlights.largest }
    private var accent: Color { focus.map { CategoryButton.appearance($0.name).1 } ?? .blue }

    var body: some View {
        Group {
            if total > 0 {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 24) {
                        finding.frame(minWidth: 320, idealWidth: 394, maxWidth: .infinity, alignment: .leading)
                        ring
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        finding
                        ring.frame(maxWidth: .infinity)
                    }
                }
            } else {
                finding
            }
        }.padding(24).guideSurface(tint: accent)

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Browse by file type").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("All Files") { browse("") }.buttonStyle(.link)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 192), spacing: 12)], spacing: 12) {
                ForEach(highlights.categories) { category in
                    CategoryButton(name: category.name, size: bytes(category.bytes), share: category.share,
                                   highlighted: selected?.id == category.id) { browse(category.name) }
                }
            }
        }
    }

    private var finding: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("\(bytes(total)) across \(count.formatted()) scanned \(count == 1 ? "file" : "files")",
                  systemImage: "internaldrive").font(.headline).foregroundStyle(.secondary)
            if let category = focus {
                Text(selected == nil ? "Largest category: \(category.name)" : category.name)
                    .font(.system(size: 29, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader)
                Text("\(bytes(category.bytes)) · \(category.share.formatted(.percent.precision(.fractionLength(0...1)))) of scanned file sizes. Explore to see the biggest files first.")
                    .font(.title3).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(total > 0 ? "Start with the biggest files" : "All scanned files are zero bytes")
                    .font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text("Browse the list and press Space on a file to preview it.")
            }
            WorkspaceActionGroup { actions }.controlSize(.large)
            if selected != nil {
                Button("Reset chart selection") { angle = nil }.buttonStyle(.link)
            } else if total > 0 {
                Text("Click a segment to inspect a file type.").font(.callout).foregroundStyle(.secondary)
            }
        }.animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selected?.id)
    }

    private var ring: some View {
        Chart(highlights.categories.filter { $0.bytes > 0 }) { item in
            SectorMark(angle: .value("Scanned bytes", Double(item.bytes)), innerRadius: .ratio(0.68),
                       outerRadius: .ratio(selected?.id == item.id ? 1 : 0.94), angularInset: 1)
                .cornerRadius(4)
                .foregroundStyle(CategoryButton.appearance(item.name).1.gradient)
                .opacity(selected == nil || selected?.id == item.id ? 1 : 0.48)
                .accessibilityLabel(Text(item.name))
                .accessibilityValue(Text(bytes(item.bytes)))
        }
        .chartLegend(.hidden)
        .chartAngleSelection(value: $angle)
        // The default Mac hover must not change the target on the way to Explore.
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { tap in
                let size = proxy.plotSize
                let radius = min(size.width, size.height) / 2
                let distance = hypot(tap.location.x - size.width / 2, tap.location.y - size.height / 2)
                guard radius > 0, distance >= radius * 0.68, distance <= radius else { return }
                proxy.selectAngleValue(at: proxy.angle(at: tap.location))
            }
        }
        .frame(width: 200, height: 200)
        .overlay {
            VStack(spacing: 3) {
                if let category = focus {
                    Text(category.share, format: .percent.precision(.fractionLength(0...1)))
                        .font(.system(size: 25, weight: .bold, design: .rounded)).monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                    Text(category.name).font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(bytes(total)).font(.title3.bold())
                    Text("Scanned").foregroundStyle(.secondary)
                }
            }.frame(width: 114).multilineTextAlignment(.center).allowsHitTesting(false).accessibilityHidden(true)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: selected?.id)
    }

    @ViewBuilder private var actions: some View {
        if let category = focus {
            Button("Explore \(category.name)", systemImage: "magnifyingglass") { browse(category.name) }
                .workspaceButton(prominent: true)
        } else {
            Button(total > 0 ? "View Largest Files" : "Browse Files", systemImage: "list.bullet") { browse("") }
                .workspaceButton(prominent: true)
        }
        Button("Compare Folders", systemImage: "folder", action: folders).workspaceButton()
    }
}

#if DEBUG
#Preview("Storage · wide") {
    VStack(alignment: .leading, spacing: 18) {
        StorageOverview(highlights: StorageHighlights(categories: [
            "Video": 36_000_000_000, "Audio": 18_000_000_000, "Images": 5_000_000_000,
            "Archives": 800_000_000, "Documents": 200_000_000, "Installers": 0
        ]), total: 60_000_000_000, count: 1_284, browse: { _ in }, folders: {})
    }.padding().frame(width: 790)
}

#Preview("Storage · narrow, tied categories") {
    VStack(alignment: .leading, spacing: 18) {
        StorageOverview(highlights: StorageHighlights(categories: ["Audio": 500, "Images": 500]),
                        total: 1_000, count: 2, browse: { _ in }, folders: {})
    }.padding().frame(width: 460).preferredColorScheme(.dark)
}
#endif