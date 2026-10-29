import Foundation

/// An 8-bit grayscale picture, stored row by row: what `LandingFinder`
/// compares. Pure Swift, so it runs outside the app as well.
struct GrayImage {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(width > 0 && height > 0 && pixels.count == width * height)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Averages a region of an 8-bit plane — a camera frame's luma — down
    /// by a whole factor: each pixel is the mean of a `factor` × `factor`
    /// block. Averaging keeps a thin shaft that point sampling would drop.
    init(
        plane: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        x: Int, y: Int, width regionWidth: Int, height regionHeight: Int,
        factor: Int
    ) {
        let factor = max(1, factor)
        let outWidth = max(1, regionWidth / factor)
        let outHeight = max(1, regionHeight / factor)
        var out = [UInt8](repeating: 0, count: outWidth * outHeight)
        let area = factor * factor
        var sums = [Int](repeating: 0, count: outWidth)
        for oy in 0..<outHeight {
            for index in sums.indices { sums[index] = 0 }
            for dy in 0..<factor {
                let row = plane + (y + oy * factor + dy) * bytesPerRow + x
                for ox in 0..<outWidth {
                    let start = ox * factor
                    var sum = 0
                    for dx in 0..<factor { sum += Int(row[start + dx]) }
                    sums[ox] += sum
                }
            }
            for ox in 0..<outWidth {
                out[oy * outWidth + ox] = UInt8(sums[ox] / area)
            }
        }
        self.init(width: outWidth, height: outHeight, pixels: out)
    }

    /// The same for a plane of 16-bit samples, such as the 10-bit luma of
    /// HDR video, which sits in the high bits: its top 8 bits are kept.
    init(
        plane16 plane: UnsafePointer<UInt16>,
        bytesPerRow: Int,
        x: Int, y: Int, width regionWidth: Int, height regionHeight: Int,
        factor: Int
    ) {
        let factor = max(1, factor)
        let stride = bytesPerRow / 2
        let outWidth = max(1, regionWidth / factor)
        let outHeight = max(1, regionHeight / factor)
        var out = [UInt8](repeating: 0, count: outWidth * outHeight)
        let area = factor * factor
        var sums = [Int](repeating: 0, count: outWidth)
        for oy in 0..<outHeight {
            for index in sums.indices { sums[index] = 0 }
            for dy in 0..<factor {
                let row = plane + (y + oy * factor + dy) * stride + x
                for ox in 0..<outWidth {
                    let start = ox * factor
                    var sum = 0
                    for dx in 0..<factor { sum += Int(row[start + dx] >> 8) }
                    sums[ox] += sum
                }
            }
            for ox in 0..<outWidth {
                out[oy * outWidth + ox] = UInt8(sums[ox] / area)
            }
        }
        self.init(width: outWidth, height: outHeight, pixels: out)
    }
}
