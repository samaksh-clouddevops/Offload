import SwiftUI

extension View {
    // Keep glass on controls, not behind dense text or chart marks.
    @ViewBuilder func workspaceButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) }
            else { buttonStyle(.glass) }
        } else {
            standardWorkspaceButton(prominent)
        }
        #else
        standardWorkspaceButton(prominent)
        #endif
    }

    @ViewBuilder private func standardWorkspaceButton(_ prominent: Bool) -> some View {
        if prominent { buttonStyle(.borderedProminent) }
        else { buttonStyle(.bordered) }
    }

    func guideSurface(tint: Color = .teal) -> some View {
        modifier(GuideSurface(tint: tint))
    }

    @ViewBuilder func workspaceGlassGroup() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) { self }
        } else { self }
        #else
        self
        #endif
    }

    /// Reserve the bar's height, including when its controls stack in a narrow window.
    @ViewBuilder func workspaceBar<Bar: View>(@ViewBuilder content: () -> Bar) -> some View {
        let bar = content().padding(.horizontal, 6).padding(.vertical, 8)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            safeAreaBar(edge: .bottom, spacing: 0) { bar }
                .scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) { bar.background(Color(nsColor: .windowBackgroundColor)) }
        }
        #else
        safeAreaInset(edge: .bottom, spacing: 0) { bar.background(Color(nsColor: .windowBackgroundColor)) }
        #endif
    }

    func workspaceCapsule(_ id: String, in namespace: Namespace.ID, interactive: Bool = false) -> some View {
        modifier(WorkspaceCapsule(id: id, namespace: namespace, interactive: interactive))
    }
}

private struct WorkspaceCapsule: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let label = content.padding(.horizontal, 14).padding(.vertical, 8).contentShape(Capsule())
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !opaque, contrast == .standard {
            label.glassEffect(.regular.interactive(interactive), in: Capsule())
                .glassEffectID(id, in: namespace)
                .glassEffectTransition(.matchedGeometry)
        } else { solid(label) }
        #else
        solid(label)
        #endif
    }

    private func solid(_ label: some View) -> some View {
        label.background(Color(nsColor: .controlBackgroundColor), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.primary.opacity(contrast == .increased ? 0.6 : 0.18))
                .allowsHitTesting(false) }
    }
}

/// A group of related controls, not a glass background behind more glass.
struct WorkspaceActionGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { content }.workspaceGlassGroup()
            VStack(alignment: .leading, spacing: 8) { content }.workspaceGlassGroup()
        }
    }
}

private struct GuideSurface: ViewModifier {
    let tint: Color
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let base = Color(nsColor: .controlBackgroundColor)
        content.frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    base
                    if !opaque && contrast == .standard {
                        MeshGradient(width: 3, height: 3, points: [
                            [0, 0], [0.5, 0], [1, 0],
                            [0, 0.5], [0.64, 0.42], [1, 0.5],
                            [0, 1], [0.5, 1], [1, 1]
                        ], colors: [tint, base, .cyan, base, base, tint, base, .blue, .indigo])
                        .opacity(scheme == .dark ? 0.24 : 0.15)
                    }
                }.clipShape(shape).allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.5 : 0.1))
                    .allowsHitTesting(false)
            }
    }
}

/// The caller supplies the denominator: total scan size or the largest row in a ranking.
struct ComparisonBar: View {
    let fraction: Double
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var visible = false

    var body: some View {
        let ratio = CGFloat(min(1, max(0, fraction)))
        Capsule().fill(Color.primary.opacity(0.09))
            .overlay(alignment: .leading) {
                Capsule().fill((contrast == .increased ? Color.primary : tint).gradient)
                    .scaleEffect(x: visible || reduceMotion ? ratio : 0, y: 1, anchor: .leading)
            }
            .frame(height: 7).accessibilityHidden(true)
            .animation(reduceMotion ? nil : .smooth(duration: 0.38), value: visible)
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: ratio)
            .onAppear { visible = true }
    }
}

struct ScanArtwork: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        ZStack {
            Image(systemName: "folder.fill").font(.system(size: 100))
                .foregroundStyle(.blue.gradient).shadow(color: .blue.opacity(0.16), radius: 10, y: 8)
            card("photo.fill", color: .pink, position: -1)
            card("doc.text.fill", color: .indigo, position: 1)
            card("waveform", color: .teal, position: 0)
        }
        .frame(width: 154, height: 126).accessibilityHidden(true)
        .onAppear { expanded = true }
    }

    private func card(_ symbol: String, color: Color, position: Double) -> some View {
        let open = expanded || reduceMotion
        return Image(systemName: symbol).font(.title2.bold()).foregroundStyle(color)
            .frame(width: 46, height: 56)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
            .shadow(color: .black.opacity(0.13), radius: 4, y: 3)
            .rotationEffect(.degrees(open ? position * 14 : 0))
            .offset(x: open ? CGFloat(position * 39) : 0, y: open ? (position == 0 ? -9 : 2) : 8)
            .animation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.25), value: expanded)
    }
}