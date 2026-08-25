import XCTest
@testable import ArcherryCore

final class AudioTests: XCTestCase {

    private let sampleRate = 48_000.0

    func testClicksAreFoundAtTheRightTimes() {
        let samples = makeClickTrack(durationSeconds: 3.0,
                                     sampleRate: sampleRate,
                                     clicks: [(time: 0.5, amplitude: 0.5),
                                              (time: 1.2, amplitude: 0.5),
                                              (time: 2.0, amplitude: 0.5)])

        let events = OnsetDetector().detect(samples: samples, sampleRate: sampleRate)

        XCTAssertEqual(events.count, 3, "expected one event per click, got \(events.map(\.time))")
        guard events.count == 3 else { return }
        XCTAssertEqual(events[0].time, 0.5, accuracy: 0.01)
        XCTAssertEqual(events[1].time, 1.2, accuracy: 0.01)
        XCTAssertEqual(events[2].time, 2.0, accuracy: 0.01)
        // Each click should stand far clear of the noise floor.
        for event in events {
            XCTAssertGreaterThan(event.strength, 100)
        }
    }

    func testQuietRecordingProducesNoEvents() {
        let samples = makeClickTrack(durationSeconds: 2.0,
                                     sampleRate: sampleRate,
                                     clicks: [])
        let events = OnsetDetector().detect(samples: samples, sampleRate: sampleRate)
        XCTAssertTrue(events.isEmpty, "steady noise should not look like a shot: \(events)")
    }

    func testRefractoryWindowCollapsesAnEchoIntoOneEvent() {
        // Two clicks 20 ms apart, well inside the 150 ms refractory window. The
        // louder one wins, so a quiet precursor cannot mask the real transient.
        let samples = makeClickTrack(durationSeconds: 2.0,
                                     sampleRate: sampleRate,
                                     clicks: [(time: 0.5, amplitude: 0.3),
                                              (time: 0.52, amplitude: 0.6)])

        let events = OnsetDetector().detect(samples: samples, sampleRate: sampleRate)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.time ?? 0, 0.52, accuracy: 0.01)
    }

    func testEmptyInputIsHandled() {
        XCTAssertTrue(OnsetDetector().detect(samples: [], sampleRate: sampleRate).isEmpty)
        XCTAssertTrue(OnsetDetector().detect(samples: [0, 0, 0], sampleRate: 0).isEmpty)
    }

    func testReleaseAndStrikePairIntoOneShot() {
        // Six arrows, each a release followed by its strike about 400 ms later.
        let releaseTimes = [0.5, 3.0, 5.5, 8.0, 10.5, 13.0]
        var clicks: [(time: Double, amplitude: Float)] = []
        for t in releaseTimes {
            clicks.append((time: t, amplitude: 0.5))
            clicks.append((time: t + 0.4, amplitude: 0.4))
        }

        let samples = makeClickTrack(durationSeconds: 15.0, sampleRate: sampleRate, clicks: clicks)
        let detector = OnsetDetector()
        let events = detector.detect(samples: samples, sampleRate: sampleRate)
        XCTAssertEqual(events.count, 12)

        let shots = detector.groupIntoShots(events)
        XCTAssertEqual(shots.count, 6, "six arrows, not twelve")
        for (index, shot) in shots.enumerated() {
            XCTAssertEqual(shot.releaseTime, releaseTimes[index], accuracy: 0.01)
            XCTAssertEqual(shot.flightTime ?? 0, 0.4, accuracy: 0.02)
        }
    }

    func testUnpairedReleaseStillCountsAsAShot() {
        let detector = OnsetDetector()
        let events = [
            ShotEvent(time: 1.0, strength: 200),
            ShotEvent(time: 5.0, strength: 200)
        ]
        // Four seconds apart is far longer than any arrow's flight, so these are
        // two separate shots whose strikes were never heard.
        let shots = detector.groupIntoShots(events, maximumFlightTime: 1.2)
        XCTAssertEqual(shots.count, 2)
        XCTAssertNil(shots[0].impactTime)
        XCTAssertNil(shots[0].flightTime)
    }

    func testFlightTimeGivesARoughDistance() {
        let shot = DetectedShot(releaseTime: 0, impactTime: 0.62, strength: 300)
        let distance = shot.estimatedDistance(profile: .compound)
        XCTAssertNotNil(distance)
        // 91 m/s for 0.62 s, less drag and less the sound's own travel time back.
        XCTAssertEqual(distance ?? 0, 40.9, accuracy: 1.5)
    }

    func testDistanceIsNilWithoutAStrike() {
        let shot = DetectedShot(releaseTime: 0, impactTime: nil, strength: 300)
        XCTAssertNil(shot.estimatedDistance(profile: .compound))
    }
}
