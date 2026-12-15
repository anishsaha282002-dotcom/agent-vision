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
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Color(.systemBackground)
            RadialGradient(colors: [Color.anthropicOrange.opacity(dark ? 0.35 : 0.22), .clear],
                           center: .topLeading, startRadius: 10, endRadius: 380)
            RadialGradient(colors: [Color.indigo.opacity(dark ? 0.32 : 0.16), .clear],
                           center: .bottomTrailing, startRadius: 10, endRadius: 420)
            RadialGradient(colors: [Color.teal.opacity(dark ? 0.18 : 0.12), .clear],
                           center: UnitPoint(x: 0.9, y: 0.25), startRadius: 10, endRadius: 260)
        }
        .ignoresSafeArea()
    }
}

extension Color {
    /// Text and icons on the glass and the backdrop: white in dark mode, black in light mode.
    static let ink = Color(UIColor { $0.userInterfaceStyle == .dark ? .white : .black })
}

/// A font that follows the user's text size (Settings → Display & Brightness → Text Size, and Accessibility sizes),
/// starting from a design size in points. Used in place of fixed `.font(.system(size:))`.
struct ScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design
    private let digits: Bool

    init(_ size: CGFloat, weight: Font.Weight, design: Font.Design, digits: Bool) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.weight = weight; self.design = design; self.digits = digits
    }

    func body(content: Content) -> some View {
        let font = Font.system(size: size, weight: weight, design: design)
        return content.font(digits ? font.monospacedDigit() : font)
    }
}

extension View {
    func scaledFont(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default, digits: Bool = false) -> some View {
        modifier(ScaledFont(size, weight: weight, design: design, digits: digits))
    }
}
