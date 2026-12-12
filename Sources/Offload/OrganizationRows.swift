import SwiftUI
import OffloadCore

struct OrganizationRows: View {
    let preview: OrganizationPreview
    @Binding var choices: [String: String]

    var body: some View {
        let eligible = preview.items.filter { $0.access == .movable }
        let groups = Dictionary(grouping: eligible) { $0.parent ?? "" }
        let exceptions = preview.items.filter { $0.access != .movable && $0.access != .folder }
        if preview.unavailable > 0 {
            Label("\(preview.unavailable) items could not be inspected. Check access and select again.", systemImage: "exclamationmark.triangle")
        }
        if groups.isEmpty || preview.folders.count < 2 {
            Text("No eligible moves. Include eligible files and at least two authorized folders with their parent folders.")
        } else {
            HStack {
                Text("\(eligible.count) eligible files · \(Set(choices.values).count) proposed destinations")
                Spacer()
                Button("Use Suggestions") {
                    for file in eligible where choices[file.id] == nil {
                        choices[file.id] = preview.suggested(file)
                    }
                }
                Button("Deselect All") { choices = [:] }.disabled(choices.isEmpty)
            }
        }
        List {
            ForEach(groups.keys.sorted(), id: \.self) { parent in
                Section {
                    ForEach(groups[parent] ?? []) { file in row(file) }
                } header: {
                    HStack {
                        Text("From: " + preview.label(parent)).textSelection(.enabled)
                        Spacer()
                        Button("Deselect Group") {
                            for file in groups[parent] ?? [] { choices[file.id] = nil }
                        }
                    }
                }
            }
            Section("Authorized folders") {
                ForEach(preview.folders) { folder in
                    Label(preview.label(folder.id), systemImage: "folder").textSelection(.enabled)
                    Text(folder.access.explanation).font(.caption)
                }
            }
            if !exceptions.isEmpty {
                Section("Keep in place") {
                    ForEach(exceptions) { file in details(file) }
                }
            }
        }
        Text("Suggestions match the file extension to a unique folder name. Editing this preview creates no folders and moves no files.").font(.caption)
    }

    private func row(_ file: OrganizationItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            details(file)
            if let category = file.suggestedCategory { Text("Suggested category: " + category).font(.caption) }
            Picker("To", selection: Binding(get: { choices[file.id] ?? "" }, set: { choices[file.id] = $0.isEmpty ? nil : $0 })) {
                Text("Keep in place").tag("")
                ForEach(preview.folders.filter { $0.id != file.parent }) { folder in
                    Text(preview.label(folder.id)).tag(folder.id)
                }
            }.accessibilityLabel("Destination for \(file.name)")
            if let problem = preview.conflict(file, selections: choices) {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }.padding(.vertical, 4)
    }

    private func details(_ file: OrganizationItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(file.name).bold().textSelection(.enabled)
            Text(file.access.explanation)
            Text("\(file.mimeType ?? "Unknown type") · \(bytes(file.bytes)) · Drive modified: \(file.modified == .distantPast ? "Unknown" : file.modified.formatted())")
                .foregroundStyle(.secondary)
            Text("Created: \(file.created?.formatted() ?? "Unknown") · Owner: \(file.owned.map { $0 ? "Me" : "Other" } ?? "Unknown") · ID: \(file.id)")
                .textSelection(.enabled)
        }.font(.caption)
    }
}