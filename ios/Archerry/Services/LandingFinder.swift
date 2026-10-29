import Foundation

/// Finds the arrow that arrived in a run of frames of one view: some from
/// before a shot, every one after those, and some from after the arrow has
/// settled.
///
/// Every frame is first lined up with the view before the shot: a phone on
/// a tripod still drifts a pixel or two, and one held in the hand far more.
/// Then a pixel counts as changed only if, in every frame after the shot, it
/// differs from the view before by more than it ever varied before, plus a
/// margin. Leaves and grass that flicker in the wind varied before the shot
/// as well, so they drop out. A landed arrow is in every frame after and in
/// none before. Arrows already in the target are in both, and drop out too.
///
/// What is left is grouped into connected blobs. An arrow's blob is small
/// and brings new edges into the view, rather than taking them away as an
/// arrow pulled out or someone walking off does. It also arrives all at
/// once: in the frames between, it is absent until one frame and there from
/// the next, bar a few frames of quivering. A shadow creeping over, or
/// someone moving about, comes and goes or builds up gradually. On real
/// footage, a small change that stays for a few seconds turned up in about
/// one window in four without any arrow; this test left one in twenty. The
/// strongest blob that passes is the arrow. Of a long thin blob's two ends,
/// the thinner is taken as the tip, because the fletching makes the other
/// end wider.
///
/// Pure Swift with no framework dependencies, so it can be checked against
/// recorded video outside the app.
struct LandingFinder {
    struct Configuration {
        /// Largest camera drift that is lined up, in pixels of the frames
        /// given. Beyond it the views are not comparable.
        var maxShift = 12
        /// Gray levels a pixel must differ by, beyond the most it varied
        /// before the shot.
        var margin: Float = 10
        /// Smallest arrow, in pixels, and largest, as a fraction of the frame.
        var minArea = 4
        var maxAreaFraction = 0.02
        /// A change over more of the frame than this is not one arrow:
        /// someone walked in front, or the light changed.
        var disturbedFraction = 0.04
        /// Least summed excess over the margin, in gray levels, for a blob
        /// to be an arrow.
        var minStrength: Float = 120
        /// Before it arrives, the blob may differ from the view before the
        /// shot by at most this fraction of how much it differs after.
        var quietFraction: Float = 0.35
        /// Once it has arrived and stopped quivering, at least this fraction.
        var staysFraction: Float = 0.6
        /// Frames of quivering allowed after it arrives.
        var settleFrames = 3
    }

    enum Verdict: Equatable {
        case landed(Landing)
        /// The view held steady and nothing arrived.
        case nothing
        /// The frames cannot be compared: the camera moved, or too much changed.
        case unknown
    }

    struct Landing: Equatable {
        /// The tip, in pixels of the frames given.
        var x: Double
        var y: Double
        /// Visible length of the shaft, in pixels.
        var length: Double
        /// Summed gray levels by which the blob stands out.
        var strength: Double
        /// The first of the frames between and after in which it is there.
        var arrival: Int
    }

    var configuration = Configuration()

