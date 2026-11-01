import ArrowEngine
import Foundation
import Observation

enum ProfileSessionKind: String, Codable, Hashable {
    case recorded
    case uploaded
}

/// A video the archer recorded or selected for analysis.
struct ProfileSession: Identifiable, Codable, Hashable {
    let id: UUID
    let date: Date
    let duration: TimeInterval
    let kind: ProfileSessionKind
    let assetIdentifier: String?
    let fileName: String?
    /// The arrows the tracker followed, once the video has been analysed.
    /// nil for sessions saved before the tracker ran on the phone.
    var shots: [TrackedShot]?
    /// The Python tracker version the engine mirrored when it found them.
    var engineVersion: String?
    /// Where the archer marked the target face, once they have.
    var target: TargetMark? = nil
}

/// Keeps the profile's video history on this device, separated by account.
@Observable
@MainActor
final class ProfileSessionStore {
    private(set) var sessions: [ProfileSession] = []
    private var userID: String?

    func setUser(_ id: String?) {
        guard userID != id else { return }
        userID = id
        sessions = []
        guard let id, let data = try? Data(contentsOf: metadataURL(for: id)),
              let saved = try? JSONDecoder().decode([ProfileSession].self, from: data)
        else { return }
        sessions = saved.sorted { $0.date > $1.date }
    }

    func addUploaded(_ video: VideoItem) throws {
        guard let assetIdentifier = video.assetIdentifier, userID != nil else { return }
        guard !sessions.contains(where: { $0.assetIdentifier == assetIdentifier }) else { return }
        sessions.insert(ProfileSession(
            id: UUID(), date: Date(), duration: video.duration, kind: .uploaded,
            assetIdentifier: assetIdentifier, fileName: nil, shots: nil, engineVersion: nil
        ), at: 0)
        do {
            try save()
        } catch {
            sessions.removeFirst()
            throw error
        }
    }

    /// Records what the tracker found in a library video already in the list.
    func setShots(_ shots: [TrackedShot], forAsset identifier: String) {
        guard let index = sessions.firstIndex(where: { $0.assetIdentifier == identifier }) else { return }
        sessions[index].shots = shots
        sessions[index].engineVersion = ArrowTracker.portOf
        // The face has not moved, but the shots are numbered afresh.
        sessions[index].target?.excluded = []
        try? save()
    }

    /// Keeps where the archer marked the target, or forgets it.
    func setTarget(_ mark: TargetMark?, for id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].target = mark
        try? save()
    }

    func addRecorded(at sourceURL: URL, duration: TimeInterval, shots: [TrackedShot]) async throws {
        guard let id = userID else { return }
        let fileName = "\(UUID().uuidString).mov"
        let destination = directory(for: id).appendingPathComponent(fileName)
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(at: sourceURL, to: destination)
        }.value

        guard userID == id else {
            try? FileManager.default.removeItem(at: destination)
            return
        }
        sessions.insert(ProfileSession(
            id: UUID(), date: Date(), duration: duration, kind: .recorded,
            assetIdentifier: nil, fileName: fileName, shots: shots, engineVersion: ArrowTracker.portOf
        ), at: 0)
        do {
            try save()
        } catch {
            sessions.removeFirst()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// Removes every session saved for an account, recordings included, when
    /// the account is deleted. Library videos stay in Photos.
    func deleteSessions(ofUser id: String) {
        try? FileManager.default.removeItem(at: directory(for: id))
        if userID == id { sessions = [] }
    }

    func recordingURL(for session: ProfileSession) -> URL? {
        guard let userID, let fileName = session.fileName else { return nil }
        let url = directory(for: userID).appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func save() throws {
        guard let userID else { return }
        let url = metadataURL(for: userID)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try JSONEncoder().encode(sessions).write(to: url, options: .atomic)
    }

    private func directory(for id: String) -> URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Archerry/Sessions", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    private func metadataURL(for id: String) -> URL {
        directory(for: id).appendingPathComponent("sessions.json")
    }
}
