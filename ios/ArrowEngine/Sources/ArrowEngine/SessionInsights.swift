import Foundation

/// What a run of sessions says about an archer's shooting, from nothing but
/// where the arrows landed and when they were shot. The reasoning and the
/// sources behind each insight are in docs/insights-research.md.
///
/// Every insight has a minimum amount of data below which it says nothing,
/// and carries the arrows and sessions it was worked out from. Only sessions
/// with a target mark have landings in centimetres; practice volume alone
/// counts the others.
public struct SessionInsights: Sendable {
    public struct Session: Sendable {
        public var date: Date
        public var shots: [TrackedShot]
        public var mark: TargetMark?

        public init(date: Date, shots: [TrackedShot], mark: TargetMark?) {
            self.date = date
            self.shots = shots
            self.mark = mark
        }
    }

    /// The data an insight was worked out from.
    public struct Basis: Hashable, Sendable {
        public var arrows: Int
        public var sessions: Int

        public init(arrows: Int, sessions: Int) {
            self.arrows = arrows
            self.sessions = sessions
        }
    }

    /// How far an insight is from having enough data.
    public struct Shortfall: Hashable, Sendable {
        public enum Unit: Hashable, Sendable {
            case arrows
            /// Sessions with at least `perSession` hits.
            case sessions(perSession: Int)
            /// Arrows from sessions with at least `perSession` hits.
            case groupedArrows(perSession: Int)
            /// Arrows in one session.
            case arrowsInOneSession
            /// Times between arrows.
            case gaps
        }

        public var have: Int
        public var need: Int
        public var unit: Unit

        public init(have: Int, need: Int, unit: Unit) {
            self.have = have
            self.need = need
            self.unit = unit
        }
    }

    public enum Finding<Value: Sendable>: Sendable {
        case ready(Value, Basis)
        case notEnough(Shortfall)

        public var value: Value? {
            if case .ready(let value, _) = self { return value }
            return nil
        }

        public var basis: Basis? {
            if case .ready(_, let basis) = self { return basis }
            return nil
        }
    }

    // MARK: - Values

    public struct GroupPoint: Hashable, Sendable {
        public var date: Date
        public var hits: Int
        /// Mean distance of the hits from their centre, in cm.
        public var meanRadius: Double
        /// The two hits farthest apart, in cm.
        public var widestSpread: Double
    }

    public enum Trend: Sendable { case tighter, steady, wider }

    public struct GroupTrend: Sendable {
        /// Oldest first.
        public var points: [GroupPoint]
        public var faceSizeCM: Double
        public var trend: Trend
        /// How much the fitted mean radius moved from the first session to
        /// the last, as a fraction of the average: -0.2 is 20% tighter.
        public var change: Double
    }

    public struct Placement: Sendable {
        /// The centre of the pooled hits, in cm right and up of the face's centre.
        public var x: Double
        public var y: Double
        /// Which way the sight should move; nil on an axis that is centred
        /// or too uncertain to call. Without a sight, aim the other way.
        public var vertical: SessionGroup.Vertical?
        public var horizontal: SessionGroup.Horizontal?
        public var faceSizeCM: Double
    }

    public enum Shape: Sendable { case round, wide, tall }

    public struct GroupShape: Sendable {
        /// Standard deviation of the hits about their session's centre, cm.
        public var across: Double
        public var upDown: Double
        public var shape: Shape
    }

    public struct Score: Sendable {
        /// Mean arrow value on a 10-ring face, misses scoring 0.
        public var average: Double
    }

    public struct Fade: Sendable {
        /// Second-half mean radius over the first half's: 1.2 is 20% bigger.
        public var ratio: Double
        public var trend: Trend
    }

    public struct Tempo: Sendable {
        /// Seconds between arrows.
        public var median: Double
        /// The middle half of the gaps.
        public var lowerQuartile: Double
        public var upperQuartile: Double
        public var isSteady: Bool
        /// How far from the group arrows shot quicker than usual landed,
        /// against the rest: 1.3 is 30% farther. nil without enough arrows.
        public var quickArrowRatio: Double?
    }

    public struct Fliers: Sendable {
        public struct SessionCount: Hashable, Sendable {
            public var date: Date
            public var fliers: Int
            public var arrows: Int
        }

        public var count: Int
        public var arrows: Int
        public var sessions: [SessionCount]
        /// More than twice what a normal group gives by chance.
        public var aboveChance: Bool
    }

