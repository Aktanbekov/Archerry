import Foundation

/// Reads and writes sessions as JSON files on disk.
///
/// One file per session, so a corrupt or half-written file costs one trip to the
/// range rather than the whole history. No database: a session is a few kilobytes
/// of numbers, and the video it refers to lives in the photo library.
public struct SessionStore {
    public let directory: URL
    private let fileManager: FileManager

    public init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.fileManager = fileManager
    }

    /// Store in the app's Application Support directory.
    public static func defaultStore(fileManager: FileManager = .default) throws -> SessionStore {
        let base = try fileManager.url(for: .applicationSupportDirectory,
                                       in: .userDomainMask,
                                       appropriateFor: nil,
                                       create: true)
        return SessionStore(directory: base.appendingPathComponent("Sessions", isDirectory: true),
                            fileManager: fileManager)
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private func url(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    public func createDirectoryIfNeeded() throws {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func save(_ session: ShootingSession) throws {
        try createDirectoryIfNeeded()
        let data = try SessionStore.encoder.encode(session)
        // `.atomic` writes to a temporary file and renames it into place, so an
        // interrupted save cannot destroy the session already on disk.
        try data.write(to: url(for: session.id), options: .atomic)
    }

    public func load(id: UUID) throws -> ShootingSession {
        let data = try Data(contentsOf: url(for: id))
        return try SessionStore.decoder.decode(ShootingSession.self, from: data)
    }

    /// Every stored session, newest first. Files that fail to decode are skipped
    /// rather than failing the whole listing.
    public func loadAll() throws -> [ShootingSession] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        let files = try fileManager.contentsOfDirectory(at: directory,
                                                        includingPropertiesForKeys: nil)
        let sessions = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> ShootingSession? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? SessionStore.decoder.decode(ShootingSession.self, from: data)
            }
        return sessions.sorted { $0.startedAt > $1.startedAt }
    }

    public func delete(id: UUID) throws {
        let target = url(for: id)
        if fileManager.fileExists(atPath: target.path) {
            try fileManager.removeItem(at: target)
        }
    }
}
