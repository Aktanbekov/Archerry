import Foundation

/// A transient found in the session audio.
public struct ShotEvent: Codable, Equatable, Sendable {
    /// Seconds from the start of the recording.
    public var time: Double
    /// How far above the local noise floor the transient stood, as a ratio.
    /// Higher is more clearly a real event.
    public var strength: Double

    public init(time: Double, strength: Double) {
        self.time = time
        self.strength = strength
    }
}

/// Finds shot transients in the session audio.
///
/// A bow release and an arrow strike are both sharp, broadband, high-frequency
/// clicks against an otherwise quiet range. Detecting them is much easier and far
/// more reliable than finding the arrow in the video, and it is what turns one
/// long recording into a list of individual shots the archer can page through.
/// The video never has to be scanned to know that six arrows were loosed and
/// roughly when.
///
/// The method is standard onset detection: high-pass the signal to kill wind and
/// handling rumble, take short-time energy, and pick peaks that stand well clear
/// of a running median of the recent past. A refractory window then stops the
/// same click being reported twice.
public struct OnsetDetector: Sendable {

    public struct Configuration: Codable, Equatable, Sendable {
        /// Analysis hop, seconds. 5 ms resolves a release from its own echo.
        public var hopDuration: Double
        /// How many hops of history the noise floor is measured over.
        public var noiseWindowHops: Int
        /// A peak must exceed the running median by this factor to count.
        public var thresholdRatio: Double
        /// Absolute floor, so that near-silence does not produce detections.
        public var minimumEnergy: Double
        /// Minimum gap between reported events, seconds. Set below the gap between
        /// a release and its arrow strike if both should be reported separately.
        public var refractoryPeriod: Double
        /// One-pole high-pass cutoff, hertz.
        public var highPassCutoff: Double

        public init(hopDuration: Double = 0.005,
                    noiseWindowHops: Int = 100,
                    thresholdRatio: Double = 6.0,
                    minimumEnergy: Double = 1e-7,
                    refractoryPeriod: Double = 0.15,
                    highPassCutoff: Double = 1500) {
            self.hopDuration = hopDuration
            self.noiseWindowHops = noiseWindowHops
            self.thresholdRatio = thresholdRatio
            self.minimumEnergy = minimumEnergy
            self.refractoryPeriod = refractoryPeriod
            self.highPassCutoff = highPassCutoff
        }

        public static let `default` = Configuration()
    }

    public var configuration: Configuration

    public init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    /// Find shot events in a mono sample buffer.
    ///
    /// - Parameters:
    ///   - samples: mono PCM, nominally in `[-1, 1]`.
    ///   - sampleRate: samples per second.
    public func detect(samples: [Float], sampleRate: Double) -> [ShotEvent] {
        guard sampleRate > 0, !samples.isEmpty else { return [] }

        let filtered = highPass(samples, sampleRate: sampleRate)
        let hopSize = max(1, Int((configuration.hopDuration * sampleRate).rounded()))
        let envelope = shortTimeEnergy(filtered, hopSize: hopSize)
        guard envelope.count > 2 else { return [] }

        let hopSeconds = Double(hopSize) / sampleRate
        let refractoryHops = max(1, Int((configuration.refractoryPeriod / hopSeconds).rounded()))

        var events: [ShotEvent] = []
        var lastEventHop = -refractoryHops - 1
        var lastEventEnergy = 0.0

        for i in 1..<(envelope.count - 1) {
            let value = envelope[i]
            guard value >= configuration.minimumEnergy else { continue }
            // Local maximum only, so the shoulders of one transient do not each fire.
            guard value >= envelope[i - 1], value > envelope[i + 1] else { continue }

            let floorLevel = noiseFloor(envelope, endingBefore: i)
            let threshold = max(floorLevel * configuration.thresholdRatio, configuration.minimumEnergy)
            guard value > threshold else { continue }

            let event = ShotEvent(time: Double(i) * hopSeconds, strength: value / floorLevel)

            if i - lastEventHop <= refractoryHops, !events.isEmpty {
                // Inside the refractory window of the previous detection. Keep only
                // the louder of the two, so a quiet precursor does not mask the
                // strike that follows it a few milliseconds later.
                if value > lastEventEnergy {
                    events[events.count - 1] = event
                    lastEventHop = i
                    lastEventEnergy = value
                }
                continue
            }

            events.append(event)
            lastEventHop = i
            lastEventEnergy = value
        }

        return events
    }