    public struct WeekVolume: Hashable, Sendable {
        public var weekStart: Date
        public var arrows: Int
    }

    public struct Volume: Sendable {
        /// Oldest first, the current week last.
        public var weeks: [WeekVolume]
        public var averagePerWeek: Double
    }

    public struct DataQuality: Sendable {
        /// The share of landings the tracker saw rather than projected.
        public var seenShare: Double
    }

    // MARK: - Thresholds

    /// The most recent marked sessions the insights look at.
    public static let window = 10
    /// Sight changes over time, so placement looks at fewer.
    public static let placementWindow = 5
    public static let volumeWeeks = 8

    /// Hits a session needs to count as a group.
    public static let minHitsForGroup = 3
    public static let minSessionsForTrend = 3
    /// Change in the fitted mean radius that counts as a trend.
    public static let trendThreshold = 0.15
    public static let minHitsForPlacement = 6
    public static let minHitsForShape = 15
    /// One axis's spread over the other's that counts as wide or tall.
    public static let shapeRatio = 1.35
    public static let minArrowsForScore = 6
    public static let minHitsForFade = 12
    public static let fadeThreshold = 0.15
    public static let minGaps = 8
    public static let minGapsForQuickLink = 20
    public static let shortestGap = 2.0
    /// Longer gaps are breaks between ends.
    public static let longestGap = 90.0
    /// Hits on each side of the median gap before comparing them.
    public static let minArrowsPerTempoSide = 6
    /// A difference in distance from the group that counts as a link.
    public static let quickLinkThreshold = 0.2
    /// The middle half of the gaps over the median, below which tempo is steady.
    public static let steadyTempoSpread = 0.4
    public static let minHitsForFliers = 6
    public static let minArrowsForFliers = 12
    /// Fliers are this many mean radii from the centre.
    public static let flierRadii = 2.0
    /// The share of a Rayleigh group beyond twice its mean radius: e^-π.
    public static let chanceFlierRate = exp(-Double.pi)

    // MARK: - Insights

    public let groupTrend: Finding<GroupTrend>
    public let placement: Finding<Placement>
    public let shape: Finding<GroupShape>
    public let score: Finding<Score>
    public let fade: Finding<Fade>
    public let tempo: Finding<Tempo>
    public let fliers: Finding<Fliers>
    public let volume: Finding<Volume>
    public let dataQuality: Finding<DataQuality>

    /// No session has a target mark, so nothing but volume can be said.
    public let hasMarkedSessions: Bool

    public init(sessions: [Session], now: Date = Date(), calendar: Calendar = .current) {
        let marked = sessions
            .compactMap { session in session.mark.map { Marked(session: session, mark: $0) } }
            .sorted { $0.date > $1.date }
        let recent = Array(marked.prefix(Self.window))
        let sameFace = recent.filter { $0.mark.faceSizeCM == recent.first?.mark.faceSizeCM }

        hasMarkedSessions = !marked.isEmpty
        groupTrend = Self.groupTrend(sameFace)
        placement = Self.placement(Array(sameFace.prefix(Self.placementWindow)))
        shape = Self.shape(sameFace)
        score = Self.score(recent)
        fade = Self.fade(recent)
        tempo = Self.tempo(recent)
        fliers = Self.fliers(recent)
        volume = Self.volume(sessions, now: now, calendar: calendar)
        dataQuality = Self.dataQuality(recent)
    }

    /// A marked session with its arrows measured.
    struct Marked {
        var date: Date
        var mark: TargetMark
        var group: SessionGroup
        /// The counted shots, in the order they were shot.
        var shots: [TrackedShot]
        /// Hits in the order they were shot.
        var orderedHits: [SessionGroup.Arrow]

