import ArrowEngine
import AVFoundation
import SwiftUI

/// Where the target face is in a session's picture. The archer drags a ring
/// onto the face in the frame the highlights end on, a second after the last
/// arrow landed; with the face's real size, that turns landings into
/// centimetres. A tap on a landing that is not an arrow leaves it out.
///
/// The first ring is only a guess from where the arrows landed, so Save
/// waits until the archer has moved the ring or said it fits.
struct TargetMarkView: View {
    let session: ProfileSession
    let shots: [TrackedShot]
    let recordingURL: URL?
    var onSave: (TargetMark?) -> Void

    @Environment(\.dismiss) private var dismiss
    /// The face size last chosen, used for the next session marked.
    @AppStorage("targetFaceSizeCM") private var lastFaceSizeCM = 40.0
    @State private var picture: UIImage?
    @State private var unavailable = false
    @State private var mark: TargetMark?
    @State private var confirmed = false
    /// How far the picture is magnified past fitting the stage, and how far
    /// its centre is moved from the stage's, in points.
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var stageSize: CGSize = .zero
    @State private var framed = false
    @State private var interaction: Interaction?

    private static let maxZoom: CGFloat = 16
    static let standardFaces: [Double] = [40, 60, 80, 122]

    var body: some View {
        NavigationStack {
            Group {
                if let picture, let mark {
                    content(picture: picture, mark: mark)
                } else if unavailable {
                    VideoUnavailableView()
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(session.target == nil ? "Mark Target" : "Adjust Target")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let mark { lastFaceSizeCM = mark.faceSizeCM }
                        onSave(mark)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(mark == nil || !confirmed)
                }
            }
        }
        // Dragging on the picture must not pull the sheet away.
        .interactiveDismissDisabled()
        .task { await load() }
    }

