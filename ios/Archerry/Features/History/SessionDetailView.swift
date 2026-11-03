import ArrowEngine
import SwiftUI

/// One session: its highlights, where its arrows grouped on the face once
/// the target is marked, and what to change for the next end.
struct SessionDetailView: View {
    let sessionID: UUID

    @Environment(ProfileSessionStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("bowStyle") private var bowStyle = BowStyle.recurve.rawValue
    @State private var isReplaying = false
    @State private var isMarking = false
    @State private var deleting: ProfileSession?

    private var session: ProfileSession? { store.sessions.first { $0.id == sessionID } }

    var body: some View {
        Group {
            if let session {
                content(session)
            } else {
                ContentUnavailableView("Session Deleted", systemImage: "trash")
            }
        }
        .navigationTitle(session.map { $0.date.formatted(.dateTime.month(.abbreviated).day().hour().minute()) } ?? "")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func content(_ session: ProfileSession) -> some View {
        let recordingURL = store.recordingURL(for: session)
        let shots = session.shots ?? []
        return List {
            Section {
                replayButton(session, recordingURL: recordingURL)
                    .listRowInsets(EdgeInsets())
            }

            if session.shots == nil {
                Section {
                    Text("This video was not analysed, so there are no arrows to show.")
                        .foregroundStyle(.secondary)
                }
            } else if shots.isEmpty {
                Section {
                    Text("No arrows were seen in this video.")
                        .foregroundStyle(.secondary)
                }
            } else if let target = session.target {
                groupSections(SessionGroup(shots: shots, mark: target), target: target, shots: shots)
            } else {
                Section {
                    LabeledContent("Arrows", value: "\(shots.count)")
                    LabeledContent("Landings seen", value: "\(shots.filter(\.landingSeen).count) of \(shots.count)")
                } footer: {
                    Text("Mark the target to see the group size and which way to correct.")
                }
            }

            if !shots.isEmpty {
                Section {
                    Button(session.target == nil ? "Mark Target" : "Adjust Target") { isMarking = true }
                }
            }

            Section {
                Button("Delete Session", role: .destructive) { deleting = session }
            }
        }
        .listStyle(.insetGrouped)
        .sheet(isPresented: $isReplaying) {
            SessionReplay(session: session, recordingURL: recordingURL)
        }
        .sheet(isPresented: $isMarking) {
            TargetMarkView(session: session, shots: shots, recordingURL: recordingURL) { mark in
                store.setTarget(mark, for: session.id)
            }
        }
        .deleteSessionDialog($deleting) { doomed in
            dismiss()
            store.delete(doomed)
        }
    }

    private func replayButton(_ session: ProfileSession, recordingURL: URL?) -> some View {
        Button {
            isReplaying = true
        } label: {
            SessionThumbnail(session: session, recordingURL: recordingURL)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    Image(systemName: "play.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(Format.clock(session.duration))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.65), in: Capsule())
                        .padding(10)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(session.shots == nil ? "Play video" : "Play highlights")
        .accessibilityValue(Format.clock(session.duration))
    }

    @ViewBuilder
    private func groupSections(_ group: SessionGroup, target: TargetMark, shots: [TrackedShot]) -> some View {
        Section {
            GroupPlotView(group: group, faceSizeCM: target.faceSizeCM)
                .padding(.vertical, 8)
        } header: {
            Text(Format.faceSize(target.faceSizeCM))
        } footer: {
            GroupPlotLegend()
        }

        Section("Group") {
            LabeledContent {
                Text(group.groupSize.map { Format.distance($0) } ?? "None")
            } label: {
                Text("Group size")
                Text("Widest spread of \(Format.hits(group.hits.count))")
            }
            LabeledContent("Offset", value: Format.groupOffset(group))
            if let correction = Format.correction(group, bowStyle: bowStyle) {
                Label {
                    Text(correction)
                } icon: {
                    Image(systemName: Self.symbol(for: group, correction: Format.correction(forBowStyle: bowStyle)))
                        .foregroundStyle(Palette.accent)
                }
            }
        }

        Section("Arrows") {
            LabeledContent("Misses", value: "\(group.misses) of \(group.arrows.count)")
            LabeledContent("Landings seen",
                           value: "\(group.arrows.filter(\.landingSeen).count) of \(group.arrows.count)")
            let leftOut = shots.count - group.arrows.count
            if leftOut > 0 {
                LabeledContent("Left out", value: "\(leftOut)")
            }
        }
    }

    /// An arrow pointing the way to correct: the way the sight moves, or
    /// the way to aim.
    static func symbol(for group: SessionGroup, correction: SessionGroup.Correction) -> String {
        var vertical = group.vertical.map { $0 == .up ? "up" : "down" }
        var horizontal = group.horizontal.map { $0 == .right ? "right" : "left" }
        if correction == .aim {
            vertical = vertical.map { $0 == "up" ? "down" : "up" }
            horizontal = horizontal.map { $0 == "right" ? "left" : "right" }
        }
        let name = [vertical, horizontal].compactMap { $0 }.joined(separator: ".")
        return name.isEmpty ? "checkmark.circle" : "arrow.\(name)"
    }
}
