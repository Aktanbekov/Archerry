import ArrowEngine
import SwiftUI

/// A session's arrows on a clean face of the size the archer marked: each
/// arrow a dot, filled where its landing was seen and hollow where it was
/// estimated, with the group's centre and the line between the two arrows
/// that set the group size. Misses show beyond the face.
struct GroupPlotView: View {
    let group: SessionGroup
    let faceSizeCM: Double

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let scale = side / 2 / extentCM
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let faceDiameter = CGFloat(faceSizeCM) * scale

            ZStack {
                TargetFaceView(hit: nil, showsCrosshair: false, showsArrowShaft: false)
                    .frame(width: faceDiameter, height: faceDiameter)
                    .position(center)

                Canvas { context, _ in
                    func point(_ x: Double, _ y: Double) -> CGPoint {
                        CGPoint(x: center.x + CGFloat(x) * scale, y: center.y - CGFloat(y) * scale)
                    }
                    let dot = max(5, side * 0.018)

                    if let (a, b) = group.widestPair {
                        var line = Path()
                        line.move(to: point(a.x, a.y))
                        line.addLine(to: point(b.x, b.y))
                        context.stroke(line, with: .color(.white.opacity(0.9)),
                                       style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        context.stroke(line, with: .color(.black),
                                       style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 3]))
                    }

                    for arrow in group.arrows {
                        let p = point(arrow.x, arrow.y)
                        let circle = Path(ellipseIn: CGRect(x: p.x - dot, y: p.y - dot, width: 2 * dot, height: 2 * dot))
                        let inner = circle.strokedPath(StrokeStyle(lineWidth: 2.5))
                        context.stroke(circle, with: .color(.white), lineWidth: 5)
                        if arrow.landingSeen {
                            context.fill(circle, with: .color(Self.arrowColor))
                        } else {
                            context.fill(circle, with: .color(.white))
                            context.fill(inner, with: .color(Self.arrowColor))
                        }
                    }

                    if let centre = group.center {
                        let p = point(centre.x, centre.y)
                        let arm = dot * 1.6
                        var cross = Path()
                        cross.move(to: CGPoint(x: p.x - arm, y: p.y))
                        cross.addLine(to: CGPoint(x: p.x + arm, y: p.y))
                        cross.move(to: CGPoint(x: p.x, y: p.y - arm))
                        cross.addLine(to: CGPoint(x: p.x, y: p.y + arm))
                        context.stroke(cross, with: .color(.white), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        context.stroke(cross, with: .color(.black), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Group plot")
        .accessibilityValue(spoken)
    }

    /// The face's colours never change with the appearance, so neither do
    /// the arrows: the light accent reads on every band.
    static let arrowColor = Color(uiColor: UIColor(Palette.accent).resolvedColor(
        with: UITraitCollection(userInterfaceStyle: .light)))

    /// Half the plot's width in centimetres: the face, or wider to take in
    /// the farthest miss.
    private var extentCM: Double {
        let farthest = group.arrows.map(\.distance).max() ?? 0
        return max(faceSizeCM / 2 * 1.04, farthest * 1.1)
    }

    private var spoken: String {
        var parts = ["\(Format.faceSize(faceSizeCM))", Format.hits(group.hits.count)]
        if group.misses > 0 { parts.append("\(group.misses) missed the face") }
        if let size = group.groupSize { parts.append("widest spread \(Format.distance(size))") }
        if group.center != nil { parts.append("centre \(Format.groupOffset(group))") }
        return parts.joined(separator: ", ")
    }
}

/// What the plot's marks mean.
struct GroupPlotLegend: View {
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
            GridRow {
                Label { Text("Seen landing") } icon: {
                    Circle().fill(GroupPlotView.arrowColor).frame(width: 10, height: 10)
                }
                Label("Group centre", systemImage: "plus")
            }
            GridRow {
                Label { Text("Estimated") } icon: {
                    Circle().strokeBorder(GroupPlotView.arrowColor, lineWidth: 2).frame(width: 10, height: 10)
                }
                Label { Text("Widest spread") } icon: {
                    Rectangle().fill(.secondary).frame(width: 14, height: 1.5)
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}
