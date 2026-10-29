import AVFoundation
import Foundation

/// Sound as a hint for the tracker's results. A sound never makes a shot,
/// but a flight the tracker only just believed must have been heard.
///
/// A shot is weak when one of its first frames was faint (`weakAcquisition`)
/// or the arrow was seen in 4 frames or fewer. Most of the tracker's false
/// shots on session1 are weak. A weak shot is kept only if a release was
/// heard from `before` seconds before its first frame in flight to `after`
/// seconds after it. A strong shot is always kept.
///
/// Sound only counts against a shot when the recording shows that its
/// microphone hears releases: at least one strong shot was heard. A clip
/// with a single arrow never shows that, since the detector's bar stays high
/// until it has heard a shot. EX2 and EX4 hear nothing at all, and EX1 hears
/// its release 1.28 s before the arrow comes into view. So without this
/// condition the rule dropped all three example arrows.
///
/// Measured on session1 (42 real shots, 46 reported): it drops 13 weak shots
/// nobody heard, all of them false, and keeps all 28 real shots found.
public enum SoundHint {
    public static let before = 1.2
    public static let after = 0.3
    public static let fewestStrongPoints = 5

    public static func isWeak(_ shot: TrackedShot) -> Bool {
        shot.weakAcquisition || shot.path.count < fewestStrongPoints
    }

    /// The first sound heard in the shot's window, if any.
    public static func heard(_ shot: TrackedShot, in sounds: [Double]) -> Double? {
        sounds.first { shot.startTime - before <= $0 && $0 <= shot.startTime + after }
    }

    /// Whether these sounds can speak against a shot at all: some strong
    /// shot was heard.
    public static func applies(to shots: [TrackedShot], sounds: [Double]) -> Bool {
        shots.contains { !isWeak($0) && heard($0, in: sounds) != nil }
    }

    /// The shots the rule keeps, with their numbers unchanged and `heardAt`
    /// set.
    public static func kept(_ shots: [TrackedShot], sounds: [Double]) -> [TrackedShot] {
        let vetoes = applies(to: shots, sounds: sounds)
        return shots.compactMap { shot in
            var shot = shot
            shot.heardAt = heard(shot, in: sounds)
            return !vetoes || !isWeak(shot) || shot.heardAt != nil ? shot : nil
        }
    }

    /// The shots the rule keeps, numbered again from 1.
    public static func apply(to shots: [TrackedShot], sounds: [Double]) -> [TrackedShot] {
        kept(shots, sounds: sounds).enumerated().map { index, shot in
            var shot = shot
            shot.number = index + 1
            return shot
        }
    }
}

extension ShotSoundDetector {
    /// The releases heard in a file's sound track, in seconds on its clock.
    /// A file without sound gives none.
    public static func sounds(in asset: AVAsset, configuration: Configuration = Configuration()) async throws -> [Double] {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { reader.cancelReading() }

        var detector: ShotSoundDetector?
        var samples: [Float] = []
        var heard: [Double] = []
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let rate = AudioSamples.mono(from: buffer, into: &samples) else { continue }
            if detector == nil { detector = ShotSoundDetector(sampleRate: rate, configuration: configuration) }
            let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            heard += samples.withUnsafeBufferPointer { detector!.process($0, at: time) }
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return heard
    }
}
