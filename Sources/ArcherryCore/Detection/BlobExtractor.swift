import Foundation

/// A connected region of a mask, described by the ellipse that matches its
/// second moments.
public struct Blob: Equatable, Sendable {
    /// Number of pixels in the region.
    public var pixelCount: Int
    /// Centre of mass, in pixels.
    public var centroid: PixelPoint
    public var minX: Int
    public var minY: Int
    public var maxX: Int
    public var maxY: Int
    /// Length of the equivalent ellipse's long axis, in pixels.
    public var majorAxisLength: Double
    /// Length of its short axis, in pixels.
    public var minorAxisLength: Double
    /// Orientation of the long axis in image space, measured from the `+x` axis.
    public var orientation: Angle

    public init(pixelCount: Int, centroid: PixelPoint,
                minX: Int, minY: Int, maxX: Int, maxY: Int,
                majorAxisLength: Double, minorAxisLength: Double, orientation: Angle) {
        self.pixelCount = pixelCount
        self.centroid = centroid
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
        self.majorAxisLength = majorAxisLength
        self.minorAxisLength = minorAxisLength
        self.orientation = orientation
    }

    /// Long axis over short axis. For a rectangle this is very nearly its aspect
    /// ratio, which is the property that separates an arrow from everything else:
    /// a fletched shaft crossing the frame leaves a streak with an elongation in
    /// the tens, while a bird, a leaf or a lighting change leaves a blob near 1.
    public var elongation: Double {
        minorAxisLength > 1e-9 ? majorAxisLength / minorAxisLength : .infinity
    }

    public var boundingBoxWidth: Int { maxX - minX + 1 }
    public var boundingBoxHeight: Int { maxY - minY + 1 }
}

/// Finds connected regions in a mask.
///
/// Phase 2 groundwork. The auto-detection pipeline is meant to run
/// `BackgroundModel` to get a foreground mask, this to turn the mask into
/// candidate shapes, and an elongation filter to keep the ones shaped like an
/// arrow streak. Linking those candidates into a flight track across frames is
/// deliberately not written yet — that part needs real footage to tune against,
/// and until then the app relies on the archer tapping the arrow by hand.
public struct BlobExtractor: Sendable {

    /// Ignore regions smaller than this, which are almost always sensor noise.
    public var minimumPixelCount: Int
    /// Whether diagonal neighbours join a region. A thin diagonal streak breaks
    /// into fragments under 4-connectivity, so this defaults on.
    public var useEightConnectivity: Bool

    public init(minimumPixelCount: Int = 6, useEightConnectivity: Bool = true) {
        self.minimumPixelCount = minimumPixelCount
        self.useEightConnectivity = useEightConnectivity
    }

    public func extract(from mask: BinaryMask) -> [Blob] {
        let width = mask.width
        let height = mask.height
        guard width > 0, height > 0 else { return [] }

        var visited = [Bool](repeating: false, count: width * height)
        var blobs: [Blob] = []
        var stack: [Int] = []

        let neighbourOffsets: [(Int, Int)] = useEightConnectivity
            ? [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)]
            : [(0, -1), (-1, 0), (1, 0), (0, 1)]

        for startIndex in 0..<(width * height) {
            guard mask.values[startIndex], !visited[startIndex] else { continue }

            stack.removeAll(keepingCapacity: true)
            stack.append(startIndex)
            visited[startIndex] = true

            var members: [Int] = []
            while let index = stack.popLast() {
                members.append(index)
                let x = index % width
                let y = index / width
                for (dx, dy) in neighbourOffsets {
                    let nx = x + dx
                    let ny = y + dy
                    guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                    let neighbour = ny * width + nx
                    guard mask.values[neighbour], !visited[neighbour] else { continue }
                    visited[neighbour] = true
                    stack.append(neighbour)
                }
            }

            guard members.count >= minimumPixelCount else { continue }
            blobs.append(makeBlob(members: members, width: width))
        }

        return blobs.sorted { $0.pixelCount > $1.pixelCount }
    }

    /// Regions shaped like an arrow streak: long, thin, and big enough to be real.
    public func extractStreakCandidates(from mask: BinaryMask,
                                        minimumElongation: Double = 4.0,
                                        minimumLength: Double = 12.0) -> [Blob] {
        extract(from: mask).filter {
            $0.elongation >= minimumElongation && $0.majorAxisLength >= minimumLength
        }
    }

    private func makeBlob(members: [Int], width: Int) -> Blob {
        let n = Double(members.count)
        var sumX = 0.0, sumY = 0.0
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min

        for index in members {
            let x = index % width
            let y = index / width
            sumX += Double(x)
            sumY += Double(y)
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }

        let meanX = sumX / n
        let meanY = sumY / n

        var mu20 = 0.0, mu02 = 0.0, mu11 = 0.0
        for index in members {
            let dx = Double(index % width) - meanX
            let dy = Double(index / width) - meanY
            mu20 += dx * dx
            mu02 += dy * dy
            mu11 += dx * dy
        }
        mu20 /= n
        mu02 /= n
        mu11 /= n

        // Eigenvalues of the 2x2 covariance matrix give the equivalent ellipse.
        // The 1/12 term is the variance a single pixel contributes as a unit
        // square; adding it keeps a one-pixel-wide line from reporting a zero
        // minor axis and an infinite elongation.
        let commonTerm = (((mu20 - mu02) * (mu20 - mu02)) + 4 * mu11 * mu11).squareRoot()
        let lambda1 = max(0, (mu20 + mu02 + commonTerm) / 2) + 1.0 / 12.0
        let lambda2 = max(0, (mu20 + mu02 - commonTerm) / 2) + 1.0 / 12.0

        // Axis lengths of the ellipse with the same second moments. For a
        // rectangle of length L this comes out at very nearly L.
        let major = 2 * (3 * lambda1).squareRoot()
        let minor = 2 * (3 * lambda2).squareRoot()
        let orientation = Angle(radians: 0.5 * atan2(2 * mu11, mu20 - mu02))

        return Blob(pixelCount: members.count,
                    centroid: PixelPoint(x: meanX, y: meanY),
                    minX: minX, minY: minY, maxX: maxX, maxY: maxY,
                    majorAxisLength: major,
                    minorAxisLength: minor,
                    orientation: orientation)
    }
}