    /// `before`: frames from before the shot. `between`: every frame from
    /// then until `after`, frames in which the arrow should have settled.
    func judge(before: [GrayImage], between: [GrayImage], after: [GrayImage]) -> Verdict {
        guard before.count >= 2, after.count >= 2 else { return .unknown }
        let width = before[0].width, height = before[0].height
        guard (before + between + after).allSatisfy({ $0.width == width && $0.height == height }) else {
            return .unknown
        }
        let border = configuration.maxShift + 1
        guard width > 4 * border, height > 4 * border else { return .unknown }

        // Line every frame up with the middle one before the shot.
        let reference = Pyramid(Plane.gradient(of: before[before.count / 2]))
        var aligned: [Plane] = []
        for image in before + between + after {
            guard let (dx, dy) = shift(of: Pyramid(Plane.gradient(of: image)), onto: reference) else {
                return .unknown
            }
            aligned.append(Plane(image).shifted(by: dx, dy))
        }
        let alignedBefore = Array(aligned[..<before.count])
        let alignedLater = Array(aligned[before.count...])
        let alignedAfter = Array(aligned[(before.count + between.count)...])

        let count = width * height
        var base = [Float](repeating: 0, count: count)
        var variation = [Float](repeating: 0, count: count)
        var change = [Float](repeating: 0, count: count)
        var afterMedian = [Float](repeating: 0, count: count)
        var scratch = [Float](repeating: 0, count: max(before.count, after.count))
        for index in 0..<count {
            for (k, plane) in alignedBefore.enumerated() { scratch[k] = plane.values[index] }
            let middle = Self.median(&scratch, count: alignedBefore.count)
            var most: Float = 0
            for plane in alignedBefore { most = max(most, abs(plane.values[index] - middle)) }
            var least = Float.greatestFiniteMagnitude
            for (k, plane) in alignedAfter.enumerated() {
                least = min(least, abs(plane.values[index] - middle))
                scratch[k] = plane.values[index]
            }
            base[index] = middle
            variation[index] = most
            change[index] = least
            afterMedian[index] = Self.median(&scratch, count: alignedAfter.count)
        }
        // Lined up to the nearest pixel, an edge can still be half a pixel
        // off; the neighbours' variation covers that.
        variation = Self.maximumFilter(variation, width: width, height: height)

        var excess = [Float](repeating: 0, count: count)
        var changed = 0
        for y in border..<(height - border) {
            for x in border..<(width - border) {
                let index = y * width + x
                let value = change[index] - variation[index] - configuration.margin
                if value > 0 {
                    excess[index] = value
                    changed += 1
                }
            }
        }
        let interior = (width - 2 * border) * (height - 2 * border)
        if Double(changed) > configuration.disturbedFraction * Double(interior) { return .unknown }
        guard changed > 0 else { return .nothing }

        let edgesBefore = Plane.gradient(of: Plane(width: width, height: height, values: base))
        let edgesAfter = Plane.gradient(of: Plane(width: width, height: height, values: afterMedian))
        let maxArea = max(configuration.minArea, Int(configuration.maxAreaFraction * Double(count)))
        var candidates: [(blob: Blob, strength: Float)] = []
        for blob in Self.blobs(in: excess, width: width, height: height) {
            guard blob.pixels.count >= configuration.minArea, blob.pixels.count <= maxArea else { continue }
            var strength: Float = 0
            var newEdges: Float = 0
            for index in blob.pixels {
                strength += excess[index]
                newEdges += edgesAfter.values[index] - edgesBefore.values[index]
            }
            guard strength >= configuration.minStrength, newEdges > 0 else { continue }
            candidates.append((blob, strength))
        }
        for (blob, strength) in candidates.sorted(by: { $0.strength > $1.strength }) {
            guard let arrival = arrival(of: blob, in: alignedLater, base: base, afterCount: alignedAfter.count)
            else { continue }
            let tip = blob.tip(width: width, height: height)
            return .landed(Landing(
                x: tip.x, y: tip.y, length: tip.length, strength: Double(strength), arrival: arrival
            ))
        }
        return .nothing
    }

    /// The frame in which the blob arrived, if it arrived all at once and
    /// stayed. `frames` are the frames between and after, lined up.
    private func arrival(of blob: Blob, in frames: [Plane], base: [Float], afterCount: Int) -> Int? {
        var profile: [Float] = []
        for plane in frames {
            var sum: Float = 0
            for index in blob.pixels { sum += abs(plane.values[index] - base[index]) }
            profile.append(sum / Float(blob.pixels.count))
        }
        var afterLevels = Array(profile.suffix(afterCount))
        let level = Self.median(&afterLevels, count: afterLevels.count)
        guard level > 0,
              let first = profile.firstIndex(where: { $0 >= 0.5 * level }),
              first < profile.count - configuration.settleFrames - 1,
              profile[..<first].allSatisfy({ $0 <= configuration.quietFraction * level }),
              profile[(first + configuration.settleFrames)...].allSatisfy({ $0 >= configuration.staysFraction * level })
        else { return nil }
        return first
    }

    // MARK: - Lining frames up

