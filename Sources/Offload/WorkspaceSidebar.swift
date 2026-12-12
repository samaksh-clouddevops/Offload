import SwiftUI

enum SectionName: String, Identifiable {
    case overview = "Overview", recommendations = "Recommendations"
    case explorer = "Storage Explorer", analysis = "Smart Storage"
    case projects = "Music Projects", media = "Media Library"
    case review = "Installer Review", duplicates = "Duplicates"
    case cloud = "Backups", transfers = "Transfers"

    var id: Self { self }
    var icon: String {
        switch self {
        case .overview: "chart.bar"
        case .recommendations: "checklist"
        case .explorer: "internaldrive"
        case .analysis: "chart.bar.xaxis"
        case .projects: "pianokeys"
        case .media: "photo.on.rectangle"
        case .review: "shippingbox"
        case .duplicates: "square.on.square"
        case .cloud: "externaldrive.badge.icloud"
        case .transfers: "arrow.up.arrow.down"
        }
    }
}

struct WorkspaceSidebar: View {
    @Binding var page: SectionName?
    private let library = CloudLibrary.shared

    var body: some View {
        List(selection: $page) {
            Section("Workspace") {
                destinations([.overview, .recommendations, .explorer, .analysis])
            }
            Section("Library") {
                destinations([.projects, .media, .review, .duplicates])
            }
            Section("Google Drive") {
                destinations([.cloud])
                Label(SectionName.transfers.rawValue, systemImage: SectionName.transfers.icon)
                    .badge(library.transfers.count { $0.state.active || $0.state == .queued })
                    .tag(SectionName.transfers)
                if library.historyWarning != nil {
                    Label("Check transfer history", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary)
                } else if library.transfers.contains(where: { $0.needsRepair || $0.state == .failed || $0.state == .waiting }) {
                    Label("Needs attention", systemImage: "exclamationmark.triangle").font(.caption)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 192, ideal: 218)
        .navigationTitle("Offload")
    }

    private func destinations(_ items: [SectionName]) -> some View {
        ForEach(items) { item in Label(item.rawValue, systemImage: item.icon).tag(item) }
    }
}