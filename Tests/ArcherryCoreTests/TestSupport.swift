import XCTest
@testable import ArcherryCore

/// Shared fixtures and helpers.
enum Fixtures {
    /// A 1080p frame with a 60-degree vertical field of view: fy works out at
    /// about 935 px, so one pixel is a bit over a milliradian.
    static let intrinsics = CameraIntrinsics(
        verticalFieldOfView: .degrees(60), width: 1920, height: 1080
    )

    /// Phone on a stand at the shooting line: lens 1.5 m up, facing north,
    /// tilted 6 degrees down so the ground fills the lower half of the frame.
    static let pose = CameraPose(height: 1.5, heading: .degrees(0), pitch: .degrees(-6))
}

/// Project a world-frame point into the image, the inverse of what
/// `GroundPlaneSolver` does. Lets a test start from a known ground position,
/// turn it into the pixel the archer would have tapped, and check the solver
/// gets back where it started.
func projectWorldPoint(_ point: Vec3,
                       pose: CameraPose,
                       intrinsics: CameraIntrinsics) -> PixelPoint? {
    let toPoint = point - pose.position
    let camera = pose.cameraDirection(fromWorld: toPoint)
    return intrinsics.project(camera)
}

/// Deterministic pseudo-random bytes, so image tests are reproducible.
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64 = 0x9E3779B97F4A7C15) {
        state = seed
    }

    mutating func nextByte() -> UInt8 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return UInt8((state >> 33) & 0xFF)
    }

    mutating func nextUnit() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double((state >> 11) & 0xFFFFFFFF) / Double(0xFFFFFFFF)
    }
}

/// A frame of reproducible noise, textured enough for motion search to lock onto.
func makeTexturedFrame(width: Int, height: Int, seed: UInt64 = 42) -> GrayFrame {
    var rng = SeededRandom(seed: seed)
    var pixels = [UInt8](repeating: 0, count: width * height)
    for i in 0..<pixels.count {
        pixels[i] = rng.nextByte()
    }
    return GrayFrame(width: width, height: height, pixels: pixels)
}

/// Copy of `frame` translated right and down by the given whole-pixel amounts.
/// Pixels shifted in from outside are left black; the motion estimator only
/// scores the overlapping region, so they do not affect the result.
func shiftFrame(_ frame: GrayFrame, byX dx: Int, byY dy: Int) -> GrayFrame {
    var out = GrayFrame(width: frame.width, height: frame.height, fill: 0)
    for y in 0..<frame.height {
        let sourceY = y - dy
        guard sourceY >= 0, sourceY < frame.height else { continue }
        for x in 0..<frame.width {
            let sourceX = x - dx
            guard sourceX >= 0, sourceX < frame.width else { continue }
            out[x, y] = frame[sourceX, sourceY]
        }
    }
    return out
}

/// Build a mono buffer with sharp broadband clicks at the given times, over a
/// bed of low-level noise. Stands in for a session recording.
func makeClickTrack(durationSeconds: Double,
                    sampleRate: Double,
                    clicks: [(time: Double, amplitude: Float)],
                    clickDuration: Double = 0.005,
                    noiseAmplitude: Float = 0.001,
                    seed: UInt64 = 7) -> [Float] {
    var rng = SeededRandom(seed: seed)
    let count = Int(durationSeconds * sampleRate)
    var samples = [Float](repeating: 0, count: count)
    for i in 0..<count {
        samples[i] = Float(rng.nextUnit() * 2 - 1) * noiseAmplitude
    }
    let clickSamples = Int(clickDuration * sampleRate)
    for click in clicks {
        let start = Int(click.time * sampleRate)
        for j in 0..<clickSamples {
            let index = start + j
            guard index < count else { break }
            // Alternate sign so the burst is concentrated at high frequency and
            // survives the detector's high-pass.
            samples[index] += (j % 2 == 0 ? click.amplitude : -click.amplitude)
        }
    }
    return samples
}