    /// The whole-pixel shift that carries `image` onto `reference`: the
    /// reference at (x, y) matches the image at (x + dx, y + dy). Found on
    /// edge strength rather than brightness, so the sun going in does not
    /// move it, coarse to fine from a quarter of the size.
    private func shift(of image: Pyramid, onto reference: Pyramid) -> (Int, Int)? {
        let levels = reference.levels.count
        var dx = 0, dy = 0
        for level in stride(from: levels - 1, through: 0, by: -1) {
            let scale = 1 << level
            let radius = level == levels - 1 ? (configuration.maxShift + scale - 1) / scale + 1 : 1
            (dx, dy) = Self.bestShift(
                reference.levels[level], image.levels[level],
                around: (dx, dy), radius: radius,
                border: (configuration.maxShift + scale - 1) / scale + 2
            )
            if level > 0 { dx *= 2; dy *= 2 }
        }
        guard abs(dx) <= configuration.maxShift, abs(dy) <= configuration.maxShift else { return nil }
        return (dx, dy)
    }

    private static func bestShift(
        _ reference: Plane, _ image: Plane,
        around centre: (Int, Int), radius: Int, border: Int
    ) -> (Int, Int) {
        let width = reference.width, height = reference.height
        let margin = border + radius + max(abs(centre.0), abs(centre.1))
        guard width > 2 * margin + 2, height > 2 * margin + 2 else { return centre }
        var best = centre
        var bestCost = Float.greatestFiniteMagnitude
        reference.values.withUnsafeBufferPointer { ref in
            image.values.withUnsafeBufferPointer { img in
                for dy in (centre.1 - radius)...(centre.1 + radius) {
                    for dx in (centre.0 - radius)...(centre.0 + radius) {
                        var cost: Float = 0
                        for y in margin..<(height - margin) {
                            let r = y * width
                            let i = (y + dy) * width + dx
                            for x in margin..<(width - margin) {
                                cost += abs(ref[r + x] - img[i + x])
                            }
                        }
                        if cost < bestCost {
                            bestCost = cost
                            best = (dx, dy)
                        }
                    }
                }
            }
        }
        return best
    }

    // MARK: - Helpers

    private static func median(_ values: inout [Float], count: Int) -> Float {
        // Insertion sort: a handful of values per pixel.
        for i in 1..<max(1, count) {
            let value = values[i]
            var j = i - 1
            while j >= 0 && values[j] > value {
                values[j + 1] = values[j]
                j -= 1
            }
            values[j + 1] = value
        }
        return count % 2 == 1 ? values[count / 2] : (values[count / 2 - 1] + values[count / 2]) / 2
    }

    private static func maximumFilter(_ values: [Float], width: Int, height: Int) -> [Float] {
        var rows = values
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                var most = values[index]
                if x > 0 { most = max(most, values[index - 1]) }
                if x < width - 1 { most = max(most, values[index + 1]) }
                rows[index] = most
            }
        }
        var out = rows
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                var most = rows[index]
                if y > 0 { most = max(most, rows[index - width]) }
                if y < height - 1 { most = max(most, rows[index + width]) }
                out[index] = most
            }
        }
        return out
    }

    /// 8-connected groups of pixels with some excess.
    private static func blobs(in excess: [Float], width: Int, height: Int) -> [Blob] {
        var seen = [Bool](repeating: false, count: excess.count)
        var found: [Blob] = []
        var stack: [Int] = []
        for start in excess.indices where excess[start] > 0 && !seen[start] {
            var pixels: [Int] = []
            seen[start] = true
            stack.append(start)
            while let index = stack.popLast() {
                pixels.append(index)
                let x = index % width, y = index / width
                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(0, x - 1)...min(width - 1, x + 1) {
                        let neighbour = ny * width + nx
                        if excess[neighbour] > 0 && !seen[neighbour] {
                            seen[neighbour] = true
                            stack.append(neighbour)
                        }
                    }
                }
            }
            found.append(Blob(pixels: pixels))
        }
        return found
    }
}

/// A grayscale plane in floating point, for arithmetic.
private struct Plane {
    let width: Int
    let height: Int
    var values: [Float]

    init(width: Int, height: Int, values: [Float]) {
        self.width = width
        self.height = height
        self.values = values
    }

    init(_ image: GrayImage) {
        self.init(width: image.width, height: image.height, values: image.pixels.map(Float.init))
    }

