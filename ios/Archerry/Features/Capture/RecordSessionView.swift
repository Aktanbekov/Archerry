import SwiftUI
import UIKit

/// Recording a session, start to finish: where to put the camera, framing
/// the target, recording while arrows are tracked, then the highlights.
struct RecordSessionView: View {
    var onDone: () -> Void
    @Environment(ProfileSessionStore.self) private var sessionStore

    @State private var step: Step = .setup
    @State private var mount: CameraMount = .tripod
    @State private var recorder = SessionRecorder()
    @State private var showingSettings = false
    @State private var saveError = false
    /// Copying the recording into My Sessions, which reads the temporary
    /// file; it must finish before that file is removed.
    @State private var keeping: Task<Void, Never>?

    private enum Step: Equatable {
        case setup
        case camera
        /// The live tracker fell behind: the file is analysed again first.
        case reanalysing(RecordedSession)
        case highlights(RecordedSession)
    }

    @State private var debugNote: String?
    @State private var debugReport: String?

    var body: some View {
        ZStack {
            switch step {
            case .setup:
                SetupGuideView(
                    mount: $mount,
                    onClose: onDone,
                    onSettings: { showingSettings = true },
                    onContinue: {
                        recorder.onTripod = mount == .tripod
                        withAnimation(.easeInOut(duration: 0.25)) { step = .camera }
                    }
                )
                .transition(.opacity)
            case .camera:
                CameraStageView(
                    recorder: recorder,
                    onClose: onDone,
                    onSettings: { showingSettings = true },
                    onRecorded: { recording in
                        recorder.shutdown()
                        debugNote = recording.trackerNote
                        debugReport = recording.report
                        if recording.needsReanalysis {
                            withAnimation(.easeInOut(duration: 0.25)) { step = .reanalysing(recording.session) }
                        } else {
                            show(recording.session)
                        }
                    }
                )
                .transition(.opacity)
            case .reanalysing(let session):
                AnalyzingView(
                    recording: session.videoURL, date: session.date,
                    onDone: { finish(session) },
                    onAnalysed: { analysed in
                        debugNote = (debugNote.map { $0 + "\n" } ?? "") + "re-analysed from the file"
                        show(analysed)
                    }
                )
                .transition(.opacity)
            case .highlights(let session):
                HighlightsView(session: session, debugNote: debugNote, debugReport: debugReport) {
                    finish(session)
                }
                .transition(.opacity)
            }
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                SettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingSettings = false }
                        }
                    }
            }
        }
        .alert("Could not save recording", isPresented: $saveError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The video could not be added to My Sessions.")
        }
        // A session can run for a whole end or longer; the screen must not
        // lock in the middle of it.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            recorder.shutdown()
        }
    }

    /// Shows the highlights and keeps the recording, with its arrows, in My
    /// Sessions.
    private func show(_ session: RecordedSession) {
        withAnimation(.easeInOut(duration: 0.25)) { step = .highlights(session) }
        keeping = Task {
            do {
                try await sessionStore.addRecorded(
                    at: session.videoURL, duration: session.duration, shots: session.shots
                )
            } catch {
                saveError = true
            }
        }
    }

    /// My Sessions keeps its own copy of the recording, so once that copy
    /// is made the temporary file can go.
    private func finish(_ session: RecordedSession) {
        Task {
            await keeping?.value
            try? FileManager.default.removeItem(at: session.videoURL)
            onDone()
        }
    }
}
