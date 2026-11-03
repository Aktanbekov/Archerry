import ArrowEngine
import XCTest

final class SessionInsightsTests: XCTestCase {
    /// A 40 cm face filling a square picture: 40 cm per picture height.
    private let face = TargetMark(centerX: 0.5, centerY: 0.5, radius: 0.5, aspect: 1, faceSizeCM: 40)
    private let day: TimeInterval = 86_400
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    /// Shots landing at centimetres (x right, y up) from the centre of
    /// `face`, `gap` seconds apart.
    private func shots(_ points: [(Double, Double)], gap: Double = 20) -> [TrackedShot] {
        points.enumerated().map { index, point in
            let time = Double(index) * gap
            return TrackedShot(number: index + 1, startTime: time, lastSeenTime: time + 0.3, impactTime: time + 0.4,
                               landingX: 0.5 + point.0 / 40, landingY: 0.5 - point.1 / 40,
                               landingSeen: index.isMultiple(of: 2), weakAcquisition: false, path: [])
        }
    }

    private func session(_ points: [(Double, Double)], daysAgo: Double = 0, gap: Double = 20,
                         mark: TargetMark? = nil) -> SessionInsights.Session {
        SessionInsights.Session(date: start.addingTimeInterval(-daysAgo * day), shots: shots(points, gap: gap),
                                mark: mark ?? face)
    }

    /// Six arrows on a ring of `radius` around (cx, cy).
    private func ring(_ cx: Double, _ cy: Double, radius: Double, count: Int = 6) -> [(Double, Double)] {
        (0..<count).map { index in
            let angle = Double(index) / Double(count) * 2 * .pi
            return (cx + radius * cos(angle), cy + radius * sin(angle))
        }
    }

    func testNoMarkedSessionsSaysNothingButVolume() {
        let unmarked = SessionInsights.Session(date: start, shots: shots(ring(0, 0, radius: 2)), mark: nil)
        let insights = SessionInsights(sessions: [unmarked], now: start)
        XCTAssertFalse(insights.hasMarkedSessions)
        XCTAssertNil(insights.placement.value)
        XCTAssertNil(insights.score.value)
        XCTAssertEqual(insights.volume.basis, .init(arrows: 6, sessions: 1))
    }

    func testRingValues() {
        XCTAssertEqual(SessionInsights.ringValue(distance: 0, faceRadius: 20), 10)
        XCTAssertEqual(SessionInsights.ringValue(distance: 2, faceRadius: 20), 10, "on the line takes the higher ring")
        XCTAssertEqual(SessionInsights.ringValue(distance: 2.1, faceRadius: 20), 9)
        XCTAssertEqual(SessionInsights.ringValue(distance: 19.9, faceRadius: 20), 1)
        XCTAssertEqual(SessionInsights.ringValue(distance: 20, faceRadius: 20), 1)
        XCTAssertEqual(SessionInsights.ringValue(distance: 20.1, faceRadius: 20), 0)
    }

    func testEstimatedScoreCountsMissesAsZero() {
        // Five arrows in the 10 (within 2 cm), one beyond the 20 cm face.
        let points = [(0.0, 0.0), (1, 0), (0, 1), (-1, 0), (0, -1), (25, 0)]
        let insights = SessionInsights(sessions: [session(points)], now: start)
        XCTAssertEqual(insights.score.value!.average, 50.0 / 6, accuracy: 1e-9)
        XCTAssertEqual(insights.score.basis, .init(arrows: 6, sessions: 1))
    }

    func testScoreNeedsSixArrows() {
        let insights = SessionInsights(sessions: [session([(0, 0), (1, 1)])], now: start)
        guard case .notEnough(let shortfall) = insights.score else { return XCTFail("expected not enough") }
        XCTAssertEqual(shortfall, .init(have: 2, need: 6, unit: .arrows))
    }

    func testPlacementCallsAClearOffsetAndIgnoresMisses() {
        // Tight group 6 cm low and 4 cm left, plus a miss far up and right.
        let points = ring(-4, -6, radius: 1.5) + [(30, 30)]
        let insights = SessionInsights(sessions: [session(points)], now: start)
        let placement = insights.placement.value!
        XCTAssertEqual(placement.x, -4, accuracy: 1e-9)
        XCTAssertEqual(placement.y, -6, accuracy: 1e-9)
        XCTAssertEqual(placement.vertical, .down)
        XCTAssertEqual(placement.horizontal, .left)
        XCTAssertEqual(insights.placement.basis, .init(arrows: 6, sessions: 1))
    }

