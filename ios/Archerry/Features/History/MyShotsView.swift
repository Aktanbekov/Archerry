import ArrowEngine
import SwiftUI

/// Every session recorded or uploaded, newest first. A session opens on its
/// highlights, where its arrows grouped, and the target mark.
struct MyShotsView: View {
    @Environment(ProfileSessionStore.self) private var store
    @State private var path: [UUID] = []
    @State private var deleting: ProfileSession?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.sessions.isEmpty {
                    ContentUnavailableView {
                        Label("No Sessions Yet", systemImage: "target")
                    } description: {
                        Text("Record a session or upload a video of your shooting. Each one is kept here with its arrows and group size.")
                    }
                } else {
                    List {
                        ForEach(store.sessions) { session in
                            NavigationLink(value: session.id) {
                                SessionRow(session: session, recordingURL: store.recordingURL(for: session))
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                // Not a destructive role: that removes the row
                                // before the archer has confirmed.
                                Button {
                                    deleting = session
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("My Shots")
            .navigationDestination(for: UUID.self) { id in
                SessionDetailView(sessionID: id)
            }
            .deleteSessionDialog($deleting) { store.delete($0) }
        }
    }
}

/// A session in the list: a still from its video, when and how it was
/// added, its arrows, and its group size once the target is marked.
struct SessionRow: View {
    let session: ProfileSession
    let recordingURL: URL?

    @ScaledMetric(relativeTo: .body) private var thumbnailHeight: CGFloat = 54

    var body: some View {
        HStack(spacing: 12) {
            SessionThumbnail(session: session, recordingURL: recordingURL,
                             maximumSize: CGSize(width: 240, height: 180))
                .frame(width: thumbnailHeight * 4 / 3, height: thumbnailHeight)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(session.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let group = groupText {
                    Text(group)
                        .font(.subheadline)
                } else if let status {
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        guard let shots = session.shots else { return session.kind.title }
        return "\(session.kind.title) · \(Format.arrows(shots.count))"
    }

    private var groupText: String? {
        guard let shots = session.shots, !shots.isEmpty, let target = session.target else { return nil }
        let group = SessionGroup(shots: shots, mark: target)
        guard let size = group.groupSize else {
            return group.hits.isEmpty ? "No hits on the face" : "One hit on the face"
        }
        return "Group \(Format.distance(size))"
    }

    private var status: String? {
        guard let shots = session.shots else { return "Not analysed" }
        return shots.isEmpty ? "No arrows seen" : "Mark target"
    }
}

extension View {
    /// Asks before deleting a session, and says what happens to its video.
    func deleteSessionDialog(_ session: Binding<ProfileSession?>,
                             perform delete: @escaping (ProfileSession) -> Void) -> some View {
        confirmationDialog(
            "Delete this session?",
            isPresented: Binding(get: { session.wrappedValue != nil },
                                 set: { if !$0 { session.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: session.wrappedValue
        ) { target in
            Button("Delete Session", role: .destructive) { delete(target) }
        } message: { target in
            Text(target.kind == .recorded
                 ? "Its arrows, target mark and recording are deleted from this iPhone."
                 : "Its arrows and target mark are deleted. The video stays in your photo library.")
        }
    }
}

/// Range selector used on both History and Insights.
struct RangeMenu: View {
    @Binding var range: DateRange

    var body: some View {
        Menu {
            Picker("Range", selection: $range) {
                ForEach(DateRange.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(range.rawValue)
                Image(systemName: "chevron.down")
                    .imageScale(.small)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Palette.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Palette.surfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.stroke, lineWidth: 1))
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        ContentUnavailableView(title, systemImage: icon, description: Text(message))
    }
}

#Preview {
    MyShotsView().environment(ProfileSessionStore())
}
