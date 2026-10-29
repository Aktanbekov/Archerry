import Foundation

/// Hears shots, live while a session is recorded or in an uploaded video.
///
/// The release and the arrow striking the boss are the sharpest sounds on a
/// range. Once everything below 1.5 kHz is filtered out (wind, traffic,
/// voices' fundamentals), they stand 40-60 dB above the running level, while
/// the rest of the soundscape stays within a few dB of it. So a shot is a
/// 10 ms frame far louder than the median of the two seconds before it. The
/// release and the impact a fraction of a second later count once.
///
/// Loud is not enough on its own: an "s" or a "t" after a pause in speech
/// can clear the same bar. What sets a shot apart is that it is a crack, not
/// a hiss — it is gone almost at once. So a candidate only counts once the
/// 100-200 ms after it have fallen well below its peak.
///
/// How far above the room a shot stands depends on where the phone is. In
/// session1, filmed on the range, shots rise 40-57 dB. A phone filming
/// session1 as it played on a laptop heard them 28-43 dB above the room. So
/// once a shot is heard, the bar follows the shots: 13 dB below the median
/// rise of the last five, never above 38.75 dB and never below 24 dB. It
/// starts at 38.75, because the time before the first shot is full of
/// knocks and clicks from setting up. A quiet shot cannot fall 17 dB without
/// sinking into the room, so a candidate only has to fall three quarters of
/// its rise when that is less.
///
/// A lower bar lets a quieter sound just before a shot become the
/// candidate, and when that sound fails the decay test, the hold-off would
/// swallow the shot. So a frame far louder than the candidate being judged,
/// or than one just dropped, starts a candidate of its own.
///
/// Measured on session1.mp4 (42 real shots, the same clip and matching
/// window as the tracker's regression): at the default sensitivity this
/// hears 41 of them, with 4 false alarms; every shot it hears decays by at
/// least 20 dB. In 76 s of synthesized speech with no shots, 20-50 dB over
/// the room, it heard none. A reverberant indoor hall stretches a shot's
/// tail, so it could drop real shots there; that has not been measured.
///
/// In that laptop recording it heard all 10 of the shots played at that
/// volume, where a fixed 38.75 dB bar heard 4. It also heard 4 other sounds:
/// 2 cracks in session1 itself, and 2 knocks as the phone was picked up to
/// stop it. The picture shows the phone turning then, and on a tripod
/// `SessionRecorder` drops sounds heard while it turns. When the laptop was
/// turned down, so that shots stood 10-20 dB over the room, it heard none:
/// in another recording at that volume, the phone being handled was as loud
/// as the shots.
///
/// Pure Swift with no framework dependencies, so it can be checked against
/// recorded audio outside the app.
public struct ShotSoundDetector: Sendable {
    public struct Configuration: Sendable {
        /// The most a frame is ever asked to stand above the running
        /// median, in dB: the bar until a shot is heard, and while the
        /// shots are loud.
        public var highestThresholdDB: Double = 38.75
        /// The least it is asked, in dB, however quiet the shots heard.
        public var lowestThresholdDB: Double = 24
        /// Between the two, the bar sits this far below the median rise of
        /// the last `recentShots` shots, in dB. Shots on session1 range over
        /// 40-57 dB.
        public var belowRecentShotsDB: Double = 13
        public var recentShots = 5
        /// Seconds after a shot during which nothing else counts.
        public var refractory: Double = 1.5
        /// Seconds of history the running median covers.
        public var baselineWindow: Double = 2
        public var frameDuration: Double = 0.01
        public var cutoffHz: Double = 1500
        /// Frames quieter than this never count, however quiet the room.
        public var floorDB: Double = -70
        /// How far the 100-200 ms after a candidate must have fallen below
        /// its peak, in dB. Shots on session1: 20-47. Speech: 0-15.
        public var decayDB: Double = 17
        /// A candidate that rose less than `decayDB / decayFraction` above
        /// the median passes by falling this fraction of its rise instead.
        public var decayFraction: Double = 0.75
        /// Seconds after a candidate turns out not to be a shot before the
        /// next one is considered. Speech sets off candidates in runs, and
        /// the plosive after a dropped "s" can decay fast enough to pass.
        public var holdOff: Double = 0.5
        /// A frame this much louder than the candidate being judged, or the
        /// one just dropped, starts a candidate of its own, in dB.
        public var takeoverDB: Double = 6

        public init() {}

        /// Maps the app's detection-sensitivity setting (0.2...1) onto the
        /// bar, moving it by the same amount wherever it is: the default
        /// 0.65 gives the values above, 1.0 lowers the bar 8.75 dB (but not
        /// below 20 dB), 0.2 raises it 11.25 dB.
        public static func sensitivity(_ value: Double) -> Configuration {
            var configuration = Configuration()
            let shift = 25 * (0.65 - min(max(value, 0), 1))
            configuration.highestThresholdDB += shift
            configuration.lowestThresholdDB = max(20, configuration.lowestThresholdDB + shift)
            configuration.belowRecentShotsDB -= shift
            return configuration
        }
    }

    private let configuration: Configuration
    private let sampleRate: Double
    private let frameLength: Int
    private var filters: [Biquad]

    private var sumOfSquares: Double = 0
    private var framedSamples = 0
    private var frameStart: Double?
    private var history: [Double] = []
    private var historyIndex = 0
    private let historyLength: Int
    private var lastShot = -Double.infinity
    private var quietUntil = -Double.infinity
    /// Peak of the candidate that last failed, which a takeover must beat.
    private var droppedPeak = Double.infinity
    private var candidate: Candidate?
    /// How far each of the last few shots rose above the median, in dB.
    private var recentRises: [Double] = []

