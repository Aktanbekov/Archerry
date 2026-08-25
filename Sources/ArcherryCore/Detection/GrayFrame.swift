import Foundation

/// A single-channel 8-bit image.
///
/// Deliberately a plain buffer rather than a `CVPixelBuffer` or `CGImage`, so
/// everything in `Detection` stays testable off-device and away from Apple
/// frameworks. The iOS layer converts a captured frame's luma plane into one of
/// these before handing it over.
public struct GrayFrame: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height, "pixel buffer does not match dimensions")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.init(width: width, height: height,
                  pixels: [UInt8](repeating: fill, count: width * height))
    }

    public var count: Int { width * height }

    public subscript(x: Int, y: Int) -> UInt8 {
        get { pixels[y * width + x] }
        set { pixels[y * width + x] = newValue }
    }

    public func contains(x: Int, y: Int) -> Bool {
        x >= 0 && x < width && y >= 0 && y < height
    }

    /// Nearest-neighbour downsample to at most `maxWidth` by `maxHeight`.
    /// Used to make global-motion estimation cheap.
    public func downsampled(maxWidth: Int, maxHeight: Int) -> GrayFrame {
        let step = max(1, max(width / max(1, maxWidth), height / max(1, maxHeight)))
        let newWidth = max(1, width / step)
        let newHeight = max(1, height / step)
        var out = [UInt8](repeating: 0, count: newWidth * newHeight)
        for y in 0..<newHeight {
            let sy = min(height - 1, y * step)
            for x in 0..<newWidth {
                let sx = min(width - 1, x * step)
                out[y * newWidth + x] = pixels[sy * width + sx]
            }
        }
        return GrayFrame(width: newWidth, height: newHeight, pixels: out)
    }
}

/// A boolean image, as produced by thresholding a difference.
public struct BinaryMask: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var values: [Bool]

    public init(width: Int, height: Int, values: [Bool]) {
        precondition(values.count == width * height, "mask does not match dimensions")
        self.width = width
        self.height = height
        self.values = values
    }

    public init(width: Int, height: Int) {
        self.init(width: width, height: height,
                  values: [Bool](repeating: false, count: width * height))
    }

    public subscript(x: Int, y: Int) -> Bool {
        get { values[y * width + x] }
        set { values[y * width + x] = newValue }
    }

    /// Number of set pixels.
    public var setCount: Int {
        values.reduce(0) { $0 + ($1 ? 1 : 0) }
    }
}
