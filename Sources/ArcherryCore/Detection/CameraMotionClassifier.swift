import Foundation

/// How the camera was being held while a pair of frames was captured.
public enum CameraMountState: String, Codable, Sendable {
    /// The scene is motionless between frames. Background subtraction is valid and
    /// the arrow can be pulled straight out of a frame difference.
    case fixed
    /// The camera drifted slightly — a tripod in wind, or a very steady hand. The
    /// estimated shift should be compensated before differencing.
    case drifting
    /// The camera is being held and moved. Plain background subtraction will light
    /// up the whole frame; the app should fall back to asking the archer to mark
    /// the arrow by hand.
    case handheld
}

/// The result of comparing two frames for global motion.
public struct CameraMotionEstimate: Equatable, Sendable {
    /// Best-fitting whole-pixel shift, in the coordinates of the full-size frame.
    public var shiftX: Double
    public var shiftY: Double
    /// Mean absolute difference left over once that shift is applied, in grey
    /// levels. A high residual after alignment means something in the scene moved,
    /// not the camera.
    public var residual: Double
    /// Mean absolute difference with no shift applied, for comparison.
    public var unalignedResidual: Double
    public var state: CameraMountState

    public init(shiftX: Double, shiftY: Double, residual: Double,
                unalignedResidual: Double, state: CameraMountState) {
        self.shiftX = shiftX
        self.shiftY = shiftY
        self.residual = residual
        self.unalignedResidual = unalignedResidual
        self.state = state
    }

    public var shiftMagnitude: Double {
        (shiftX * shiftX + shiftY * shiftY).squareRoot()
    }
}

/// Decides whether the camera is holding still.
///
/// This is what lets the app adapt to how the phone is being carried rather than
/// making the archer declare it. On a stand it can run the frame-differencing
/// path; in someone's hands it knows not to, and asks for a tap instead of
/// producing confident nonsense.
///
/// The estimate is a brute-force search for the whole-pixel shift that best lines
/// two frames up, run on a heavily downsampled copy so the cost stays trivial.
/// That only models translation — a pan or a rotation shows up as a high residual
/// after alignment rather than as a shift, which is exactly the signal wanted.
public struct CameraMotionClassifier: Sendable {

    /// Frames are downsampled to about this width before searching.
    public var analysisWidth: Int
    /// Half-width of the shift search, in downsampled pixels.
    public var searchRadius: Int
    /// Shift below this many full-size pixels counts as motionless.
    public var fixedShiftThreshold: Double
    /// Shift below this many full-size pixels counts as drift rather than handheld.
    public var driftShiftThreshold: Double
    /// Residual after alignment above this many grey levels means handheld.
    public var residualThreshold: Double

    public init(analysisWidth: Int = 96,
                searchRadius: Int = 6,
                fixedShiftThreshold: Double = 1.5,
                driftShiftThreshold: Double = 8.0,
                residualThreshold: Double = 12.0) {
        self.analysisWidth = analysisWidth
        self.searchRadius = searchRadius
        self.fixedShiftThreshold = fixedShiftThreshold
        self.driftShiftThreshold = driftShiftThreshold
        self.residualThreshold = residualThreshold
    }

    public func estimate(from previous: GrayFrame, to current: GrayFrame) -> CameraMotionEstimate? {
        guard previous.width == current.width, previous.height == current.height else { return nil }
        guard previous.width > 0, previous.height > 0 else { return nil }

        let analysisHeight = max(1, analysisWidth * previous.height / max(1, previous.width))
        let a = previous.downsampled(maxWidth: analysisWidth, maxHeight: analysisHeight)
        let b = current.downsampled(maxWidth: analysisWidth, maxHeight: analysisHeight)
        guard a.width == b.width, a.height == b.height else { return nil }

        // Full-size pixels per downsampled pixel, so shifts come back in the
        // caller's coordinates rather than the analysis ones.
        let scale = Double(previous.width) / Double(a.width)

        var bestScore = Double.infinity
        var bestDX = 0
        var bestDY = 0
        var zeroShiftScore = Double.infinity

        let radius = max(0, min(searchRadius, min(a.width, a.height) / 3))
        for dy in -radius...radius {
            for dx in -radius...radius {
                guard let score = meanAbsoluteDifference(a, b, shiftX: dx, shiftY: dy) else { continue }
                if dx == 0 && dy == 0 {
                    zeroShiftScore = score
                }
                if score < bestScore {
                    bestScore = score
                    bestDX = dx
                    bestDY = dy
                }
            }
        }

        guard bestScore.isFinite else { return nil }

        let shiftX = Double(bestDX) * scale
        let shiftY = Double(bestDY) * scale
        let magnitude = (shiftX * shiftX + shiftY * shiftY).squareRoot()

        let state: CameraMountState
        if bestScore > residualThreshold {
            state = .handheld
        } else if magnitude <= fixedShiftThreshold {
            state = .fixed
        } else if magnitude <= driftShiftThreshold {
            state = .drifting
        } else {
            state = .handheld
        }

        return CameraMotionEstimate(shiftX: shiftX,
                                    shiftY: shiftY,
                                    residual: bestScore,
                                    unalignedResidual: zeroShiftScore.isFinite ? zeroShiftScore : bestScore,
                                    state: state)
    }

    /// Mean absolute difference over the region where the two frames overlap once
    /// `b` is shifted by the given amount. `nil` if the overlap is too small to
    /// mean anything.
    private func meanAbsoluteDifference(_ a: GrayFrame, _ b: GrayFrame,
                                        shiftX: Int, shiftY: Int) -> Double? {
        let xStart = max(0, -shiftX)
        let xEnd = min(a.width, a.width - shiftX)
        let yStart = max(0, -shiftY)
        let yEnd = min(a.height, a.height - shiftY)
        guard xEnd - xStart > 2, yEnd - yStart > 2 else { return nil }

        var sum = 0.0
        var count = 0
        for y in yStart..<yEnd {
            let rowA = y * a.width
            let rowB = (y + shiftY) * b.width
            for x in xStart..<xEnd {
                let diff = Int(a.pixels[rowA + x]) - Int(b.pixels[rowB + x + shiftX])
                sum += Double(abs(diff))
                count += 1
            }
        }
        guard count > 0 else { return nil }
        return sum / Double(count)
    }
}
