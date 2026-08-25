import Foundation

/// A running model of the static scene, for pulling a moving arrow out of it.
///
/// With the phone clamped to a stand — the setup this works best with — the range
/// is motionless from frame to frame and an arrow in flight is the only thing
/// that changes. An exponential moving average of the recent past is therefore a
/// good background, and anything that differs from it by more than a threshold is
/// a candidate.
///
/// Two knobs matter. `learningRate` must be fast enough to absorb a drifting
/// cloud shadow but slow enough not to swallow the arrow: at 120 fps, 0.05 forgets
/// over roughly a fifth of a second, which is far longer than an arrow spends in
/// any one part of the frame. And the model must not be updated during the frames
/// being searched, or the arrow trains itself into the background — hence
/// `update` and `foreground` being separate calls.
public struct BackgroundModel: Sendable {
    public let width: Int
    public let height: Int
    /// The background estimate, one float per pixel.
    public private(set) var background: [Double]
    /// How fast the background forgets, in `(0, 1]`.
    public var learningRate: Double
    private var initialized = false

    public init(width: Int, height: Int, learningRate: Double = 0.05) {
        self.width = width
        self.height = height
        self.learningRate = learningRate
        self.background = [Double](repeating: 0, count: width * height)
    }

    /// Seed the background from a frame, discarding any previous history.
    public mutating func reset(to frame: GrayFrame) {
        precondition(frame.width == width && frame.height == height, "frame size mismatch")
        for i in 0..<background.count {
            background[i] = Double(frame.pixels[i])
        }
        initialized = true
    }

    /// Fold a frame into the background estimate.
    public mutating func update(with frame: GrayFrame) {
        precondition(frame.width == width && frame.height == height, "frame size mismatch")
        guard initialized else {
            reset(to: frame)
            return
        }
        let a = learningRate
        let b = 1 - a
        for i in 0..<background.count {
            background[i] = b * background[i] + a * Double(frame.pixels[i])
        }
    }

    /// Pixels that differ from the background by more than `threshold` levels.
    ///
    /// An arrow is not necessarily brighter than what it passes in front of, so
    /// the comparison is on absolute difference rather than a signed one.
    public func foreground(in frame: GrayFrame, threshold: Double = 18) -> BinaryMask {
        precondition(frame.width == width && frame.height == height, "frame size mismatch")
        var mask = BinaryMask(width: width, height: height)
        guard initialized else { return mask }
        for i in 0..<background.count {
            mask.values[i] = abs(Double(frame.pixels[i]) - background[i]) > threshold
        }
        return mask
    }

    /// The background as a viewable frame, for debugging overlays.
    public func backgroundFrame() -> GrayFrame {
        var pixels = [UInt8](repeating: 0, count: background.count)
        for i in 0..<background.count {
            pixels[i] = UInt8(max(0, min(255, background[i].rounded())))
        }
        return GrayFrame(width: width, height: height, pixels: pixels)
    }
}