        init(session: Session, mark: TargetMark) {
            date = session.date
            self.mark = mark
            group = SessionGroup(shots: session.shots, mark: mark)
            let excluded = Set(mark.excluded)
            shots = session.shots.filter { !excluded.contains($0.number) }.sorted { $0.startTime < $1.startTime }
            let hitsByNumber = Dictionary(group.hits.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
            orderedHits = shots.compactMap { hitsByNumber[$0.number] }
        }

        var meanRadius: Double? { Self.meanRadius(group.hits) }

        static func meanRadius(_ arrows: [SessionGroup.Arrow]) -> Double? {
            guard let centre = centre(arrows) else { return nil }
            return arrows.reduce(0) { $0 + distance($1, from: centre) } / Double(arrows.count)
        }

        static func centre(_ arrows: [SessionGroup.Arrow]) -> (x: Double, y: Double)? {
            guard !arrows.isEmpty else { return nil }
            let count = Double(arrows.count)
            return (arrows.reduce(0) { $0 + $1.x } / count, arrows.reduce(0) { $0 + $1.y } / count)
        }

        static func distance(_ arrow: SessionGroup.Arrow, from centre: (x: Double, y: Double)) -> Double {
            let dx = arrow.x - centre.x, dy = arrow.y - centre.y
            return (dx * dx + dy * dy).squareRoot()
        }
    }

    private static func basis(_ sessions: [Marked], arrows: Int) -> Basis {
        Basis(arrows: arrows, sessions: sessions.count)
    }

    static func groupTrend(_ sessions: [Marked]) -> Finding<GroupTrend> {
        let grouped = sessions.filter { $0.group.hits.count >= minHitsForGroup }
        guard grouped.count >= minSessionsForTrend, let face = grouped.first?.mark.faceSizeCM else {
            return .notEnough(Shortfall(have: grouped.count, need: minSessionsForTrend,
                                        unit: .sessions(perSession: minHitsForGroup)))
        }
        let points = grouped.reversed().map { session in
            GroupPoint(date: session.date, hits: session.group.hits.count,
                       meanRadius: session.meanRadius ?? 0, widestSpread: session.group.groupSize ?? 0)
        }
        let change = fittedChange(points.map(\.meanRadius))
        let trend: Trend = change < -trendThreshold ? .tighter : change > trendThreshold ? .wider : .steady
        return .ready(GroupTrend(points: points, faceSizeCM: face, trend: trend, change: change),
                      basis(grouped, arrows: points.reduce(0) { $0 + $1.hits }))
    }

    /// The least-squares line through the values in order: how far it moves
    /// from the first to the last, over their mean.
    static func fittedChange(_ values: [Double]) -> Double {
        let n = Double(values.count)
        let mean = values.reduce(0, +) / n
        guard values.count > 1, mean > 0 else { return 0 }
        let meanIndex = (n - 1) / 2
        var covariance = 0.0, variance = 0.0
        for (index, value) in values.enumerated() {
            let di = Double(index) - meanIndex
            covariance += di * (value - mean)
            variance += di * di
        }
        return covariance / variance * (n - 1) / mean
    }

    static func placement(_ sessions: [Marked]) -> Finding<Placement> {
        let hits = sessions.flatMap(\.group.hits)
        guard hits.count >= minHitsForPlacement, let face = sessions.first?.mark.faceSizeCM,
              let centre = Marked.centre(hits)
        else {
            return .notEnough(Shortfall(have: hits.count, need: minHitsForPlacement, unit: .arrows))
        }
        // An axis is off centre only when it is past the dead zone and more
        // than two standard errors out, so a few arrows cannot move the sight.
        let deadZone = SessionGroup.centred * face
        func isOff(_ mean: Double, _ values: [Double]) -> Bool {
            let n = Double(values.count)
            let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / (n - 1)
            return abs(mean) > max(deadZone, 2 * (variance / n).squareRoot())
        }
        let vertical: SessionGroup.Vertical? = isOff(centre.y, hits.map(\.y)) ? (centre.y > 0 ? .up : .down) : nil
        let horizontal: SessionGroup.Horizontal? = isOff(centre.x, hits.map(\.x)) ? (centre.x > 0 ? .right : .left) : nil
        let used = sessions.filter { !$0.group.hits.isEmpty }
        return .ready(Placement(x: centre.x, y: centre.y, vertical: vertical, horizontal: horizontal, faceSizeCM: face),
                      basis(used, arrows: hits.count))
    }

