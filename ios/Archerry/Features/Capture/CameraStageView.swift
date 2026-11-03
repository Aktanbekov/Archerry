import SwiftUI
import UIKit

/// The live camera: first framing the target inside the guide ring, then
/// recording the session while the tracker follows each arrow, with a
/// running count and a mark where each one landed.
struct CameraStageView: View {
    var recorder: SessionRecorder
    var onClose: () -> Void
    var onSettings: () -> Void
    var onRecorded: (SessionRecorder.Recording) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var pinchBase: Double?
    @State private var toast: String?
    @State private var recordingFailed = false
    /// Where the last arrow landed, on screen, while it is marked.
    @State private var landingMark: CGPoint?

    private static let guidePink = Color(hex: 0xFF3B6E)

    private var isRecording: Bool { recorder.phase == .recording }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch recorder.phase {
            case .unavailable(let reason):
                unavailable(reason)
            default:
                camera
            }
        }
        .statusBarHidden()
        .task { await recorder.prepare() }
        .onAppear {
            recorder.onSourceEnded = { stop() }
        }
        .onChange(of: recorder.shots.count) { _, count in
            guard count > 0 else { return }
            show(toast: "Arrow \(count)")
            if let landing = recorder.latestLanding { mark(landing) }
        }
        .onChange(of: scenePhase) { _, phase in
            // The camera stops in the background; keep what was recorded.
            if phase == .background, isRecording { stop() }
        }
        .alert("Recording failed", isPresented: $recordingFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Nothing was saved. Check that there is free space on the phone and try again.")
        }
    }

    // MARK: - Camera

    private var camera: some View {
        ZStack {
            if let layer = recorder.previewLayer {
                CameraPreviewView(layer: layer)
                    .ignoresSafeArea()
                    .gesture(pinch)
            }

            guideRing

            GeometryReader { _ in
                if let landingMark {
                    LandingMarker()
                        .position(landingMark)
                        .transition(.opacity)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                banners
                Spacer()
                if !isRecording {
                    Text("Fit the target inside the circle\nfor best results.")
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 6)
                        .padding(.bottom, 28)
                }
                bottomBar
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            if let toast {
                Text(toast)
                    .font(.headline)
                    .foregroundStyle(Palette.onAccent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Palette.accent, in: Capsule())
                    .transition(.opacity)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 84)
            }

            if recorder.phase == .finishing || recorder.phase == .starting {
                Color.black.opacity(recorder.phase == .finishing ? 0.6 : 0.3).ignoresSafeArea()
                VStack(spacing: 14) {
                    ProgressView().tint(.white).controlSize(.large)
                    Text(recorder.phase == .finishing ? "Preparing highlights…" : "Starting camera…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                }
            }
        }
    }

    /// Where the target should sit. Pink until the phone is steady, then
    /// green; faint while recording so it does not get in the way.
    private var guideRing: some View {
        GeometryReader { geo in
            let ring = Self.ringRect(in: geo.size)
            let steady = recorder.isSteady ?? true
            Circle()
                .strokeBorder(steady ? Palette.mediaAccent : Self.guidePink, lineWidth: 4)
                .background(Circle().fill((steady ? Palette.mediaAccent : Self.guidePink).opacity(0.08)))
                .frame(width: ring.width, height: ring.height)
                .position(x: ring.midX, y: ring.midY)
                .opacity(isRecording ? 0.3 : 1)
                .animation(.easeInOut(duration: 0.25), value: steady)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private static func ringRect(in size: CGSize) -> CGRect {
        let side = min(size.width * 0.62, size.height * 0.4)
        return CGRect(x: size.width / 2 - side / 2, y: size.height * 0.44 - side / 2, width: side, height: side)
    }

    private var topBar: some View {
        ZStack {
            HStack {
                if !isRecording {
                    RoundIconButton(systemImage: "xmark", label: "Close", overVideo: true, action: onClose)
                }
                Spacer()
                if !isRecording {
                    RoundIconButton(systemImage: "gearshape", label: "Settings", overVideo: true, action: onSettings)
                }
            }

            if isRecording, let started = recorder.recordingStarted {
                TimelineView(.periodic(from: started, by: 1)) { context in
                    HStack(spacing: 8) {
                        Circle().fill(Color.red).frame(width: 10, height: 10)
                        Text(Self.clock(context.date.timeIntervalSince(started)))
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.55), in: Capsule())
                }
            } else if let steady = recorder.isSteady, recorder.phase == .ready {
                Pill(
                    text: steady ? "Steady" : "Hold still",
                    systemImage: steady ? "checkmark.circle.fill" : "move.3d",
                    foreground: steady ? Palette.mediaAccent : Self.guidePink
                )
            }
        }
        .frame(height: 52)
    }

    @ViewBuilder
    private var banners: some View {
        VStack(spacing: 8) {
            if recorder.usesDemoVideo {
                Pill(text: "Simulator: playing the demo video", systemImage: "film")
            }
            if recorder.microphoneDenied {
                HStack(spacing: 10) {
                    Image(systemName: "mic.slash.fill")
                        .foregroundStyle(Self.guidePink)
                    Text("Microphone is off. Arrows are still tracked, but the recording will have no sound.")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Allow") { Self.openSettings() }
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Palette.mediaAccent)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .padding(12)
                .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(.top, 8)
    }

    private var bottomBar: some View {
        ZStack {
            HStack(spacing: 12) {
                if isRecording {
                    shotCounter
                } else {
                    if recorder.canZoom {
                        textButton(recorder.quality.rawValue, label: "Recording quality") {
                            recorder.cycleQuality()
                        }
                        textButton(Self.zoomText(recorder.zoom), label: "Zoom") {
                            recorder.cycleZoom()
                        }
                    }
                }
                Spacer()
            }

            recordButton
        }
        .frame(height: 96)
    }

    private var recordButton: some View {
        Button {
            if isRecording {
                stop()
            } else {
                recorder.startRecording()
            }
        } label: {
            ZStack {
                if isRecording {
                    Circle()
                        .strokeBorder(Color.white, lineWidth: 4)
                        .frame(width: 84, height: 84)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.red)
                        .frame(width: 32, height: 32)
                } else {
                    Circle()
                        .fill(Color.black)
                        .frame(width: 88, height: 88)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                    Text("START")
                        .font(.title3.weight(.heavy))
                        .foregroundStyle(.white)
                }
            }
        }
        .buttonStyle(PressableButtonStyle())
        // The button is a fixed circle, so its word stops growing early.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .disabled(!(recorder.phase == .ready || isRecording))
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
    }

    private var shotCounter: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(recorder.shots.count)")
                .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.25), value: recorder.shots.count)
            Text(recorder.shots.count == 1 ? "arrow" : "arrows")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.75))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.55), in: Capsule())
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .combine)
    }

    private func textButton(_ text: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Color.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityLabel(label)
        .accessibilityValue(text)
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard recorder.canZoom, !isRecording else { return }
                let base = pinchBase ?? recorder.zoom
                pinchBase = base
                recorder.setZoom(base * value.magnification)
            }
            .onEnded { _ in pinchBase = nil }
    }

    // MARK: - Unavailable

    private func unavailable(_ reason: SessionRecorder.Unavailable) -> some View {
        VStack(spacing: 14) {
            HStack {
                RoundIconButton(systemImage: "xmark", label: "Close", overVideo: true, action: onClose)
                Spacer()
            }
            Spacer()
            Image(systemName: reason == .cameraDenied ? "video.slash" : "camera.metering.unknown")
                .font(.system(.largeTitle, weight: .light))
                .foregroundStyle(.white.opacity(0.75))
            Text(reason == .cameraDenied ? "Camera Access Is Off" : "No Camera on This Device")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text(reason == .cameraDenied
                 ? "Allow camera access in Settings to record your session."
                 : Self.noCameraHint)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
            if reason == .cameraDenied {
                PrimaryButton(title: "Open Settings") { Self.openSettings() }
                    .frame(maxWidth: 240)
                    .padding(.top, 8)
            }
            Spacer()
        }
        .padding(20)
    }

    private static var noCameraHint: String {
        #if targetEnvironment(simulator)
        return "The simulator has no camera. Set ARCHERRY_DEMO_VIDEO to a clip in the run scheme to rehearse a session with it."
        #else
        return "Upload a video from your library instead."
        #endif
    }

    // MARK: - Actions

    private func stop() {
        guard isRecording else { return }
        Task {
            if let recording = await recorder.stopRecording() {
                onRecorded(recording)
            } else {
                recordingFailed = true
            }
        }
    }

    /// Marks a landing on the preview for a few seconds.
    private func mark(_ landing: ArrowLanding) {
        guard let point = recorder.previewPoint(for: landing) else { return }
        withAnimation(.easeOut(duration: 0.2)) { landingMark = point }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard landingMark == point else { return }
            withAnimation(.easeOut(duration: 0.4)) { landingMark = nil }
        }
    }

    private func show(toast text: String) {
        withAnimation(.easeOut(duration: 0.2)) { toast = text }
        let shown = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            guard toast == shown else { return }
            withAnimation(.easeOut(duration: 0.25)) { toast = nil }
        }
    }

    private static func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func zoomText(_ zoom: Double) -> String {
        let rounded = (zoom * 10).rounded() / 10
        return rounded == rounded.rounded()
            ? "\(Int(rounded))×"
            : "\(rounded.formatted(.number.precision(.fractionLength(1))))×"
    }
}

/// Hosts the capture source's preview layer and keeps it filling the view.
struct CameraPreviewView: UIViewRepresentable {
    let layer: CALayer

    func makeUIView(context: Context) -> PreviewHostView {
        let view = PreviewHostView()
        view.backgroundColor = .black
        view.hosted = layer
        return view
    }

    func updateUIView(_ view: PreviewHostView, context: Context) {
        view.hosted = layer
    }

    final class PreviewHostView: UIView {
        var hosted: CALayer? {
            didSet {
                guard hosted !== oldValue else { return }
                oldValue?.removeFromSuperlayer()
                if let hosted { layer.addSublayer(hosted) }
                setNeedsLayout()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hosted?.frame = bounds
            CATransaction.commit()
        }
    }
}
