import Foundation

/// Decides, shot by shot, whether an arrow landed in the target and where,
/// from frames of the target sampled several times a second.
///
/// A shot heard at time t is judged once the frames up to t + 2.3 s are in.
/// It compares frames from 1.9-1.3 s before the sound with those from
/// 1.5-2.3 s after it, when the arrow has landed and stopped quivering, and
/// checks every frame between for the moment it arrived. In session1 arrows
/// land 0.14-1.2 s after the release. The sound heard may be the release or
/// the arrow striking, so the frames before stop short of the whole flight.
/// If an arrow is found, the shot keeps where it landed.
///
/// If the view held steady and nothing arrived, the sound was most likely
/// another archer's. It is dropped only once arrows have been seen landing
/// in this view: until then, seeing nothing may just mean that arrows here
/// are too small to see. A shot whose frames cannot be compared, because
/// the camera moved or someone walked past, is kept without a landing.
///
/// Once a second the view is also compared with how it was three seconds
/// before, so that an arrow whose sound was missed still counts. That takes
/// a stronger change, and arrows already seen landing here.
///
/// Pure Swift with no framework dependencies, so it can be checked against
/// recorded video outside the app.
struct TargetWatch {
    struct Configuration {
        /// Frames judged around a sound at t, in seconds from t.
        var before: ClosedRange<Double> = -1.9 ... -1.3
        var after: ClosedRange<Double> = 1.5 ... 2.3
        /// Fewest frames on either side for a comparison.
        var minFrames = 3
        /// Seconds between looks for arrows whose sound was missed.
        var checkEvery = 1.0
        /// Arrows seen landing before a sound with nothing new is dropped,
        /// or an arrow is counted without a sound.
        var landingsToTrust = 2
        /// How much more an arrow found without a sound must stand out.
        var unheardStrengthFactor: Float = 2
        var finder = LandingFinder.Configuration()
    }

    enum Event: Equatable {
        /// A shot at `time` on the recording's clock: where it landed, if
        /// an arrow was seen, and whether it was heard.
        case shot(time: Double, landing: LandingFinder.Landing?, heard: Bool)
        /// A sound after which a steady view showed nothing new.
        case dropped(time: Double)
    }

    private let configuration: Configuration
    private let finder: LandingFinder
    private let strictFinder: LandingFinder
    private var frames: [(time: Double, image: GrayImage)] = []
    /// Sounds waiting for their frames, in order.
    private var pending: [Double] = []
    /// The last sound judged: frames before a later sound are taken only
    /// once its arrow has settled.
    private var lastJudged = -Double.infinity
    private var landings = 0
    /// Frames up to here may still show the last shot's arrow arriving, so
    /// a look for unheard arrows only compares frames after it.
    private var settledAfter = -Double.infinity
    private var nextCheck = -Double.infinity

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        finder = LandingFinder(configuration: configuration.finder)
        var strict = configuration.finder
        strict.minStrength *= configuration.unheardStrengthFactor
        strictFinder = LandingFinder(configuration: strict)
    }

    /// A shot heard at `time`, the moment of the sound.
    mutating func heard(at time: Double) {
        pending.append(time)
        pending.sort()
    }

    /// Takes back a sound that turned out to be the phone being handled.
    mutating func forget(heardAt time: Double) {
        pending.removeAll { $0 == time }
    }

    /// A frame of the target at `time`. Returns what it settles.
    mutating func add(_ image: GrayImage, at time: Double) -> [Event] {
        frames.append((time, image))
        var events = resolve(now: time, finishing: false)
        events += lookForUnheard(now: time)
        // Keep what the waiting sounds need, and the 3.2 s that a look for
        // unheard arrows reaches back.
        let keepFrom = min(time - 3.4, (pending.first ?? time) + configuration.before.lowerBound - 0.1)
        frames.removeAll { $0.time < keepFrom }
        return events
    }

    /// Judges the sounds still waiting when the recording stops, with the
    /// frames there are.
    mutating func finish() -> [Event] {
        resolve(now: .infinity, finishing: true)
    }

    private mutating func resolve(now: Double, finishing: Bool) -> [Event] {
        var events: [Event] = []
        while let time = pending.first {
            var end = time + configuration.after.upperBound
            if pending.count > 1 { end = min(end, pending[1] - 0.1) }
            guard finishing || now >= end else { break }
            pending.removeFirst()
            let beforeStart = max(time + configuration.before.lowerBound, lastJudged + configuration.after.lowerBound)
            let beforeEnd = time + configuration.before.upperBound
            let afterStart = time + configuration.after.lowerBound
            lastJudged = time
            let before = images(from: beforeStart, to: beforeEnd)
            let after = images(from: afterStart, to: end)
            let verdict = before.count >= configuration.minFrames && after.count >= configuration.minFrames
                ? finder.judge(before: before, between: images(inside: beforeEnd, afterStart), after: after)
                : .unknown
            switch verdict {
            case .landed(let landing):
                landings += 1
                events.append(.shot(time: time, landing: landing, heard: true))
            case .nothing where landings >= configuration.landingsToTrust:
                events.append(.dropped(time: time))
            case .nothing, .unknown:
                events.append(.shot(time: time, landing: nil, heard: true))
            }
            settledAfter = max(settledAfter, end)
        }
        return events
    }

    private mutating func lookForUnheard(now: Double) -> [Event] {
        guard now >= nextCheck else { return [] }
        nextCheck = now + configuration.checkEvery
        let beforeStart = now - 3.2, beforeEnd = now - 2.6, afterStart = now - 0.8
        guard landings >= configuration.landingsToTrust,
              pending.isEmpty,
              beforeStart >= settledAfter
        else { return [] }
        let before = images(from: beforeStart, to: beforeEnd)
        let between = frames.filter { $0.time > beforeEnd + 1e-6 && $0.time < afterStart - 1e-6 }
        let after = images(from: afterStart, to: now)
        guard before.count >= configuration.minFrames, after.count >= configuration.minFrames,
              case .landed(let landing) = strictFinder.judge(
                  before: before, between: between.map(\.image), after: after
              )
        else { return [] }
        landings += 1
        settledAfter = now
        // Arrows land about 0.4 s after the release in session1.
        let landed = landing.arrival < between.count ? between[landing.arrival].time : afterStart
        return [.shot(time: landed - 0.4, landing: landing, heard: false)]
    }

    private func images(from start: Double, to end: Double) -> [GrayImage] {
        frames.filter { $0.time >= start - 1e-6 && $0.time <= end + 1e-6 }.map(\.image)
    }

    /// Frames strictly between two times.
    private func images(inside start: Double, _ end: Double) -> [GrayImage] {
        frames.filter { $0.time > start + 1e-6 && $0.time < end - 1e-6 }.map(\.image)
    }
}
