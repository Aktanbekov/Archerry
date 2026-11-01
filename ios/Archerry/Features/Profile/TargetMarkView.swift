import ArrowEngine
import AVFoundation
import SwiftUI

/// Where the target face is in a session's picture. The archer drags a ring
/// onto the face in the frame the highlights end on, a second after the last
/// arrow landed; with the face's real size, that turns landings into
/// centimetres. A tap on a landing that is not an arrow leaves it out.
struct TargetMarkView: View {
    let session: ProfileSession
    let shots: [TrackedShot]
    let recordingURL: URL?
    var onSave: (TargetMark?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picture: UIImage?
    @State private var unavailable = false
    @State private var mark: TargetMark?
    /// How far the picture is magnified past fitting the stage, and how far
    /// its centre is moved from the stage's, in points.
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var framed = false
    @State private var gestureStart: (zoom: CGFloat, pan: CGSize)?
    @State private var centerAtDragStart: (x: Double, y: Double)?

    private static let maxZoom: CGFloat = 16

    var body: some View {
        NavigationStack {
            Group {
                if let picture, let mark {
                    content(picture: picture, mark: mark)
                } else if unavailable {
                    EmptyStateView(
                        icon: "video.slash",
                        title: "Video unavailable",
                        message: "The video was removed or photo access changed."
                    )
                } else {
                    ProgressView().tint(Palette.accent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.background)
            .navigationTitle("Mark the target")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(mark)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(mark == nil)
                }
            }
        }
        .task { await load() }
    }

    private func content(picture: UIImage, mark: TargetMark) -> some View {
        VStack(spacing: 14) {
            Text("Drag the ring onto the target face: its middle onto the gold, the handle onto the outer edge. Tap a dot that isn't an arrow to leave it out.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            GeometryReader { geo in
                stage(picture: picture, mark: mark, size: geo.size)
            }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous))

            SessionStatsStrip(group: SessionGroup(shots: shots, mark: mark))
                .padding(14)
                .card()

            faceSize(mark)

            if session.target != nil {
                Button("Remove mark", role: .destructive) {
                    onSave(nil)
                    dismiss()
                }
                .font(.system(size: 15))
            }
        }
        .screenPadding()
        .padding(.vertical, 12)
    }

    // MARK: - Stage

    private func stage(picture: UIImage, mark: TargetMark, size: CGSize) -> some View {
        let geometry = StageGeometry(container: size, aspect: mark.aspect, zoom: zoom, pan: pan)
        let group = SessionGroup(shots: shots, mark: mark)
        let misses = Set(group.arrows.filter(\.isMiss).map(\.number))
        let excluded = Set(mark.excluded)
        let center = geometry.point(x: mark.centerX, y: mark.centerY)
        let radius = CGFloat(mark.radius) * geometry.picture.height
        let edge = CGPoint(x: center.x + radius * 0.7071, y: center.y + radius * 0.7071)

        return ZStack {
            Palette.surfaceElevated

            Image(uiImage: picture)
                .resizable()
                .frame(width: geometry.picture.width, height: geometry.picture.height)
                .position(geometry.point(x: 0.5, y: 0.5))
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            Color.clear
                .contentShape(Rectangle())
                .gesture(panAndZoom(geometry))

            FaceRings(center: center, radius: radius)
                .allowsHitTesting(false)

            ForEach(shots) { shot in
                let kind: LandingDot.Kind = excluded.contains(shot.number)
                    ? .excluded : misses.contains(shot.number) ? .miss : .hit
                LandingDot(number: shot.number, seen: shot.landingSeen, kind: kind)
                    .onTapGesture { toggle(shot.number) }
                    .position(geometry.point(x: shot.landingX, y: shot.landingY))
            }

            CenterHandle()
                .gesture(moveCenter(geometry, mark: mark))
                .accessibilityLabel("Middle of the face")
                .position(center)

            Handle(systemImage: "arrow.up.left.and.arrow.down.right")
                .gesture(resize(geometry, mark: mark))
                .accessibilityLabel("Edge of the face")
                .position(edge)
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: Self.stageSpace)
        .onChange(of: size, initial: true) { frameRing(container: size, mark: mark) }
    }

    private static let stageSpace = "stage"

    private func panAndZoom(_ geometry: StageGeometry) -> some Gesture {
        SimultaneousGesture(MagnifyGesture(), DragGesture())
            .onChanged { value in
                let start = gestureStart ?? (zoom, pan)
                if gestureStart == nil { gestureStart = start }
                let newZoom = min(max(start.zoom * (value.first?.magnification ?? 1), 1), Self.maxZoom)
                let scale = newZoom / start.zoom
                let moved = value.second?.translation ?? .zero
                // Keep the middle of the picture on the stage.
                let limit = CGSize(width: geometry.fitted.width * newZoom / 2,
                                   height: geometry.fitted.height * newZoom / 2)
                zoom = newZoom
                pan = CGSize(
                    width: min(max(start.pan.width * scale + moved.width, -limit.width), limit.width),
                    height: min(max(start.pan.height * scale + moved.height, -limit.height), limit.height)
                )
            }
            .onEnded { _ in gestureStart = nil }
    }

    private func moveCenter(_ geometry: StageGeometry, mark: TargetMark) -> some Gesture {
        DragGesture(coordinateSpace: .named(Self.stageSpace))
            .onChanged { value in
                let start = centerAtDragStart ?? (mark.centerX, mark.centerY)
                if centerAtDragStart == nil { centerAtDragStart = start }
                self.mark?.centerX = min(max(start.x + Double(value.translation.width / geometry.picture.width), 0), 1)
                self.mark?.centerY = min(max(start.y + Double(value.translation.height / geometry.picture.height), 0), 1)
            }
            .onEnded { _ in centerAtDragStart = nil }
    }

    private func resize(_ geometry: StageGeometry, mark: TargetMark) -> some Gesture {
        DragGesture(coordinateSpace: .named(Self.stageSpace))
            .onChanged { value in
                let finger = geometry.fraction(of: value.location)
                let dx = (finger.x - mark.centerX) * mark.aspect, dy = finger.y - mark.centerY
                self.mark?.radius = min(max((dx * dx + dy * dy).squareRoot(), 0.002), 1)
            }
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

    /// Opens magnified on the ring and what is around it: the face can be a
    /// few dozen pixels across in the whole picture.
    private func frameRing(container: CGSize, mark: TargetMark) {
        guard !framed, container.width > 0, container.height > 0 else { return }
        framed = true
        let halfWidth = max(mark.radius / mark.aspect * 1.6, 0.125)
        let halfHeight = max(mark.radius * 1.6, 0.125 * mark.aspect)
        let fitted = StageGeometry(container: container, aspect: mark.aspect, zoom: 1, pan: .zero).fitted
        let fill = min(container.width / (fitted.width * 2 * halfWidth),
                       container.height / (fitted.height * 2 * halfHeight))
        zoom = min(max(fill, 1), Self.maxZoom)
        pan = CGSize(width: -(mark.centerX - 0.5) * fitted.width * zoom,
                     height: -(mark.centerY - 0.5) * fitted.height * zoom)
    }

    // MARK: - Face size

    private func faceSize(_ mark: TargetMark) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Face size")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.textSecondary)
                Spacer()
                Text("\(Int(mark.faceSizeCM)) cm")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .monospacedDigit()
            }
            Slider(
                value: Binding(get: { self.mark?.faceSizeCM ?? mark.faceSizeCM },
                               set: { self.mark?.faceSizeCM = $0 }),
                in: 20...122,
                step: 2
            )
            .tint(Palette.accent)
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
        mark = session.target ?? TargetMark.around(shots, aspect: aspect, faceSizeCM: 40)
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

    func fraction(of point: CGPoint) -> (x: Double, y: Double) {
        (Double((point.x - container.width / 2 - pan.width) / picture.width + 0.5),
         Double((point.y - container.height / 2 - pan.height) / picture.height + 0.5))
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
    }
}

