import SwiftUI

/// Apple's Liquid Glass (iOS 26+) with a frosted-material fallback for older iOS.
/// All glass in the app goes through these so the look stays in one place.
extension View {
    /// Glass in any shape. `tint` colours the glass; `interactive` adds the press/bounce response.
    @ViewBuilder
    func liquidGlass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: interactive), in: shape)
        } else {
            self.background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint { shape.fill(tint.opacity(0.18)) }
                }
            }
        }
    }

    @ViewBuilder
    func liquidGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        liquidGlass(Capsule(), tint: tint, interactive: interactive)
    }

    @available(iOS 26.0, *)
    fileprivate static func glass(tint: Color?, interactive: Bool) -> Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }
}

/// Groups nearby glass so it blends and renders efficiently (a plain container on older iOS).
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

/// Soft colour behind the glass when there is no camera picture, so the glass has something to refract.
struct AmbientBackdrop: View {
    var body: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [Color.anthropicOrange.opacity(0.35), .clear],
                           center: .topLeading, startRadius: 10, endRadius: 380)
            RadialGradient(colors: [Color.indigo.opacity(0.32), .clear],
                           center: .bottomTrailing, startRadius: 10, endRadius: 420)
            RadialGradient(colors: [Color.teal.opacity(0.18), .clear],
                           center: UnitPoint(x: 0.9, y: 0.25), startRadius: 10, endRadius: 260)
        }
        .ignoresSafeArea()
    }
}
