import XCTest
@testable import ArcherryCore

/// Walks the whole manual-first flow the app is built around: record a session,
/// chapter it by audio, tap where each arrow went, and get directions back to them.
final class EndToEndTests: XCTestCase {

    func testFullManualFlowFromRecordingToDirections() throws {
        let intrinsics = Fixtures.intrinsics
        let sampleRate = 48_000.0

        // 1. The phone sits on a stand at the line: lens 1.5 m up, facing north,
        //    tilted 6 degrees down. Three arrows, each a release and a strike.
        let truePose = CameraPose(height: 1.5, heading: .zero, pitch: .degrees(-6))
        let releases = [1.0, 4.0, 7.0]
        var clicks: [(time: Double, amplitude: Float)] = []
        for t in releases {
            clicks.append((time: t, amplitude: 0.5))
            clicks.append((time: t + 0.35, amplitude: 0.4))
        }
        let audio = makeClickTrack(durationSeconds: 10, sampleRate: sampleRate, clicks: clicks)

        // 2. Audio chapters the recording into shots without anyone scrubbing.
        let detector = OnsetDetector()
        let detected = detector.groupIntoShots(detector.detect(samples: audio, sampleRate: sampleRate))
        XCTAssertEqual(detected.count, 3)

        var session = ShootingSession(name: "End to end", kind: .markedOutdoor)
        session.intrinsics = intrinsics
        session.origin = GeoPoint(latitude: 52.0, longitude: 4.5, altitude: 3)
        session.shootingHeading = .zero
        session.targetDistance = 30
        session.arrowProfile = .compound
        session.arrowsInQuiver = 3
        session.populateShots(from: detected)

        // 3. One calibration tap on the base of the target, which is known to be
        //    30 m out. The app's idea of the pitch is half a degree off.
        let believedPose = truePose.applying(pitchBias: .degrees(-0.5))
        let targetFoot = try XCTUnwrap(projectWorldPoint(Vec3(0, 30, 0), pose: truePose, intrinsics: intrinsics))
        let calibration = try RangeCalibration.calibrate(referencePixel: targetFoot,
                                                         knownDistance: 30,
                                                         intrinsics: intrinsics,
                                                         pose: believedPose)
        session.poses["line"] = calibration.correctedPose

        // 4. The archer taps each arrow on the still. Two are in and around the
        //    butt, one sailed over and is lying in the grass at 38 m.
        let truths = [Vec3(-0.4, 28.0, 0), Vec3(0.3, 30.0, 0), Vec3(2.5, 38.0, 0)]
        for (index, truth) in truths.enumerated() {
            let pixel = try XCTUnwrap(projectWorldPoint(truth, pose: truePose, intrinsics: intrinsics))
            XCTAssertTrue(intrinsics.contains(pixel))
            session.shots[index].marks.append(
                ArrowMark(referenceFrameID: "line",
                          referenceFrameTime: session.shots[index].impactTime ?? 0,
                          pixel: pixel)
            )
        }

        session.resolveMarks()

        // 5. Every mark solves to within a few centimetres of where the arrow is.
        for (index, truth) in truths.enumerated() {
            let solved = try XCTUnwrap(session.shots[index].bestPosition)
            XCTAssertEqual(solved.x, truth.x, accuracy: 0.1, "shot \(index + 1) cross-range")
            XCTAssertEqual(solved.y, truth.y, accuracy: 0.2, "shot \(index + 1) downrange")
        }

        // 6. Nothing has been picked up yet.
        XCTAssertEqual(session.outstandingCount, 3)
        XCTAssertEqual(session.retrievalSummary, "0 of 3 retrieved, 3 still out there")

        // 7. Directions send the archer to the nearest arrow first.
        let route = RetrievalGuidance.route(for: session, from: .zero, facing: .zero)
        XCTAssertEqual(route.count, 3)
        XCTAssertEqual(route.map({ $0.shot.index }), [1, 2, 3])
        XCTAssertLessThan(route[0].directions.distance, route[2].directions.distance)
        // A single mark at 30 m is a line to sweep, not a spot to stand on.
        XCTAssertEqual(route[0].directions.pattern, .sweepLine)

        // 8. Ticking arrows off updates the tally.
        session.shots[0].marks[0].isRetrieved = true
        session.shots[1].marks[0].isRetrieved = true
        XCTAssertEqual(session.retrievalSummary, "2 of 3 retrieved, 1 still out there")
        XCTAssertEqual(RetrievalGuidance.route(for: session, from: .zero, facing: .zero).count, 1)

        // 9. The whole thing survives a save and reload.
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("archerry-e2e-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(directory: directory)
        try store.save(session)
        let restored = try store.load(id: session.id)
        XCTAssertEqual(restored.retrievalSummary, session.retrievalSummary)
        XCTAssertEqual(restored.shots[2].bestPosition, session.shots[2].bestPosition)
    }

    /// Prints the accuracy a realistic setup actually achieves, so the numbers can
    /// be sanity-checked against a tape measure at a real range. Not an assertion
    /// so much as a table worth reading before trusting any of this outdoors.
    func testPrintAccuracyTableForARealisticSetup() throws {
        let intrinsics = Fixtures.intrinsics
        let solver = GroundPlaneSolver()

        func pad(_ text: String, _ width: Int) -> String {
            text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
        }
        func metres(_ value: Double, _ places: Int) -> String {
            String(format: "%.\(places)f m", value)
        }

        print("")
        print("Ground-plane accuracy, 1080p / 60 deg vFOV, 1-sigma")
        print(pad("height", 9) + pad("distance", 11) + pad("downrange", 12)
              + pad("crossrange", 12) + pad("verdict", 12))

        for height in [1.5, 3.0] {
            for distance in [10.0, 20.0, 30.0, 50.0, 70.0] {
                let pitch = Angle(radians: -atan2(height, distance))
                let pose = CameraPose(height: height, heading: .zero, pitch: pitch)
                let truth = Vec3(0, distance, 0)
                guard let pixel = projectWorldPoint(truth, pose: pose, intrinsics: intrinsics),
                      let solution = solver.solve(pixel: pixel, intrinsics: intrinsics, pose: pose) else {
                    continue
                }
                print(pad(metres(height, 1), 9)
                      + pad(metres(distance, 0), 11)
                      + pad(metres(solution.uncertainty.semiMajor, 2), 12)
                      + pad(metres(solution.uncertainty.semiMinor, 2), 12)
                      + pad(solution.isReliable ? "ok" : "needs 2nd", 12))
            }
        }
        print("")

        // The table is for reading, but assert the shape of it so a regression in
        // the error model does not slip past unnoticed.
        let pose = CameraPose(height: 1.5, heading: .zero, pitch: .degrees(-6))
        let pixel = try XCTUnwrap(projectWorldPoint(Vec3(0, 30, 0), pose: pose, intrinsics: intrinsics))
        let solution = try XCTUnwrap(solver.solve(pixel: pixel, intrinsics: intrinsics, pose: pose))
        XCTAssertGreaterThan(solution.uncertainty.semiMajor, solution.uncertainty.semiMinor * 10)
    }
}
