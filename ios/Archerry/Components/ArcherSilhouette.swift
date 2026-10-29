import SwiftUI

/// A simplified archer at full draw, built from stroked limbs so it fills as
/// one solid silhouette. The figure keeps a fixed 0.62:1 aspect inside
/// whatever rect it is given, so it never stretches.
struct ArcherSilhouette: Shape {
    static let aspect: CGFloat = 0.62

    func path(in rect: CGRect) -> Path {
        // Fit a correctly proportioned box inside the available rect.
        var box = rect
        if rect.width / rect.height > Self.aspect {
            let width = rect.height * Self.aspect
            box = CGRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: rect.height)
        } else {
            let height = rect.width / Self.aspect
            box = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        }

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height)
        }
        func limb(_ points: [CGPoint], width: CGFloat) -> Path {
            var path = Path()
            path.addLines(points)
            return path.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }

        let h = box.height
        var path = Path()

        // Head.
        let headRadius = h * 0.052
        let head = point(0.40, 0.085)
        path.addEllipse(in: CGRect(
            x: head.x - headRadius,
            y: head.y - headRadius,
            width: headRadius * 2,
            height: headRadius * 2
        ))

        // Torso, leaning very slightly back into the draw.
        path.addPath(limb([point(0.42, 0.14), point(0.46, 0.50)], width: h * 0.105))

        // Bow arm, extended down range.
        path.addPath(limb([point(0.46, 0.20), point(0.64, 0.185), point(0.78, 0.195)], width: h * 0.042))

        // Draw arm: elbow high and back, hand at the anchor under the chin.
        path.addPath(limb([point(0.43, 0.20), point(0.26, 0.155), point(0.37, 0.115)], width: h * 0.038))

        // Legs.
        path.addPath(limb([point(0.45, 0.50), point(0.36, 0.74), point(0.31, 0.99)], width: h * 0.052))
        path.addPath(limb([point(0.47, 0.50), point(0.57, 0.74), point(0.63, 0.99)], width: h * 0.052))

        // Bow limbs curving around the bow hand.
        var bow = Path()
        bow.move(to: point(0.84, -0.03))
        bow.addQuadCurve(to: point(0.84, 0.43), control: point(0.99, 0.20))
        path.addPath(bow.strokedPath(StrokeStyle(lineWidth: h * 0.018, lineCap: .round)))

        // String, pulled back to the anchor.
        path.addPath(limb([point(0.84, -0.03), point(0.38, 0.12), point(0.84, 0.43)], width: h * 0.008))

        return path
    }
}

/// Places the silhouette in a scene and exposes the point where the arrow
/// leaves the bow, so a trajectory can start exactly at the bow hand.
struct ArcherPlacement {
    var center: CGPoint
    var width: CGFloat

    var height: CGFloat { width / ArcherSilhouette.aspect }

    var origin: CGPoint {
        CGPoint(x: center.x - width / 2, y: center.y - height / 2)
    }

    /// Where the arrow sits on the bow, in scene coordinates.
    var bowHand: CGPoint {
        CGPoint(x: origin.x + width * 0.84, y: origin.y + height * 0.195)
    }

    /// Feet line, useful for standing the figure on a floor.
    var feet: CGFloat { origin.y + height }

    init(center: CGPoint, width: CGFloat) {
        self.center = center
        self.width = width
    }

    /// Places the figure so its feet land on `ground`.
    init(standingAt x: CGFloat, ground: CGFloat, width: CGFloat) {
        let height = width / ArcherSilhouette.aspect
        self.center = CGPoint(x: x, y: ground - height / 2)
        self.width = width
    }
}

extension View {
    /// Sizes and positions a silhouette according to its placement.
    func archerFrame(_ placement: ArcherPlacement) -> some View {
        frame(width: placement.width, height: placement.height)
            .position(placement.center)
    }
}

#Preview {
    ZStack {
        Palette.background.ignoresSafeArea()
        ArcherSilhouette()
            .fill(Color.white)
            .frame(width: 140, height: 226)
    }
}