    /// |d/dx| + |d/dy| by central differences; zero on the outer ring.
    static func gradient(of plane: Plane) -> Plane {
        let width = plane.width, height = plane.height
        var out = [Float](repeating: 0, count: width * height)
        let v = plane.values
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let index = y * width + x
                out[index] = abs(v[index + 1] - v[index - 1]) + abs(v[index + width] - v[index - width])
            }
        }
        return Plane(width: width, height: height, values: out)
    }

    static func gradient(of image: GrayImage) -> Plane {
        gradient(of: Plane(image))
    }

    /// Averaged down by two in each direction.
    func halved() -> Plane {
        let w = width / 2, h = height / 2
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = 2 * y * width + 2 * x
                out[y * w + x] = (values[i] + values[i + 1] + values[i + width] + values[i + width + 1]) / 4
            }
        }
        return Plane(width: w, height: h, values: out)
    }

    /// The plane moved so that (x, y) shows what was at (x + dx, y + dy);
    /// edges repeat.
    func shifted(by dx: Int, _ dy: Int) -> Plane {
        guard dx != 0 || dy != 0 else { return self }
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let sy = min(height - 1, max(0, y + dy))
            for x in 0..<width {
                let sx = min(width - 1, max(0, x + dx))
                out[y * width + x] = values[sy * width + sx]
            }
        }
        return Plane(width: width, height: height, values: out)
    }
}

/// Edge strength at full, half and quarter size.
private struct Pyramid {
    let levels: [Plane]

    init(_ plane: Plane) {
        var levels = [plane]
        while levels.count < 3, levels.last!.width >= 64, levels.last!.height >= 64 {
            levels.append(levels.last!.halved())
        }
        self.levels = levels
    }
}

/// A connected group of changed pixels, by index into the frame.
private struct Blob {
    let pixels: [Int]

    /// Where the arrow went in, and how long its visible shaft is.
    func tip(width: Int, height: Int) -> (x: Double, y: Double, length: Double) {
        let n = Double(pixels.count)
        var mx = 0.0, my = 0.0
        for index in pixels {
            mx += Double(index % width)
            my += Double(index / width)
        }
        mx /= n
        my /= n
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for index in pixels {
            let dx = Double(index % width) - mx, dy = Double(index / width) - my
            sxx += dx * dx
            syy += dy * dy
            sxy += dx * dy
        }
        sxx /= n
        syy /= n
        sxy /= n
        // Principal axis of the blob.
        let angle = 0.5 * atan2(2 * sxy, sxx - syy)
        let ux = cos(angle), uy = sin(angle)
        let spread = (sxx + syy) / 2
        let offset = ((sxx - syy) * (sxx - syy) / 4 + sxy * sxy).squareRoot()
        let major = (spread + offset).squareRoot(), minor = max(0, spread - offset).squareRoot()
        var low = Double.greatestFiniteMagnitude, high = -Double.greatestFiniteMagnitude
        for index in pixels {
            let t = (Double(index % width) - mx) * ux + (Double(index / width) - my) * uy
            low = min(low, t)
            high = max(high, t)
        }
        let length = high - low
        // A compact blob — an arrow seen end on — lands where it is.
        guard major >= 3 * max(minor, 0.5), length >= 4 else { return (mx, my, length) }
        let quarter = length / 4
        var lowCount = 0, highCount = 0
        for index in pixels {
            let t = (Double(index % width) - mx) * ux + (Double(index / width) - my) * uy
            if t < low + quarter { lowCount += 1 }
            if t > high - quarter { highCount += 1 }
        }
        let end: Double
        if abs(lowCount - highCount) * 5 > max(lowCount, highCount) {
            end = lowCount < highCount ? low : high
        } else {
            // No clear fletching: the end nearer the middle of the view.
            let lowDistance = hypot(mx + ux * low - Double(width) / 2, my + uy * low - Double(height) / 2)
            let highDistance = hypot(mx + ux * high - Double(width) / 2, my + uy * high - Double(height) / 2)
            end = lowDistance < highDistance ? low : high
        }
        return (mx + ux * end, my + uy * end, length)
    }
}