    static func shape(_ sessions: [Marked]) -> Finding<GroupShape> {
        let grouped = sessions.filter { $0.group.hits.count >= minHitsForGroup }
        let hits = grouped.reduce(0) { $0 + $1.group.hits.count }
        guard hits >= minHitsForShape else {
            return .notEnough(Shortfall(have: hits, need: minHitsForShape, unit: .groupedArrows(perSession: minHitsForGroup)))
        }
        // About each session's own centre, so that moving the sight between
        // sessions does not count as spread.
        var sumX = 0.0, sumY = 0.0
        for session in grouped {
            guard let centre = Marked.centre(session.group.hits) else { continue }
            for hit in session.group.hits {
                sumX += (hit.x - centre.x) * (hit.x - centre.x)
                sumY += (hit.y - centre.y) * (hit.y - centre.y)
            }
        }
        let freedom = Double(hits - grouped.count)
        let across = (sumX / freedom).squareRoot(), upDown = (sumY / freedom).squareRoot()
        let shape: Shape = across >= upDown * shapeRatio ? .wide : upDown >= across * shapeRatio ? .tall : .round
        return .ready(GroupShape(across: across, upDown: upDown, shape: shape), basis(grouped, arrows: hits))
    }

    /// An arrow's value on a 10-ring face: rings a tenth of the radius wide,
    /// an arrow on a line taking the higher ring, beyond the face 0.
    public static func ringValue(distance: Double, faceRadius: Double) -> Int {
        let ringWidth = faceRadius / 10
        guard distance <= faceRadius else { return 0 }
        return min(10, 11 - Int((distance / ringWidth).rounded(.up)))
    }

    static func score(_ sessions: [Marked]) -> Finding<Score> {
        let arrows = sessions.flatMap { session in
            session.group.arrows.map { ringValue(distance: $0.distance, faceRadius: session.mark.faceRadiusCM) }
        }
        guard arrows.count >= minArrowsForScore else {
            return .notEnough(Shortfall(have: arrows.count, need: minArrowsForScore, unit: .arrows))
        }
        let used = sessions.filter { !$0.group.arrows.isEmpty }
        return .ready(Score(average: Double(arrows.reduce(0, +)) / Double(arrows.count)),
                      basis(used, arrows: arrows.count))
    }

    static func fade(_ sessions: [Marked]) -> Finding<Fade> {
        let long = sessions.filter { $0.orderedHits.count >= minHitsForFade }
        guard !long.isEmpty else {
            let most = sessions.map(\.orderedHits.count).max() ?? 0
            return .notEnough(Shortfall(have: most, need: minHitsForFade, unit: .arrowsInOneSession))
        }
        // Each half about its own centre, in face radii so faces can pool.
        var first = 0.0, second = 0.0, firstCount = 0, secondCount = 0
        for session in long {
            let hits = session.orderedHits, half = hits.count / 2, scale = session.mark.faceRadiusCM
            let early = Array(hits[..<half]), late = Array(hits[half...])
            first += (Marked.meanRadius(early) ?? 0) / scale * Double(early.count)
            second += (Marked.meanRadius(late) ?? 0) / scale * Double(late.count)
            firstCount += early.count
            secondCount += late.count
        }
        let ratio = first > 0 ? (second / Double(secondCount)) / (first / Double(firstCount)) : 1
        let trend: Trend = ratio > 1 + fadeThreshold ? .wider : ratio < 1 - fadeThreshold ? .tighter : .steady
        return .ready(Fade(ratio: ratio, trend: trend), basis(long, arrows: firstCount + secondCount))
    }

    static func tempo(_ sessions: [Marked]) -> Finding<Tempo> {
        struct Gap { var seconds: Double; var session: Int; var number: Int }
        var gaps: [Gap] = []
        var arrows = Set<[Int]>()
        for (index, session) in sessions.enumerated() {
            for (before, after) in zip(session.shots, session.shots.dropFirst()) {
                let seconds = after.startTime - before.startTime
                guard seconds >= shortestGap, seconds <= longestGap else { continue }
                gaps.append(Gap(seconds: seconds, session: index, number: after.number))
                arrows.formUnion([[index, before.number], [index, after.number]])
            }
        }
        guard gaps.count >= minGaps else {
            return .notEnough(Shortfall(have: gaps.count, need: minGaps, unit: .gaps))
        }
        let sorted = gaps.map(\.seconds).sorted()
        let median = quantile(sorted, 0.5)
        let lower = quantile(sorted, 0.25), upper = quantile(sorted, 0.75)

        // Arrows after a shorter gap than usual against the rest: distance
        // from their session's group centre in that session's mean radii.
        var quickArrowRatio: Double?
        if gaps.count >= minGapsForQuickLink {
            var quick: [Double] = [], other: [Double] = []
            for gap in gaps {
                let session = sessions[gap.session]
                guard session.group.hits.count >= minHitsForGroup,
                      let hit = session.group.hits.first(where: { $0.number == gap.number }),
                      let centre = Marked.centre(session.group.hits),
                      let radius = session.meanRadius, radius > 0
                else { continue }
                let distance = Marked.distance(hit, from: centre) / radius
                if gap.seconds < median { quick.append(distance) } else { other.append(distance) }
            }
            if quick.count >= minArrowsPerTempoSide, other.count >= minArrowsPerTempoSide {
                let quickMean = quick.reduce(0, +) / Double(quick.count)
                let otherMean = other.reduce(0, +) / Double(other.count)
                if otherMean > 0 { quickArrowRatio = quickMean / otherMean }
            }
        }
        let tempo = Tempo(median: median, lowerQuartile: lower, upperQuartile: upper,
                          isSteady: (upper - lower) / median < steadyTempoSpread, quickArrowRatio: quickArrowRatio)
        return .ready(tempo, Basis(arrows: arrows.count, sessions: Set(gaps.map(\.session)).count))
    }