    private func content(picture: UIImage, mark: TargetMark) -> some View {
        VStack(spacing: 12) {
            Text("Drag the ring onto the face's outer edge. Tap a dot that isn't an arrow to leave it out.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            GeometryReader { geo in
                stage(picture: picture, mark: mark, size: geo.size)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 12) {
                faceSizeMenu(mark)
                Spacer(minLength: 0)
                Button {
                    frame(mark: mark, container: stageSize)
                } label: {
                    Label("Fit", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .accessibilityHint("Zooms to the ring and the arrows")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Group {
                if confirmed {
                    SessionStatsStrip(group: SessionGroup(shots: shots, mark: mark))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    Button {
                        confirmed = true
                    } label: {
                        Text("Ring Fits the Face")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .frame(minHeight: 60)

            if session.target != nil {
                Button("Remove Mark", role: .destructive) {
                    onSave(nil)
                    dismiss()
                }
                .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func faceSizeMenu(_ mark: TargetMark) -> some View {
        let options = Self.standardFaces.contains(mark.faceSizeCM)
            ? Self.standardFaces : (Self.standardFaces + [mark.faceSizeCM]).sorted()
        return Menu {
            Picker("Face size", selection: Binding(
                get: { self.mark?.faceSizeCM ?? mark.faceSizeCM },
                set: { size in
                    self.mark?.faceSizeCM = size
                    lastFaceSizeCM = size
                }
            )) {
                ForEach(options, id: \.self) { size in
                    Text(Format.faceSize(size)).tag(size)
                }
            }
        } label: {
            Label(Format.faceSize(mark.faceSizeCM), systemImage: "target")
        }
        .accessibilityLabel("Face size")
        .accessibilityValue(Format.faceSize(mark.faceSizeCM))
    }

    // MARK: - Stage

    private func stage(picture: UIImage, mark: TargetMark, size: CGSize) -> some View {
        let geometry = StageGeometry(container: size, aspect: mark.aspect, zoom: zoom, pan: pan)
        let layout = StageLayout(geometry: geometry, mark: mark, shots: shots)

        return ZStack {
            Color(.secondarySystemBackground)

            Image(uiImage: picture)
                .resizable()
                .frame(width: geometry.picture.width, height: geometry.picture.height)
                .position(geometry.point(x: 0.5, y: 0.5))
                .accessibilityHidden(true)

            FaceRings(center: layout.center, radius: layout.radius)
                .accessibilityHidden(true)

            if layout.radius < layout.handleDistance {
                // The handle sits clear of a small ring; a line ties them.
                Path { path in
                    path.move(to: layout.ringEdge)
                    path.addLine(to: layout.handle)
                }
                .stroke(Palette.mediaAccent, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                .accessibilityHidden(true)
            }

            CenterMarker()
                .position(layout.center)
                .accessibilityElement()
                .accessibilityLabel("Middle of the ring")
                .accessibilityActions {
                    Button("Move up") { nudge(dx: 0, dy: -1) }
                    Button("Move down") { nudge(dx: 0, dy: 1) }
                    Button("Move left") { nudge(dx: -1, dy: 0) }
                    Button("Move right") { nudge(dx: 1, dy: 0) }
                }

            ResizeHandle()
                .position(layout.handle)
                .accessibilityElement()
                .accessibilityLabel("Ring size")
                .accessibilityValue("\(Int((mark.radius * 200).rounded())) percent of the picture's height across")
                .accessibilityAdjustableAction { direction in
                    resize(by: direction == .increment ? 1.05 : 1 / 1.05)
                }

            ForEach(layout.dots) { dot in
                LandingDot(number: dot.number, seen: dot.seen, kind: dot.kind, badgeOffset: dot.badgeOffset)
                    .position(dot.point)
                    .accessibilityAction { toggle(dot.number) }
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(stageGesture(layout))
        .coordinateSpace(name: Self.stageSpace)
        .onChange(of: size, initial: true) {
            stageSize = size
            guard !framed, size.width > 0, size.height > 0 else { return }
            framed = true
            frame(mark: mark, container: size)
        }
    }

    private static let stageSpace = "stage"

    // MARK: - Gestures

    /// What a touch on the stage is doing, decided where it went down.
    private enum Interaction {
        case resize(radius: Double, distance: CGFloat)
        case move(x: Double, y: Double)
        case pan(zoom: CGFloat, pan: CGSize, translation: CGSize)

        var isPan: Bool {
            if case .pan = self { return true }
            return false
        }
    }

    /// One gesture for the whole stage, so arrows can sit on top of the
    /// ring's handles without hiding them from a finger: a drag from a
    /// handle or from inside a ring that fits on screen moves the ring, a
    /// drag elsewhere or a pinch moves the picture, and a tap on a dot
    /// leaves the arrow out or puts it back.
    private func stageGesture(_ layout: StageLayout) -> some Gesture {
        SimultaneousGesture(MagnifyGesture(), DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.stageSpace)))
            .onChanged { value in
                guard let drag = value.second, let mark else { return }
                let pinching = value.first != nil
                if interaction == nil || (pinching && interaction?.isPan != true) {
                    interaction = pinching ? .pan(zoom: zoom, pan: pan, translation: drag.translation)
                        : startInteraction(at: drag.startLocation, layout: layout, mark: mark)
                }
                switch interaction {
                case let .resize(radius, distance):
                    let now = hypot(drag.location.x - layout.center.x, drag.location.y - layout.center.y)
                    self.mark?.radius = min(max(radius + Double((now - distance) / layout.geometry.picture.height), 0.002), 1)
                case let .move(x, y):
                    self.mark?.centerX = min(max(x + Double(drag.translation.width / layout.geometry.picture.width), 0), 1)
                    self.mark?.centerY = min(max(y + Double(drag.translation.height / layout.geometry.picture.height), 0), 1)
                case let .pan(startZoom, startPan, baseline):
                    let newZoom = min(max(startZoom * (value.first?.magnification ?? 1), 1), Self.maxZoom)
                    let scale = newZoom / startZoom
                    // Keep the middle of the picture on the stage.
                    let limit = CGSize(width: layout.geometry.fitted.width * newZoom / 2,
                                       height: layout.geometry.fitted.height * newZoom / 2)
                    zoom = newZoom
                    pan = CGSize(
                        width: min(max(startPan.width * scale + drag.translation.width - baseline.width,
                                       -limit.width), limit.width),
                        height: min(max(startPan.height * scale + drag.translation.height - baseline.height,
                                        -limit.height), limit.height)
                    )
                case nil:
                    break
                }
            }
            .onEnded { value in
                defer { interaction = nil }
                guard let drag = value.second else { return }
                let moved = hypot(drag.translation.width, drag.translation.height) > 8
                switch interaction {
                case .resize, .move:
                    if moved {
                        confirmed = true
                    } else if let dot = layout.dot(near: drag.location) {
                        toggle(dot.number)
                    }
                case .pan:
                    if !moved, value.first == nil, let dot = layout.dot(near: drag.location) {
                        toggle(dot.number)
                    }
                case nil:
                    break
                }
            }
    }

    private func startInteraction(at point: CGPoint, layout: StageLayout, mark: TargetMark) -> Interaction {
        let reach: CGFloat = 26
        let fromCenter = hypot(point.x - layout.center.x, point.y - layout.center.y)
        if hypot(point.x - layout.handle.x, point.y - layout.handle.y) <= reach {
            return .resize(radius: mark.radius, distance: fromCenter)
        }
        // A ring bigger than the stage would leave nothing to pan by.
        let ringFits = layout.radius < min(stageSize.width, stageSize.height) * 0.45
        if fromCenter <= reach || (ringFits && fromCenter < layout.radius) {
            return .move(x: mark.centerX, y: mark.centerY)
        }
        return .pan(zoom: zoom, pan: pan, translation: .zero)
    }

    /// Moves the ring a tenth of its radius, for VoiceOver.
    private func nudge(dx: Double, dy: Double) {
        guard let mark else { return }
        let step = max(mark.radius * 0.1, 0.002)
        self.mark?.centerX = min(max(mark.centerX + dx * step / mark.aspect, 0), 1)
        self.mark?.centerY = min(max(mark.centerY + dy * step, 0), 1)
        confirmed = true
    }

    private func resize(by factor: Double) {
        guard let mark else { return }
        self.mark?.radius = min(max(mark.radius * factor, 0.002), 1)
        confirmed = true
    }

    private func toggle(_ number: Int) {
        guard var mark else { return }
        if let index = mark.excluded.firstIndex(of: number) {
            mark.excluded.remove(at: index)
        } else {
            mark.excluded.append(number)
        }
        self.mark = mark
    }

    /// Magnifies the picture onto the ring and the arrows: the face can be
    /// a few dozen pixels across in the whole picture.
    private func frame(mark: TargetMark, container: CGSize) {
        guard container.width > 0, container.height > 0 else { return }
        // In fractions of the picture's width and height.
        var minX = mark.centerX - mark.radius / mark.aspect, maxX = mark.centerX + mark.radius / mark.aspect
        var minY = mark.centerY - mark.radius, maxY = mark.centerY + mark.radius
        for shot in shots where !mark.excluded.contains(shot.number) {
            minX = min(minX, shot.landingX); maxX = max(maxX, shot.landingX)
            minY = min(minY, shot.landingY); maxY = max(maxY, shot.landingY)
        }
        let midX = (minX + maxX) / 2, midY = (minY + maxY) / 2
        let halfWidth = max((maxX - minX) / 2 * 1.3, 0.125)
        let halfHeight = max((maxY - minY) / 2 * 1.3, 0.125 * mark.aspect)
        let fitted = StageGeometry(container: container, aspect: mark.aspect, zoom: 1, pan: .zero).fitted
        let fill = min(container.width / (fitted.width * 2 * halfWidth),
                       container.height / (fitted.height * 2 * halfHeight))
        withAnimation(.easeInOut(duration: 0.25)) {
            zoom = min(max(fill, 1), Self.maxZoom)
            pan = CGSize(width: -(midX - 0.5) * fitted.width * zoom,
                         height: -(midY - 0.5) * fitted.height * zoom)
        }
    }

    // MARK: - Loading

    private func load() async {
        guard let url = await SessionVideo.url(for: session, recordingURL: recordingURL) else {
            unavailable = true
            return
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2160, height: 2160)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // The highlight reel's closing frame: every arrow is in by then.
        let last = shots.last?.impactTime ?? session.duration / 2
        let seconds = min(max(0, last + 1.0), max(0, session.duration - 0.1))
        guard let (image, _) = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        else {
            unavailable = true
            return
        }
        let aspect = Double(image.width) / Double(max(image.height, 1))
        picture = UIImage(cgImage: image)
        confirmed = session.target != nil
        mark = session.target ?? TargetMark.around(shots, aspect: aspect, faceSizeCM: lastFaceSizeCM)
    }
}

/// The picture fitted into the stage, magnified and moved: maps fractions of
/// the picture to points on the stage and back.
private struct StageGeometry {
    let container: CGSize
    /// The picture's size when it just fits the stage.
    let fitted: CGSize
    /// Its size as shown.
    let picture: CGSize
    let pan: CGSize

    init(container: CGSize, aspect: Double, zoom: CGFloat, pan: CGSize) {
        let ratio = CGFloat(max(aspect, 0.01))
        let width = max(container.width, 1), height = max(container.height, 1)
        fitted = width / height > ratio
            ? CGSize(width: height * ratio, height: height)
            : CGSize(width: width, height: width / ratio)
        picture = CGSize(width: fitted.width * zoom, height: fitted.height * zoom)
        self.container = container
        self.pan = pan
    }

    func point(x: Double, y: Double) -> CGPoint {
        CGPoint(x: container.width / 2 + pan.width + (CGFloat(x) - 0.5) * picture.width,
                y: container.height / 2 + pan.height + (CGFloat(y) - 0.5) * picture.height)
    }
}

/// Where everything on the stage goes, in points: the ring, its handle,
/// and each landing with a number badge placed clear of its neighbours.
private struct StageLayout {
    struct Dot: Identifiable {
        var id: Int { number }
        let number: Int
        let point: CGPoint
        let seen: Bool
        let kind: LandingDot.Kind
        var badgeOffset: CGSize = .zero
    }

    let geometry: StageGeometry
    let center: CGPoint
    let radius: CGFloat
    /// The resize handle stays this far from the middle, however small
    /// the ring, so the two never overlap.
    let handleDistance: CGFloat = 48
    let handle: CGPoint
    let ringEdge: CGPoint
    let dots: [Dot]

    init(geometry: StageGeometry, mark: TargetMark, shots: [TrackedShot]) {
        self.geometry = geometry
        center = geometry.point(x: mark.centerX, y: mark.centerY)
        radius = CGFloat(mark.radius) * geometry.picture.height
        let diagonal = CGFloat(0.5).squareRoot()
        let reach = max(radius, handleDistance)
        handle = CGPoint(x: center.x + reach * diagonal, y: center.y + reach * diagonal)
        ringEdge = CGPoint(x: center.x + radius * diagonal, y: center.y + radius * diagonal)

        let group = SessionGroup(shots: shots, mark: mark)
        let misses = Set(group.arrows.filter(\.isMiss).map(\.number))
        let excluded = Set(mark.excluded)
        let placed = shots.map { shot in
            Dot(number: shot.number, point: geometry.point(x: shot.landingX, y: shot.landingY),
                seen: shot.landingSeen,
                kind: excluded.contains(shot.number) ? .excluded : misses.contains(shot.number) ? .miss : .hit)
        }
        dots = Self.placeBadges(placed)
    }

    /// The dot a tap at `point` meant: the nearest within a fingertip.
    func dot(near point: CGPoint) -> Dot? {
        dots.map { ($0, hypot($0.point.x - point.x, $0.point.y - point.y)) }
            .filter { $0.1 <= 22 }
            .min { $0.1 < $1.1 }?.0
    }

    /// Puts each number where it covers the fewest other dots and numbers,
    /// trying the top right first.
    private static func placeBadges(_ dots: [Dot]) -> [Dot] {
        let candidates = [CGSize(width: 14, height: -12), CGSize(width: 14, height: 12),
                          CGSize(width: -14, height: -12), CGSize(width: -14, height: 12),
                          CGSize(width: 0, height: -19), CGSize(width: 0, height: 19),
                          CGSize(width: 21, height: 0), CGSize(width: -21, height: 0)]
        let dotRects = dots.map { CGRect(x: $0.point.x - 8, y: $0.point.y - 8, width: 16, height: 16) }
        var badges: [CGRect] = []
        var result = dots
        for (index, dot) in dots.enumerated() {
            let width = 8 + 7 * CGFloat(String(dot.number).count), height: CGFloat = 16
            func rect(_ offset: CGSize) -> CGRect {
                CGRect(x: dot.point.x + offset.width - width / 2, y: dot.point.y + offset.height - height / 2,
                       width: width, height: height)
            }
            func overlap(_ candidate: CGRect) -> CGFloat {
                let others = dotRects.enumerated().filter { $0.offset != index }.map(\.element) + badges
                return others.reduce(0) { total, other in
                    let common = candidate.intersection(other)
                    return common.isNull ? total : total + common.width * common.height
                }
            }
            var best = candidates[0], bestOverlap = CGFloat.infinity
            for candidate in candidates {
                let area = overlap(rect(candidate))
                if area < bestOverlap { best = candidate; bestOverlap = area }
                if area == 0 { break }
            }
            result[index].badgeOffset = best
            badges.append(rect(best))
        }
        return result
    }
}

/// The face's outline and the edges of its five colour bands, so the ring
/// can be lined up with the gold as well as the edge.
private struct FaceRings: View {
    let center: CGPoint
    let radius: CGFloat

    var body: some View {
        Canvas { context, _ in
            for band in 1...5 {
                let r = radius * CGFloat(band) / 5
                let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
                let outer = band == 5
                context.stroke(circle, with: .color(.black.opacity(0.45)), lineWidth: outer ? 4.5 : 2.5)
                context.stroke(circle, with: .color(outer ? Palette.mediaAccent : .white.opacity(0.8)),
                               lineWidth: outer ? 2.5 : 1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Where an arrow landed: filled when it was seen to stay there, hollow
/// when its landing was projected from the end of its flight. Green on the
/// face, white beyond it, grey with a cross when left out.
private struct LandingDot: View {
    enum Kind { case hit, miss, excluded }

    let number: Int
    let seen: Bool
    let kind: Kind
    let badgeOffset: CGSize

    var body: some View {
        let color: Color = switch kind {
        case .hit: Palette.mediaAccent
        case .miss: .white
        case .excluded: Color(white: 0.55)
        }
        ZStack {
            Circle().stroke(Color.black.opacity(0.6), lineWidth: 5)
            Circle().stroke(color, lineWidth: 2.5)
            if seen { Circle().fill(color).padding(2) }
            if kind == .excluded {
                Image(systemName: "xmark")
                    .font(.system(size: 7, weight: .black))
                    .foregroundStyle(.black)
            }
        }
        .frame(width: 13, height: 13)
        .overlay {
            Text("\(number)")
                .font(.caption2.weight(.bold).monospacedDigit())
                .dynamicTypeSize(...DynamicTypeSize.large)
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .background(.black.opacity(0.65), in: Capsule())
                .fixedSize()
                .offset(badgeOffset)
        }
        .frame(width: 44, height: 44)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(kind == .excluded ? "Counts it in the group again" : "Leaves it out of the group")
        .accessibilityAddTraits(.isButton)
    }

    private var accessibilityText: String {
        let state = switch kind {
        case .hit: "on the face"
        case .miss: "a miss"
        case .excluded: "left out"
        }
        return "Arrow \(number), \(state)\(seen ? "" : ", landing estimated")"
    }
}

/// The middle of the ring: a hollow circle with ticks outside it, so the
/// gold and any arrow there still show.
private struct CenterMarker: View {
    var body: some View {
        Canvas { context, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            var marks = Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
            for (dx, dy) in [(0.0, -1.0), (0.0, 1.0), (-1.0, 0.0), (1.0, 0.0)] {
                marks.move(to: CGPoint(x: c.x + dx * 10, y: c.y + dy * 10))
                marks.addLine(to: CGPoint(x: c.x + dx * 16, y: c.y + dy * 16))
            }
            context.stroke(marks, with: .color(.black.opacity(0.5)), lineWidth: 4)
            context.stroke(marks, with: .color(Palette.mediaAccent), lineWidth: 2)
        }
        .frame(width: 44, height: 44)
        .allowsHitTesting(false)
    }
}

private struct ResizeHandle: View {
    var body: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: 28, height: 28)
            .background(Palette.mediaAccent, in: Circle())
            .overlay(Circle().stroke(.black.opacity(0.4), lineWidth: 1))
            .frame(width: 44, height: 44)
            .allowsHitTesting(false)
    }
}
