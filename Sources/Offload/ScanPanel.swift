import SwiftUI
import AppKit

struct ScanPanel: View {
    let scanning: Bool
    let progress: String
    let choose: () -> Void
    @Binding var introduced: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let diskImage = NSWorkspace.shared.icon(forFile:"/")

    var body: some View {
        VStack(spacing:18) {
            ZStack {
                ForEach(0..<3) { ring in
                    Circle().stroke(.teal.opacity(0.20 - Double(ring)*0.05),lineWidth:1)
                        .frame(width:CGFloat(114+ring*34),height:CGFloat(114+ring*34))
                }
                Circle().fill(.teal.opacity(0.09)).frame(width:112,height:112)
                Image(nsImage:Self.diskImage).resizable().interpolation(.high)
                    .frame(width:78,height:78).shadow(color:.black.opacity(0.14),radius:6,y:4)
                if scanning {
                    Image(systemName:"waveform").symbolEffect(.pulse,isActive:!reduceMotion)
                        .padding(7).background(.teal,in:Circle()).foregroundStyle(.white)
                        .offset(x:40,y:25)
                }
            }.accessibilityHidden(true)
            Text(scanning ? "Scanning your storage" : "Discover what’s on this Mac")
                .font(.system(size:30,weight:.semibold,design:.rounded))
            Text(scanning ? progress : "Start with one folder or review the startup disk. Google Drive is optional.")
                .monospacedDigit().foregroundStyle(.secondary)
            if !scanning {
                Text("Offload indexes names, dates and sizes locally. Scans skip hidden files, system and library folders, links and cloud-managed content. Scanning does not upload or remove files.")
                    .font(.callout).multilineTextAlignment(.center).frame(maxWidth: 460)
                Button("Choose Folder…", systemImage: "folder.badge.plus", action: choose)
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            Button(action:action) {
                Label(scanning ? "Cancel scan" : "Scan This Mac",systemImage:scanning ? "stop.fill" : "magnifyingglass")
            }.controlSize(.large)
            if !scanning && !introduced { Button("Skip for Now") { introduced = true } }
            else if !scanning { Text("Choose a location when ready, or visit Backups in the sidebar.").font(.caption) }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(.teal.opacity(0.035),in:RoundedRectangle(cornerRadius:20))
        .overlay { RoundedRectangle(cornerRadius:20).strokeBorder(.quaternary) }
        .animation(reduceMotion ? nil : .easeOut(duration:0.2),value:scanning)
    }
}

struct CategoryButton: View {
    let name: String
    let size: String
    let action: () -> Void
    static func appearance(_ category: String) -> (String, Color) {
        switch category {
        case "Audio", "DAW sessions": ("waveform",.purple)
        case "Images": ("photo",.pink)
        case "Video": ("film",.indigo)
        case "Documents": ("doc.text",.blue)
        case "Archives","Installers": ("shippingbox",.orange)
        default: ("doc",.teal)
        }
    }
    var body: some View {
        let (icon,color) = Self.appearance(name)
        Button(action:action) {
            HStack {
                Image(systemName:icon).foregroundStyle(color).frame(width:30,height:30)
                    .background(color.opacity(0.12),in:RoundedRectangle(cornerRadius:8))
                VStack(alignment:.leading) { Text(name).fontWeight(.medium); Text(size).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.tertiary)
            }.padding(10).background(.quaternary.opacity(0.45),in:RoundedRectangle(cornerRadius:10))
        }.buttonStyle(.plain)
    }
}
