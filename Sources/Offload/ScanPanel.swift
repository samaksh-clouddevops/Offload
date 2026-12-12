import SwiftUI

struct ScanPanel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let page: SectionName
    let root: URL?
    let scanning: Bool
    let progress: String
    let choose: () -> Void
    let openBackups: () -> Void
    let action: () -> Void

    private var prompt: (title: String, hint: String) {
        switch page {
        case .projects: ("Find your music projects", "Choose a folder with FL Studio, Logic Pro or Ableton sessions to see related files together.")
        case .duplicates: ("Find identical files", "Choose a folder, then compare files with the same size to see which ones match exactly.")
        case .media: ("Browse photos, video and audio", "Choose a folder with media files. You can preview them without opening another app.")
        case .review: ("Find old installers", "Try Downloads to see disk images and installer packages you can inspect in Finder.")
        case .recommendations: ("Find files worth reviewing", "Choose a folder to look for older media, large archives and music projects.")
        default: ("What’s taking up space?", "Try your Downloads folder first. Offload will show what takes up the most space and which files to look at first.")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if scanning {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text.magnifyingglass").font(.largeTitle)
                                .foregroundStyle(.blue.gradient).symbolEffect(.pulse, isActive: !reduceMotion)
                                .accessibilityHidden(true)
                            Text("Looking through your files").font(.title.bold())
                        }
                        Text(root?.path ?? "").lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        ProgressView().progressViewStyle(.linear).accessibilityLabel("Scanning files")
                        Text(progress).font(.headline).monospacedDigit()
                        Text("You can stop at any time. Scanning doesn’t change your files.").foregroundStyle(.secondary)
                        Button("Cancel Scan", action: action).workspaceButton()
                    }.padding(26).guideSurface(tint: .blue)
                } else {
                    welcome
                    VStack(alignment: .leading, spacing: 14) {
                        Text("How it works").font(.title3.bold())
                        step("folder.fill", .blue, "1. Choose a folder", "The scan starts when you click Scan Folder.")
                        step("chart.pie.fill", .indigo, "2. Explore the results", "Pick a file type, then select a file and press Space to preview it.")
                        step("icloud.and.arrow.up.fill", .teal, "3. Back up only if you want to", "Review your selection before uploading a copy to Google Drive. Originals stay on your Mac.")
                    }.padding(.horizontal, 8)
                    Divider()
                    Button("Skip the scan and open Backups", systemImage: "externaldrive.badge.icloud", action: openBackups)
                        .buttonStyle(.link)
                }
            }.frame(maxWidth: 800, alignment: .leading).padding(8).frame(maxWidth: .infinity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: scanning)
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 28) { heading.frame(minWidth: 305, idealWidth: 380); ScanArtwork() }
                heading
            }
            WorkspaceActionGroup { locations }.controlSize(.large)
            Label("Scans stay on this Mac. No uploads or deletions.", systemImage: "lock.fill").font(.callout)
            DisclosureGroup("What does a scan include?") {
                Text("Offload reads names, dates and sizes. It skips hidden files, system and Library folders, links and cloud-managed items. Scan This Mac checks accessible locations on the startup disk.")
                    .foregroundStyle(.secondary).padding(.top, 4)
            }.font(.callout)
        }.padding(24).guideSurface()
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(prompt.title).font(.system(size: 32, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader)
            Text(prompt.hint).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var locations: some View {
        Button("Choose Folder…", systemImage: "folder.badge.plus", action: choose).workspaceButton(prominent: true)
        Button("Scan This Mac", systemImage: "internaldrive", action: action).workspaceButton()
    }

    private func step(_ symbol: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(color.gradient)
                .frame(width: 38, height: 38).background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
    }
}

struct CategoryButton: View {
    let name: String
    let size: String
    let share: Double
    let highlighted: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    static func appearance(_ category: String) -> (String, Color) {
        switch category {
        case "Audio": ("waveform",.purple)
        case "DAW sessions": ("pianokeys",.mint)
        case "Images": ("photo",.pink)
        case "Video": ("film",.indigo)
        case "Documents": ("doc.text",.blue)
        case "Archives": ("archivebox",.orange)
        case "Installers": ("shippingbox",.brown)
        default: ("doc",.teal)
        }
    }
    var body: some View {
        let (icon, color) = Self.appearance(name)
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: icon).font(.title3).foregroundStyle(color.gradient)
                        .frame(width: 32, height: 32).background(color.opacity(0.13), in: Circle())
                    Text(name).font(.headline).lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        .offset(x: hovered && !reduceMotion ? 2 : 0)
                }
                HStack {
                    Text(size).font(.title3.weight(.semibold))
                    Spacer(minLength: 4)
                    Text(share, format: .percent.precision(.fractionLength(0...1))).foregroundStyle(.secondary)
                }.monospacedDigit()
                ComparisonBar(fraction: share, tint: color)
            }.padding(14).background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay {
                    shape.strokeBorder(highlighted || hovered ? color : Color.primary.opacity(0.1),
                                       lineWidth: highlighted ? 2 : 1)
                }.contentShape(shape)
        }.buttonStyle(.plain)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: hovered)
            .accessibilityLabel("Explore \(name)")
            .accessibilityValue("\(size), \(share.formatted(.percent.precision(.fractionLength(0...1)))) of scanned sizes")
    }
}

#if DEBUG
#Preview("Welcome") {
    ScanPanel(page: .overview, root: nil, scanning: false, progress: "", choose: {}, openBackups: {}, action: {})
        .frame(width: 790, height: 620)
}

#Preview("Scan · dark") {
    ScanPanel(page: .overview, root: URL(fileURLWithPath: "/Example/Downloads"), scanning: true,
              progress: "Scanned 1,284 files…", choose: {}, openBackups: {}, action: {})
        .frame(width: 620, height: 360).preferredColorScheme(.dark)
}
#endif
