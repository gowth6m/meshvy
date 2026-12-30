import SwiftUI

/// The OpenConvoy mark: an O linked with a C. The O passes over the C at the
/// top and, where it would pass under it at the bottom, breaks into a convoy
/// of dots.
///
/// Drawn rather than loaded from the PNG so it stays crisp at any size and
/// picks up the theme. The numbers match `Resources/brand/mark-on-dark.svg`,
/// which the website's `tools/render/mark.mjs` generates from the same set.
public struct BrandMark: View {
    public var size: CGFloat
    /// The O and its dots.
    public var tint: SwiftUI.Color = Theme.markTint
    /// The C.
    public var accent: SwiftUI.Color = Theme.markAccent

    public init(
        size: CGFloat,
        tint: SwiftUI.Color = Theme.markTint,
        accent: SwiftUI.Color = Theme.markAccent
    ) {
        self.size = size
        self.tint = tint
        self.accent = accent
    }

    // Geometry, in the SVG's units. Angles are degrees, 0 at the top, clockwise.
    private static let stroke: CGFloat = 3.4
    private static let radius: CGFloat = 8.5
    private static let oCentre = CGPoint(x: 18, y: 24)
    private static let cCentre = CGPoint(x: 28, y: 24)
    private static let oArc: (CGFloat, CGFloat) = (225, 504)
    private static let cArc: (CGFloat, CGFloat) = (140, 400)
    /// Where the O crosses over the C.
    private static let weave: (CGFloat, CGFloat) = (20, 55)
    /// The convoy: centre and radius of each dot.
    private static let dots: [(CGFloat, CGFloat, CGFloat)] = [
        (15.038, 31.967, 1.35),
        (17.974, 32.5, 1.05),
        (20.391, 32.157, 0.8),
    ]
    /// The SVG's viewBox: the mark's own box, padded by half a stroke.
    private static let box = CGRect(x: 7.8, y: 13.8, width: 30.4, height: 20.4)

    private var scale: CGFloat { size / Self.box.width }

    private func point(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - Self.box.minX) * scale, y: (p.y - Self.box.minY) * scale)
    }

    /// An arc drawn as short segments, so the direction never depends on
    /// which way up the coordinate system is.
    private func arc(_ centre: CGPoint, from start: CGFloat, to end: CGFloat) -> Path {
        var path = Path()
        let steps = max(Int((end - start) / 3), 2)
        for i in 0...steps {
            let degrees = start + (end - start) * CGFloat(i) / CGFloat(steps)
            let t = (degrees - 90) * .pi / 180
            let p = point(CGPoint(
                x: centre.x + Self.radius * cos(t),
                y: centre.y + Self.radius * sin(t)
            ))
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }

    public var body: some View {
        Canvas { context, _ in
            let line = StrokeStyle(lineWidth: Self.stroke * scale, lineCap: .round, lineJoin: .round)

            context.stroke(arc(Self.oCentre, from: Self.oArc.0, to: Self.oArc.1), with: .color(tint), style: line)
            for dot in Self.dots {
                let centre = point(CGPoint(x: dot.0, y: dot.1))
                let r = dot.2 * scale
                context.fill(
                    Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2)),
                    with: .color(tint)
                )
            }

            // The C, with a gap cut where the O passes over it.
            context.drawLayer { layer in
                let band = arc(Self.oCentre, from: Self.weave.0, to: Self.weave.1)
                    .strokedPath(StrokeStyle(lineWidth: (Self.stroke + 2.4) * scale, lineCap: .round))
                layer.clip(to: band, options: .inverse)
                layer.stroke(arc(Self.cCentre, from: Self.cArc.0, to: Self.cArc.1), with: .color(accent), style: line)
            }
        }
        .frame(width: size, height: size * (Self.box.height / Self.box.width))
    }
}
