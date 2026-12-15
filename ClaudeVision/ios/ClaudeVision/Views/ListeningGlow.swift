import SwiftUI

/// The bottom part of the screen's rounded edge: up the left side, round the corner, along the bottom,
/// round the other corner and up the right side. An open path, so only this part gets stroked.
private struct BottomEdge: Shape {
    var arm: CGFloat       // how far up each side it reaches
    var radius: CGFloat    // the phone's corner radius

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.width / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY - arm))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - r))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r,
                 startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.maxY))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r,
                 startAngle: .degrees(90), endAngle: .degrees(0), clockwise: true)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - arm))
        return p
    }
}

/// A luminous colour edge along the bottom of the screen, in the style of iOS 26's Siri glow but only on the
/// bottom: a bright thin rim, a soft bloom, and colours that flow along the edge. It swells with your voice
/// while the app is listening, so it is obvious the microphone is live.
struct ListeningGlow: View {
    /// 0 off, about 0.4 while waiting for the wake word (the mic is live but not taking a request), 1 while listening.
    let intensity: Double
    let level: () -> Float
    @Environment(\.colorScheme) private var scheme
    @State private var smoother = Smoother()

    /// Rises fast, falls slowly, so the glow breathes with speech instead of flickering.
    final class Smoother {
        var value: CGFloat = 0
        func step(_ raw: CGFloat) -> CGFloat {
            value += (raw - value) * (raw > value ? 0.45 : 0.10)
            return value
        }
    }

    private static let colors: [Color] = [
        Color(red: 1.00, green: 0.36, blue: 0.62),   // pink
        Color(red: 1.00, green: 0.62, blue: 0.27),   // orange
        Color(red: 0.64, green: 0.42, blue: 1.00),   // purple
        Color(red: 0.30, green: 0.55, blue: 1.00),   // blue
        Color(red: 0.25, green: 0.85, blue: 0.91),   // cyan
        Color(red: 1.00, green: 0.36, blue: 0.62),   // back to pink so the sweep joins up
    ]

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            // Speech is around 0.02 to 0.2 RMS; stretch that to 0...1.
            let raw = intensity > 0 ? min(1, CGFloat(level()) * 7) : 0
            let v = smoother.step(raw)
            let breathe = (sin(t * 1.7) + 1) / 2
            let dark = scheme == .dark
            // Colours drift sideways along the edge: two repeats of the palette spread over two screen widths,
            // slid by exactly one repeat per cycle so the loop has no seam.
            let loop = Array(Self.colors.dropLast())
            let phase = CGFloat((t / 6).truncatingRemainder(dividingBy: 1))
            let sweep = LinearGradient(colors: loop + loop + [loop[0]],
                                       startPoint: UnitPoint(x: -phase, y: 0), endPoint: UnitPoint(x: 2 - phase, y: 0))
            let arm = 150 + 130 * v
            let kick = 0.5 + 0.5 * v + 0.15 * breathe

            ZStack {
                // wide soft bloom, then tighter glow, then the bright rim
                BottomEdge(arm: arm, radius: 55).stroke(sweep, style: StrokeStyle(lineWidth: 46 + 40 * v, lineCap: .round))
                    .blur(radius: 34).opacity(0.38 * kick * 1.6)
                BottomEdge(arm: arm, radius: 55).stroke(sweep, style: StrokeStyle(lineWidth: 18 + 16 * v, lineCap: .round))
                    .blur(radius: 14).opacity(0.62 * kick * 1.4)
                BottomEdge(arm: arm, radius: 55).stroke(sweep, style: StrokeStyle(lineWidth: 6 + 4 * v, lineCap: .round))
                    .blur(radius: 3).opacity(0.9)
                BottomEdge(arm: arm, radius: 55).stroke(sweep, style: StrokeStyle(lineWidth: 2.2 + 1.5 * v, lineCap: .round))
                    .opacity(0.95)
            }
            .blendMode(dark ? .plusLighter : .normal)
            .compositingGroup()
            // The sides fade out as they climb, so it reads as a glow rising from the bottom edge.
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .black, location: 0.55),
                                       .init(color: .black, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            )
            .frame(maxWidth: .infinity)
            .frame(height: 300, alignment: .bottom)
            .opacity(intensity * (dark ? 1 : 0.85))
        }
        .animation(.easeInOut(duration: 0.4), value: intensity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