    /// A frame loud enough to be a shot, waiting to see how fast it fades.
    private struct Candidate {
        let time: Double
        /// The running median when it began, in dB.
        let median: Double
        var peak: Double
        var framesAfter = 0
        var tail: [Double] = []
    }

    public init(sampleRate: Double, configuration: Configuration = Configuration()) {
        self.configuration = configuration
        self.sampleRate = sampleRate
        frameLength = max(1, Int((sampleRate * configuration.frameDuration).rounded()))
        historyLength = max(1, Int((configuration.baselineWindow / configuration.frameDuration).rounded()))
        // Two cascaded sections make a 4th-order Butterworth high-pass.
        filters = [0.54119610, 1.30656296].map {
            Biquad.highPass(cutoff: configuration.cutoffHz, sampleRate: sampleRate, q: $0)
        }
    }

    /// Feeds mono samples whose first sample plays at `time` seconds on the
    /// recording's clock. Returns the times of any shots heard in them.
    public mutating func process(_ samples: UnsafeBufferPointer<Float>, at time: Double) -> [Double] {
        var shots: [Double] = []
        for (index, sample) in samples.enumerated() {
            var value = Double(sample)
            for section in filters.indices {
                value = filters[section].process(value)
            }
            if framedSamples == 0 {
                frameStart = time + Double(index) / sampleRate
            }
            sumOfSquares += value * value
            framedSamples += 1
            guard framedSamples == frameLength else { continue }

            let level = 10 * log10(sumOfSquares / Double(frameLength) + 1e-18)
            if let shot = follow(level: level) {
                shots.append(shot)
            } else if let start = frameStart, let median = startsCandidate(level: level, at: start) {
                candidate = Candidate(time: start, median: median, peak: level)
            }
            remember(level)
            sumOfSquares = 0
            framedSamples = 0
        }
        return shots
    }

    /// Tracks the pending candidate for 200 ms: its peak over the first
    /// 40 ms, then the median of 100-200 ms. The median, so that the
    /// arrow's own impact landing in that window cannot keep a real release
    /// from counting. Returns the candidate's time once it proves a shot.
    private mutating func follow(level: Double) -> Double? {
        guard var pending = candidate else { return nil }
        pending.framesAfter += 1
        let tailStart = Int((0.1 / configuration.frameDuration).rounded())
        let tailEnd = Int((0.2 / configuration.frameDuration).rounded())
        if pending.framesAfter < 4 {
            pending.peak = max(pending.peak, level)
        } else if pending.framesAfter >= tailStart {
            pending.tail.append(level)
        }
        guard pending.framesAfter >= tailEnd - 1 else {
            candidate = pending
            return nil
        }
        candidate = nil
        let rise = pending.peak - pending.median
        let required = min(configuration.decayDB, configuration.decayFraction * rise)
        guard pending.peak - Self.median(pending.tail) >= required else {
            quietUntil = pending.time + configuration.holdOff
            droppedPeak = pending.peak
            return nil
        }
        lastShot = pending.time
        recentRises.append(rise)
        if recentRises.count > configuration.recentShots {
            recentRises.removeFirst()
        }
        return pending.time
    }

    /// The running median, if a frame at `time` starts a candidate: it
    /// clears the bar, and either nothing is being judged or it is far
    /// louder than what is.
    private func startsCandidate(level: Double, at time: Double) -> Double? {
        // No verdict until the median has a full window behind it.
        guard history.count == historyLength,
              level > configuration.floorDB,
              time - lastShot >= configuration.refractory
        else { return nil }
        let mayStart: Bool
        if let pending = candidate {
            // Replaces it, once its peak is known.
            mayStart = pending.framesAfter >= 4 && level >= pending.peak + configuration.takeoverDB
        } else {
            mayStart = time >= quietUntil || level >= droppedPeak + configuration.takeoverDB
        }
        guard mayStart else { return nil }
        let median = Self.median(history)
        return level - median >= bar ? median : nil
    }

    /// How far a frame must stand above the running median to be a
    /// candidate, in dB.
    private var bar: Double {
        guard !recentRises.isEmpty else { return configuration.highestThresholdDB }
        let belowShots = Self.median(recentRises) - configuration.belowRecentShotsDB
        return min(configuration.highestThresholdDB, max(configuration.lowestThresholdDB, belowShots))
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted.count % 2 == 1
            ? sorted[sorted.count / 2]
            : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    private mutating func remember(_ level: Double) {
        if history.count < historyLength {
            history.append(level)
        } else {
            history[historyIndex] = level
            historyIndex = (historyIndex + 1) % historyLength
        }
    }
}

/// One second-order IIR section (RBJ cookbook), direct form I.
struct Biquad: Sendable {
    let b0, b1, b2, a1, a2: Double
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        (self.b0, self.b1, self.b2, self.a1, self.a2) = (b0, b1, b2, a1, a2)
    }

    static func highPass(cutoff: Double, sampleRate: Double, q: Double) -> Biquad {
        let w0 = 2 * Double.pi * cutoff / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosw = cos(w0)
        let a0 = 1 + alpha
        return Biquad(
            b0: (1 + cosw) / 2 / a0,
            b1: -(1 + cosw) / a0,
            b2: (1 + cosw) / 2 / a0,
            a1: -2 * cosw / a0,
            a2: (1 - alpha) / a0
        )
    }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1
        x1 = x
        y2 = y1
        y1 = y
        return y
    }
}
