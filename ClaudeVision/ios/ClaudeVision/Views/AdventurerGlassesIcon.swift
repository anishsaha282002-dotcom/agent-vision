import SwiftUI

/// Meta glasses drawn in the "Adventurer" style: thick squared frames, tinted lenses, a small
/// camera dot on the left corner. Used as Ava's avatar and in the status pill.
struct AdventurerGlassesIcon: View {
    var color: Color = .anthropicOrange

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let frame = max(h * 0.13, 1.5)
            let lensW = w * 0.40, lensH = h * 0.72
            let y = h * 0.14
            let corner = CGSize(width: h * 0.2, height: h * 0.2)
            let left = CGRect(x: w * 0.07, y: y, width: lensW, height: lensH)
            let right = CGRect(x: w - w * 0.07 - lensW, y: y, width: lensW, height: lensH)

            for rect in [left, right] {
                let lens = Path(roundedRect: rect, cornerSize: corner, style: .continuous)
                ctx.fill(lens, with: .linearGradient(
                    Gradient(colors: [color.opacity(0.55), color.opacity(0.15)]),
                    startPoint: CGPoint(x: rect.midX, y: rect.minY),
                    endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
                ctx.stroke(lens, with: .color(color), lineWidth: frame)
            }

            // Bridge
            var bridge = Path()
            bridge.move(to: CGPoint(x: left.maxX, y: y + lensH * 0.28))
            bridge.addQuadCurve(to: CGPoint(x: right.minX, y: y + lensH * 0.28),
                                control: CGPoint(x: w / 2, y: y + lensH * 0.05))
            ctx.stroke(bridge, with: .color(color), lineWidth: frame * 0.9)

            // Temples
            for (from, to) in [(CGPoint(x: left.minX, y: y + lensH * 0.2), CGPoint(x: 0, y: y + lensH * 0.1)),
                               (CGPoint(x: right.maxX, y: y + lensH * 0.2), CGPoint(x: w, y: y + lensH * 0.1))] {
                var t = Path()
                t.move(to: from)
                t.addLine(to: to)
                ctx.stroke(t, with: .color(color), style: StrokeStyle(lineWidth: frame * 0.9, lineCap: .round))
            }

            // Camera dot on the left corner
            let dot = CGRect(x: left.minX + frame * 0.3, y: left.minY + frame * 0.3, width: frame * 0.7, height: frame * 0.7)
            ctx.fill(Path(ellipseIn: dot), with: .color(.black.opacity(0.7)))
        }
        .aspectRatio(2.3, contentMode: .fit)
    }
}
