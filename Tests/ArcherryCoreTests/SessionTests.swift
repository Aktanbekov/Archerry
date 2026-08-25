import XCTest
@testable import ArcherryCore

final class SessionTests: XCTestCase {

    private func makeSession() -> ShootingSession {
        var session = ShootingSession(name: "Tuesday evening", kind: .markedOutdoor)
        session.intrinsics = Fixtures.intrinsics
        session.poses = ["line": Fixtures.pose]
        session.shootingHeading = .zero
        session.targetDistance = 30
        session.arrowProfile = .compound
        return session
    }

    func testShotsAreNumberedFromOne() {
        var session = makeSession()
        session.addShot(releaseTime: 1.0)
        session.addShot(releaseTime: 4.0)
        XCTAssertEqual(session.shots.map(\.index), [1, 2])
    }

    func testAudioDetectionsBecomeNumberedShots() {
        var session = makeSession()
        session.populateShots(from: [
            DetectedShot(releaseTime: 0.5, impactTime: 0.9, strength: 200),
            DetectedShot(releaseTime: 3.0, impactTime: nil, strength: 180)
        ])

        XCTAssertEqual(session.shots.count, 2)
        XCTAssertEqual(session.shots[0].index, 1)
        XCTAssertEqual(session.shots[0].flightTime ?? 0, 0.4, accuracy: 1e-9)
        XCTAssertNil(session.shots[1].flightTime)
    }

    func testMarksAreSolvedAgainstTheirOwnFramePose() throws {
        var session = makeSession()
        let truth = Vec3(1, 28, 0)
        let pixel = try XCTUnwrap(projectWorldPoint(truth, pose: Fixtures.pose,
                                                    intrinsics: Fixtures.intrinsics))

        session.addShot(releaseTime: 1.0)
        session.shots[0].marks.append(
            ArrowMark(referenceFrameID: "line", referenceFrameTime: 1.4, pixel: pixel)
        )

        session.resolveMarks()

        let solved = try XCTUnwrap(session.shots[0].marks[0].solvedPosition)
        XCTAssertEqual(solved.x, truth.x, accuracy: 0.02)
        XCTAssertEqual(solved.y, truth.y, accuracy: 0.02)
        XCTAssertNotNil(session.shots[0].marks[0].uncertainty)
    }

    func testResolvingIsRepeatableAfterRecalibration() throws {
        var session = makeSession()
        let truePose = Fixtures.pose
        let truth = Vec3(0, 30, 0)
        let pixel = try XCTUnwrap(projectWorldPoint(truth, pose: truePose, intrinsics: Fixtures.intrinsics))

        // The session starts out with a pose that is half a degree off.
        session.poses = ["line": truePose.applying(pitchBias: .degrees(-0.5))]
        session.addShot()
        session.shots[0].marks.append(
            ArrowMark(referenceFrameID: "line", referenceFrameTime: 1.0, pixel: pixel)
        )
        session.resolveMarks()
        let before = try XCTUnwrap(session.shots[0].marks[0].solvedPosition)
        XCTAssertGreaterThan(abs(before.y - 30), 2.0)

        // Calibrating and re-resolving fixes every existing mark, with no
        // re-tapping by the archer.
        let calibration = try RangeCalibration.calibrate(referencePixel: pixel,
                                                         knownDistance: 30,
                                                         intrinsics: Fixtures.intrinsics,
                                                         pose: session.poses["line"]!)
        session.poses["line"] = calibration.correctedPose
        session.resolveMarks()

        let after = try XCTUnwrap(session.shots[0].marks[0].solvedPosition)
        XCTAssertEqual(after.y, 30, accuracy: 0.05)
    }

    func testMarksWithoutAPoseAreLeftAlone() {
        var session = makeSession()
        session.addShot()
        session.shots[0].marks.append(
            ArrowMark(referenceFrameID: "unknown-frame", referenceFrameTime: 1.0,
                      pixel: PixelPoint(x: 960, y: 800))
        )
        session.resolveMarks()
        XCTAssertNil(session.shots[0].marks[0].solvedPosition)
    }

    func testSkyMarksAreClearedRatherThanGuessed() {
        var session = makeSession()
        session.addShot()
        session.shots[0].marks.append(
            ArrowMark(referenceFrameID: "line", referenceFrameTime: 1.0,
                      pixel: PixelPoint(x: 960, y: 20),
                      solvedPosition: Vec3(0, 999, 0), isReliable: true)
        )
        session.resolveMarks()
        XCTAssertNil(session.shots[0].marks[0].solvedPosition)
        XCTAssertFalse(session.shots[0].marks[0].isReliable)
    }