    /// Group raw transients into shots.
    ///
    /// At a marked range each arrow produces two clicks — the release and the
    /// strike — separated by the flight time. Anything closer together than
    /// `maximumFlightTime` after a release is treated as that shot's strike rather
    /// than a new shot, and the pair is reported as one shot with its flight time.
    public func groupIntoShots(_ events: [ShotEvent],
                               maximumFlightTime: Double = 1.2) -> [DetectedShot] {
        var shots: [DetectedShot] = []
        var index = 0
        while index < events.count {
            let release = events[index]
            var impact: ShotEvent?
            if index + 1 < events.count {
                let candidate = events[index + 1]
                if candidate.time - release.time <= maximumFlightTime {
                    impact = candidate
                    index += 1
                }
            }
            shots.append(DetectedShot(releaseTime: release.time,
                                      impactTime: impact?.time,
                                      strength: release.strength))
            index += 1
        }
        return shots
    }

    // MARK: - Internals

    /// One-pole high-pass. Cheap, and enough to take wind and handling noise out
    /// of the way of a click.
    private func highPass(_ samples: [Float], sampleRate: Double) -> [Float] {
        let rc = 1.0 / (2 * Double.pi * configuration.highPassCutoff)
        let dt = 1.0 / sampleRate
        let alpha = Float(rc / (rc + dt))

        var out = [Float](repeating: 0, count: samples.count)
        var previousInput = samples[0]
        var previousOutput: Float = 0
        for i in 1..<samples.count {
            let x = samples[i]
            previousOutput = alpha * (previousOutput + x - previousInput)
            out[i] = previousOutput
            previousInput = x
        }
        return out
    }

    private func shortTimeEnergy(_ samples: [Float], hopSize: Int) -> [Double] {
        let count = samples.count / hopSize
        guard count > 0 else { return [] }
        var out = [Double](repeating: 0, count: count)
        for hop in 0..<count {
            var sum = 0.0
            let start = hop * hopSize
            for i in start..<(start + hopSize) {
                let v = Double(samples[i])
                sum += v * v
            }
            out[hop] = sum / Double(hopSize)
        }
        return out
    }

    /// Median of the preceding window. A median rather than a mean so that a
    /// nearby transient does not raise the floor enough to hide the next one.
    private func noiseFloor(_ envelope: [Double], endingBefore index: Int) -> Double {
        let start = max(0, index - configuration.noiseWindowHops)
        guard index > start else { return configuration.minimumEnergy }
        var window = Array(envelope[start..<index])
        window.sort()
        let median = window[window.count / 2]
        return max(median, configuration.minimumEnergy)
    }
}

/// A release paired with its arrow strike, if one was found.
public struct DetectedShot: Codable, Equatable, Sendable {
    /// Seconds from the start of the recording.
    public var releaseTime: Double
    /// Seconds from the start of the recording, when the arrow was heard to land.
    public var impactTime: Double?
    public var strength: Double

    public init(releaseTime: Double, impactTime: Double?, strength: Double) {
        self.releaseTime = releaseTime
        self.impactTime = impactTime
        self.strength = strength
    }

    /// Seconds of flight, when both ends were heard.
    public var flightTime: Double? {
        guard let impactTime else { return nil }
        return impactTime - releaseTime
    }

    /// Rough distance to whatever the arrow hit, from the gap between the release
    /// and the strike.
    ///
    /// Worth having because it costs nothing: the audio is already being analysed
    /// to find the shots, and on a shot that flew past the target this brackets
    /// how far out to start looking. It assumes a flat trajectory, so treat it as
    /// an order-of-magnitude check on a marked position rather than a measurement.
    ///
    /// The measured gap is the flight plus the time the sound takes to travel
    /// back, which at 50 m is a seventh of a second — enough to matter — so that
    /// is solved out rather than ignored.
    public func estimatedDistance(profile: ArrowProfile, speedOfSound: Double = 343) -> Double? {
        guard let t = flightTime, t > 0, profile.launchSpeed > 0, speedOfSound > 0 else { return nil }
        let k = profile.dragCoefficient
        let v0 = profile.launchSpeed

        // Distance covered in a given flight time, under exponential speed decay.
        func travelled(in flight: Double) -> Double {
            guard flight > 0 else { return 0 }
            return k > 1e-9 ? log(1 + k * v0 * flight) / k : v0 * flight
        }

        // d = travelled(t - d/c). The right-hand side barely moves with d, so a
        // handful of fixed-point steps converges to well under a metre.
        var distance = 0.0
        for _ in 0..<12 {
            distance = travelled(in: t - distance / speedOfSound)
        }
        return max(0, distance)
    }
}