    func testPlacementLeavesANoisyOffsetAlone() {
        // A wide group whose centre is 2 cm right: past the 1 cm dead zone
        // but well inside two standard errors.
        let points = ring(2, 0, radius: 12)
        let placement = SessionInsights(sessions: [session(points)], now: start).placement.value!
        XCTAssertNil(placement.horizontal)
        XCTAssertNil(placement.vertical)
    }

    func testPlacementUsesOnlyTheLatestFaceSize() {
        let big = TargetMark(centerX: 0.5, centerY: 0.5, radius: 0.5, aspect: 1, faceSizeCM: 122)
        // On the 122 cm face these land far right; the latest, 40 cm, sessions are centred low.
        let older = session(ring(0.2, 0, radius: 0.02), daysAgo: 3, mark: big)
        let latest = session(ring(0, -5, radius: 1), daysAgo: 0)
        let placement = SessionInsights(sessions: [older, latest], now: start).placement.value!
        XCTAssertEqual(placement.faceSizeCM, 40)
        XCTAssertNil(placement.horizontal)
        XCTAssertEqual(placement.vertical, .down)
    }

    func testGroupTrendNeedsThreeSessionsWithThreeHits() {
        let sessions = [session(ring(0, 0, radius: 2), daysAgo: 1), session(ring(0, 0, radius: 2), daysAgo: 0),
                        session([(0, 0), (1, 1)], daysAgo: 2)]
        guard case .notEnough(let shortfall) = SessionInsights(sessions: sessions, now: start).groupTrend else {
            return XCTFail("expected not enough")
        }
        XCTAssertEqual(shortfall, .init(have: 2, need: 3, unit: .sessions(perSession: 3)))
    }