    func testTwoMarksFromDifferentPositionsAreCrossed() throws {
        var session = makeSession()
        let truth = Vec3(0, 40, 0)
        let poseA = CameraPose(position: Vec3(0, 0, 1.5), heading: .zero, pitch: .degrees(-6))
        let poseB = CameraPose(position: Vec3(12, 0, 1.5), heading: .degrees(-16.7), pitch: .degrees(-6))
        session.poses = ["a": poseA, "b": poseB]

        let pixelA = try XCTUnwrap(projectWorldPoint(truth, pose: poseA, intrinsics: Fixtures.intrinsics))
        let pixelB = try XCTUnwrap(projectWorldPoint(truth, pose: poseB, intrinsics: Fixtures.intrinsics))

        session.addShot()
        session.shots[0].marks.append(ArrowMark(referenceFrameID: "a", referenceFrameTime: 1.0, pixel: pixelA))
        session.shots[0].marks.append(ArrowMark(referenceFrameID: "b", referenceFrameTime: 9.0, pixel: pixelB))

        session.resolveMarks()

        let fixed = try XCTUnwrap(session.shots[0].triangulatedPosition)
        XCTAssertEqual(fixed.distance(to: truth), 0, accuracy: 0.3)
        // The crossed fix takes precedence over either single-frame solve.
        let best = try XCTUnwrap(session.shots[0].bestPosition)
        XCTAssertEqual(best.distance(to: fixed), 0, accuracy: 1e-12)
    }

    // MARK: - Retrieval tally

    func testUnmarkedShotsCountAsOutstanding() {
        var session = makeSession()
        session.addShot()
        session.addShot()
        session.shots[0].marks.append(
            ArrowMark(referenceFrameID: "line", referenceFrameTime: 1.0,
                      pixel: PixelPoint(x: 900, y: 700), isRetrieved: true)
        )

        XCTAssertEqual(session.retrievedCount, 1)
        XCTAssertEqual(session.outstandingCount, 1)
        XCTAssertEqual(session.retrievalSummary, "1 of 2 retrieved, 1 still out there")
    }

    func testSummaryWhenEverythingIsBackInTheQuiver() {
        var session = makeSession()
        session.addShot()
        session.shots[0].marks.append(
            ArrowMark(referenceFrameID: "line", referenceFrameTime: 1.0,
                      pixel: PixelPoint(x: 900, y: 700), isRetrieved: true)
        )
        XCTAssertEqual(session.retrievalSummary, "Arrow retrieved")
        XCTAssertTrue(session.outstandingShots.isEmpty)
    }

    func testSummaryForAnEmptySession() {
        XCTAssertEqual(makeSession().retrievalSummary, "No shots recorded")
    }

    // MARK: - Persistence

    func testSessionSurvivesAJSONRoundTrip() throws {
        var session = makeSession()
        session.origin = GeoPoint(latitude: 52.1, longitude: 4.3, altitude: 5)
        session.addShot(releaseTime: 2.0, impactTime: 2.4)
        session.shots[0].marks.append(
            ArrowMark(referenceFrameID: "line", referenceFrameTime: 2.4,
                      pixel: PixelPoint(x: 800, y: 650), note: "past the target")
        )
        session.resolveMarks()

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let data = try encoder.encode(session)
        let restored = try decoder.decode(ShootingSession.self, from: data)

        XCTAssertEqual(restored.id, session.id)
        XCTAssertEqual(restored.shots.count, 1)
        XCTAssertEqual(restored.shots[0].marks[0].note, "past the target")
        XCTAssertEqual(restored.shots[0].marks[0].solvedPosition, session.shots[0].marks[0].solvedPosition)
        XCTAssertEqual(restored.shootingHeading, session.shootingHeading)
    }

    func testStoreSavesLoadsAndDeletes() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("archerry-tests-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        var first = makeSession()
        first.addShot(releaseTime: 1.0)
        var second = ShootingSession(name: "Sunday")
        second.startedAt = first.startedAt.addingTimeInterval(-3600)

        try store.save(first)
        try store.save(second)

        let loaded = try store.load(id: first.id)
        XCTAssertEqual(loaded.name, "Tuesday evening")
        XCTAssertEqual(loaded.shots.count, 1)

        // Newest first.
        let all = try store.loadAll()
        XCTAssertEqual(all.map(\.id), [first.id, second.id])

        try store.delete(id: first.id)
        let remaining = try store.loadAll()
        XCTAssertEqual(remaining.count, 1)
    }

    func testLoadingFromAMissingDirectoryIsEmptyNotAnError() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("archerry-missing-\(UUID().uuidString)", isDirectory: true)
        let sessions = try SessionStore(directory: directory).loadAll()
        XCTAssertTrue(sessions.isEmpty)
    }
}