/// Where an arrow landed: filled when it was seen to stay there, hollow when
/// its landing was projected from the end of its flight.
private struct LandingDot: View {
    enum Kind { case hit, miss, excluded }

    let number: Int
    let seen: Bool
    let kind: Kind

    var body: some View {
        let color: Color = switch kind {
        case .hit: .red
        case .miss: .orange
        case .excluded: .gray
        }
        ZStack {
            Circle().stroke(Color.white, lineWidth: 4)
            Circle().stroke(color, lineWidth: 2)
            if seen { Circle().fill(color).padding(3) }
            if kind == .excluded {
                Image(systemName: "xmark")
                    .font(.system(size: 7, weight: .black))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 13, height: 13)
        .shadow(color: .black.opacity(0.5), radius: 2)
        .overlay(alignment: .topTrailing) {
            Text("\(number)")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 3)
                .background(.black.opacity(0.6), in: Capsule())
                .fixedSize()
                .offset(x: 14, y: -10)
        }
        .frame(width: 34, height: 34)
        .contentShape(Circle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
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

/// The middle of the face: a hollow ring with a cross, so a landing there
/// still shows through.
private struct CenterHandle: View {
    var body: some View {
        ZStack {
            Circle().stroke(Color.black.opacity(0.45), lineWidth: 4.5)
            Circle().stroke(Palette.mediaAccent, lineWidth: 2.5)
            Path { path in
                path.move(to: CGPoint(x: 0, y: 14))
                path.addLine(to: CGPoint(x: 28, y: 14))
                path.move(to: CGPoint(x: 14, y: 0))
                path.addLine(to: CGPoint(x: 14, y: 28))
            }
            .stroke(Palette.mediaAccent, lineWidth: 1.5)
        }
        .frame(width: 28, height: 28)
        .frame(width: 44, height: 44)
        .contentShape(Circle())
    }
}

private struct Handle: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: 24, height: 24)
            .background(Palette.mediaAccent, in: Circle())
            .overlay(Circle().stroke(.black.opacity(0.4), lineWidth: 1))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}