    func testGroupTrendFindsTighterGroupsOldestFirst() {
        let sessions = [4.0, 3.0, 2.0].enumerated().map { index, radius in
            session(ring(0, 0, radius: radius), daysAgo: Double(2 - index))
        }
        let trend = SessionInsights(sessions: sessions, now: start).groupTrend.value!
        XCTAssertEqual(trend.points.map(\.meanRadius), [4, 3, 2].map { $0 }, accuracy: 1e-9)
        XCTAssertEqual(trend.points[0].widestSpread, 8, accuracy: 1e-9)
        XCTAssertEqual(trend.change, -2.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(trend.trend, .tighter)
    }

    func testGroupTrendCallsSmallChangesSteady() {
        let sessions = [3.0, 3.1, 2.9, 3.0].enumerated().map { index, radius in
            session(ring(0, 0, radius: radius), daysAgo: Double(3 - index))
        }
        XCTAssertEqual(SessionInsights(sessions: sessions, now: start).groupTrend.value!.trend, .steady)
    }

    func testShapeSeesAWideGroupAboutEachSessionsOwnCentre() {
        // Each session is wide (±4 across, ±1 up); the sessions themselves
        // sit far apart vertically, which must not count as tall.
        let wide: [(Double, Double)] = [(-4, 1), (4, -1), (-4, -1), (4, 1), (0, 0), (-2, 0)]
        let sessions = [-6.0, 0, 6].enumerated().map { index, offset in
            session(wide.map { ($0.0, $0.1 + offset) }, daysAgo: Double(index))
        }
        let shape = SessionInsights(sessions: sessions, now: start).shape.value!
        XCTAssertEqual(shape.shape, .wide)
        XCTAssertGreaterThan(shape.across, shape.upDown * 2)
    }

    func testShapeNeedsFifteenHits() {
        let insights = SessionInsights(sessions: [session(ring(0, 0, radius: 2, count: 10))], now: start)
        guard case .notEnough(let shortfall) = insights.shape else { return XCTFail("expected not enough") }
        XCTAssertEqual(shortfall, .init(have: 10, need: 15, unit: .groupedArrows(perSession: 3)))
    }

    func testFadeComparesHalves() {
        let early = ring(0, 0, radius: 2), late = ring(0, 0, radius: 4)
        let fade = SessionInsights(sessions: [session(early + late)], now: start).fade.value!
        XCTAssertEqual(fade.ratio, 2, accuracy: 1e-9)
        XCTAssertEqual(fade.trend, .wider)
    }

    func testFadeNeedsTwelveArrowsInOneSession() {
        let sessions = [session(ring(0, 0, radius: 2, count: 8)), session(ring(0, 0, radius: 2, count: 10), daysAgo: 1)]
        guard case .notEnough(let shortfall) = SessionInsights(sessions: sessions, now: start).fade else {
            return XCTFail("expected not enough")
        }
        XCTAssertEqual(shortfall, .init(have: 10, need: 12, unit: .arrowsInOneSession))
    }

    func testTempoSkipsBreaksBetweenEnds() {
        // Two ends of six arrows 20 s apart, with a three-minute break.
        var shots = self.shots(ring(0, 0, radius: 2, count: 12), gap: 20)
        for index in 6..<12 { shots[index].startTime += 180 }
        let insights = SessionInsights(sessions: [.init(date: start, shots: shots, mark: face)], now: start)
        let tempo = insights.tempo.value!
        XCTAssertEqual(tempo.median, 20, accuracy: 1e-9)
        XCTAssertTrue(tempo.isSteady)
        XCTAssertNil(tempo.quickArrowRatio, "too few gaps to compare")
        XCTAssertEqual(insights.tempo.basis, .init(arrows: 12, sessions: 1))
    }

    func testTempoLinksQuickArrowsToWiderLandings() {
        // Alternate 10 s and 30 s gaps; arrows after the quick ones land wide.
        var points: [(Double, Double)] = []
        var times: [Double] = []
        var time = 0.0
        for index in 0..<25 {
            let quick = index.isMultiple(of: 2)
            let angle = Double(index) * 2.4
            let radius = quick ? 6.0 : 2.0
            points.append((radius * cos(angle), radius * sin(angle)))
            times.append(time)
            time += index.isMultiple(of: 2) ? 30 : 10
        }
        // Twelve 30 s and twelve 10 s gaps: the median is 20 s. The gap
        // before an even index is 10 s, and those arrows land wide.
        var shots = self.shots(points)
        for index in shots.indices { shots[index].startTime = times[index] }
        let tempo = SessionInsights(sessions: [.init(date: start, shots: shots, mark: face)], now: start).tempo.value!
        XCTAssertEqual(tempo.median, 20, accuracy: 1e-9)
        XCTAssertFalse(tempo.isSteady)
        XCTAssertGreaterThan(tempo.quickArrowRatio!, 1.5)
    }

    func testFliersCountFarArrows() {
        // Ten arrows 1 cm out and two 10 cm out: mean radius 2.5 cm.
        let points = ring(0, 0, radius: 1, count: 10) + [(10, 0), (-10, 0)]
        let fliers = SessionInsights(sessions: [session(points)], now: start).fliers.value!
        XCTAssertEqual(fliers.count, 2)
        XCTAssertEqual(fliers.arrows, 12)
        XCTAssertEqual(fliers.sessions.map(\.fliers), [2])
        XCTAssertTrue(fliers.aboveChance)
        XCTAssertEqual(SessionInsights.chanceFlierRate, 0.0432, accuracy: 0.0001)
    }

    func testOneFlierInTwelveIsChance() {
        let points = ring(0, 0, radius: 1, count: 11) + [(10, 0)]
        let fliers = SessionInsights(sessions: [session(points)], now: start).fliers.value!
        XCTAssertEqual(fliers.count, 1)
        XCTAssertFalse(fliers.aboveChance)
    }

    func testVolumeBucketsByWeekAndCountsUnmarkedSessions() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        // Wednesday 1 October 2025, noon UTC.
        let now = Date(timeIntervalSince1970: 1_759_320_000)
        let sessions = [
            SessionInsights.Session(date: now.addingTimeInterval(-3600), shots: shots(ring(0, 0, radius: 2)), mark: nil),
            SessionInsights.Session(date: now.addingTimeInterval(-7 * day), shots: shots(ring(0, 0, radius: 2)), mark: face),
            SessionInsights.Session(date: now.addingTimeInterval(-70 * day), shots: shots(ring(0, 0, radius: 2)), mark: face),
        ]
        let insights = SessionInsights(sessions: sessions, now: now, calendar: calendar)
        let volume = insights.volume.value!
        XCTAssertEqual(volume.weeks.count, 8)
        XCTAssertEqual(volume.weeks.last?.arrows, 6)
        XCTAssertEqual(volume.weeks[6].arrows, 6)
        XCTAssertEqual(volume.averagePerWeek, 12.0 / 8, accuracy: 1e-9)
        XCTAssertEqual(insights.volume.basis, .init(arrows: 12, sessions: 2))
    }

    func testExcludedShotsAreLeftOut() {
        var mark = face
        mark.excluded = [7]
        let points = ring(0, 0, radius: 1) + [(15, 15)]
        let insights = SessionInsights(sessions: [session(points, mark: mark)], now: start)
        XCTAssertEqual(insights.score.value!.average, 10, accuracy: 1e-9)
        XCTAssertEqual(insights.score.basis?.arrows, 6)
    }

    func testDataQualityIsTheShareSeen() {
        let quality = SessionInsights(sessions: [session(ring(0, 0, radius: 2))], now: start).dataQuality.value!
        XCTAssertEqual(quality.seenShare, 0.5, accuracy: 1e-9)
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double,
                            file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