    /// Linear interpolation between the closest ranks of sorted values.
    static func quantile(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let position = q * Double(sorted.count - 1)
        let low = Int(position.rounded(.down)), high = Int(position.rounded(.up))
        return sorted[low] + (sorted[high] - sorted[low]) * (position - Double(low))
    }

    static func fliers(_ sessions: [Marked]) -> Finding<Fliers> {
        let grouped = sessions.filter { $0.group.hits.count >= minHitsForFliers }
        let arrows = grouped.reduce(0) { $0 + $1.group.arrows.count }
        guard arrows >= minArrowsForFliers else {
            return .notEnough(Shortfall(have: arrows, need: minArrowsForFliers,
                                        unit: .groupedArrows(perSession: minHitsForFliers)))
        }
        let counts = grouped.reversed().compactMap { session -> Fliers.SessionCount? in
            guard let centre = Marked.centre(session.group.hits) else { return nil }
            let limit = flierRadii * (session.meanRadius ?? 0)
            let fliers = session.group.arrows.filter { Marked.distance($0, from: centre) > limit }.count
            return Fliers.SessionCount(date: session.date, fliers: fliers, arrows: session.group.arrows.count)
        }
        let count = counts.reduce(0) { $0 + $1.fliers }
        let rate = Double(count) / Double(arrows)
        return .ready(Fliers(count: count, arrows: arrows, sessions: counts, aboveChance: rate > 2 * chanceFlierRate),
                      basis(grouped, arrows: arrows))
    }

    static func volume(_ sessions: [Session], now: Date, calendar: Calendar) -> Finding<Volume> {
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start else {
            return .notEnough(Shortfall(have: 0, need: 1, unit: .sessions(perSession: 1)))
        }
        let starts = (0..<volumeWeeks).reversed().compactMap {
            calendar.date(byAdding: .weekOfYear, value: -$0, to: thisWeek)
        }
        guard let first = starts.first else {
            return .notEnough(Shortfall(have: 0, need: 1, unit: .sessions(perSession: 1)))
        }
        var weeks = starts.map { WeekVolume(weekStart: $0, arrows: 0) }
        var used = 0
        for session in sessions where session.date >= first && session.date <= now {
            let excluded = Set(session.mark?.excluded ?? [])
            let arrows = session.shots.filter { !excluded.contains($0.number) }.count
            guard arrows > 0, let week = starts.lastIndex(where: { $0 <= session.date }) else { continue }
            weeks[week].arrows += arrows
            used += 1
        }
        guard used > 0 else {
            return .notEnough(Shortfall(have: 0, need: 1, unit: .sessions(perSession: 1)))
        }
        let total = weeks.reduce(0) { $0 + $1.arrows }
        return .ready(Volume(weeks: weeks, averagePerWeek: Double(total) / Double(volumeWeeks)),
                      Basis(arrows: total, sessions: used))
    }

    static func dataQuality(_ sessions: [Marked]) -> Finding<DataQuality> {
        let shots = sessions.flatMap(\.shots)
        guard !shots.isEmpty else {
            return .notEnough(Shortfall(have: 0, need: 1, unit: .arrows))
        }
        let seen = shots.filter(\.landingSeen).count
        let used = sessions.filter { !$0.shots.isEmpty }
        return .ready(DataQuality(seenShare: Double(seen) / Double(shots.count)), basis(used, arrows: shots.count))
    }
}
