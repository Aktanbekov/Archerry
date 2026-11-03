import Foundation

/// Where the target face sits in a session's picture, as the archer marked
/// it, and how big the face really is. Landings are only fractions of the
/// picture; this turns them into centimetres from the centre of the face.
///
/// One circle assumes the face is seen roughly head-on, as it is from
/// behind the archer. Filmed from the side, the face is an ellipse and the
/// offsets stretch.
public struct TargetMark: Codable, Hashable, Sendable {
    /// The centre of the face, in fractions of the upright picture: the
    /// space of `TrackedShot.landingX` and `landingY`.
    public var centerX: Double
    public var centerY: Double
    /// The face's radius as a fraction of the picture's height.
    public var radius: Double
    /// The picture's width over its height, so that a fraction across can
    /// be measured in heights.
    public var aspect: Double
    /// The face's diameter in centimetres when it was marked. Kept with the
    /// mark so that changing the setting later leaves old sessions alone.
    public var faceSizeCM: Double
    /// Shots the archer said were not arrows.
    public var excluded: [Int]

    public init(centerX: Double, centerY: Double, radius: Double, aspect: Double,
                faceSizeCM: Double, excluded: [Int] = []) {
        self.centerX = centerX
        self.centerY = centerY
        self.radius = radius
        self.aspect = aspect
        self.faceSizeCM = faceSizeCM
        self.excluded = excluded
    }

    public var faceRadiusCM: Double { faceSizeCM / 2 }

    /// A first guess for the archer to adjust: centred on the median
    /// landing, wide enough for most of them. Arrows cluster on the face,
    /// so the median sits on it even with a few strays.
    public static func around(_ shots: [TrackedShot], aspect: Double, faceSizeCM: Double) -> TargetMark {
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return 0.5 }
            let middle = sorted.count / 2
            return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        }
        let centerX = median(shots.map(\.landingX))
        let centerY = median(shots.map(\.landingY))
        let distances = shots.map { shot in
            let dx = (shot.landingX - centerX) * aspect, dy = shot.landingY - centerY
            return (dx * dx + dy * dy).squareRoot()
        }.sorted()
        let covering = distances.isEmpty ? 0 : distances[min(distances.count - 1, distances.count * 3 / 4)]
        return TargetMark(centerX: centerX, centerY: centerY, radius: min(max(covering * 1.2, 0.03), 0.5),
                          aspect: aspect, faceSizeCM: faceSizeCM)
    }

    /// Centimetres from the centre of the face, x to the right and y up,
    /// of a point in fractions of the picture.
    public func offsetCM(x: Double, y: Double) -> (x: Double, y: Double) {
        let scale = faceRadiusCM / max(radius, 1e-6)
        return ((x - centerX) * aspect * scale, -(y - centerY) * scale)
    }
}

/// How a session's arrows grouped on the face, measured from a `TargetMark`.
///
/// An arrow is a miss when it landed beyond the face's outer edge. Misses
/// are left out of the group size and its centre, so that one stray arrow
/// does not move the sight. The group size is the widest spread: the
/// distance between the two hits farthest apart.
///
/// The sight follows the arrow: a group low and right means moving the
/// sight down and right. Within `centred` of the middle of the face, as a
/// fraction of its diameter, an axis needs no correction.
public struct SessionGroup: Sendable {
    public struct Arrow: Hashable, Sendable {
        public var number: Int
        /// Centimetres from the centre of the face, to the right and up.
        public var x: Double
        public var y: Double
        public var isMiss: Bool
        /// The arrow was seen to stay where it landed, rather than its
        /// landing being projected from the end of its flight.
        public var landingSeen: Bool = true

        public var distance: Double { (x * x + y * y).squareRoot() }
    }

    public enum Vertical: Sendable { case up, down }
    public enum Horizontal: Sendable { case left, right }

    public static let centred = 0.025

    /// Every arrow counted: the shots less those the archer excluded.
    public let arrows: [Arrow]
    public let hits: [Arrow]
    /// The middle of the hits, in centimetres from the centre of the face.
    public let center: (x: Double, y: Double)?
    public let groupSize: Double?
    /// The two hits farthest apart, whose distance is the group size.
    public let widestPair: (Arrow, Arrow)?
    /// Which way to move the sight on each axis; nil when it is centred.
    public let vertical: Vertical?
    public let horizontal: Horizontal?

    public var misses: Int { arrows.count - hits.count }

    public init(shots: [TrackedShot], mark: TargetMark) {
        let excluded = Set(mark.excluded)
        arrows = shots.filter { !excluded.contains($0.number) }.map { shot in
            let offset = mark.offsetCM(x: shot.landingX, y: shot.landingY)
            let distance = (offset.x * offset.x + offset.y * offset.y).squareRoot()
            return Arrow(number: shot.number, x: offset.x, y: offset.y, isMiss: distance > mark.faceRadiusCM,
                         landingSeen: shot.landingSeen)
        }
        hits = arrows.filter { !$0.isMiss }

        var widest: (size: Double, pair: (Arrow, Arrow))?
        for (index, a) in hits.enumerated() {
            for b in hits[(index + 1)...] {
                let dx = a.x - b.x, dy = a.y - b.y
                let size = (dx * dx + dy * dy).squareRoot()
                if size > widest?.size ?? -1 { widest = (size, (a, b)) }
            }
        }
        groupSize = widest?.size
        widestPair = widest?.pair

        guard !hits.isEmpty else {
            center = nil
            vertical = nil
            horizontal = nil
            return
        }
        let count = Double(hits.count)
        let x = hits.reduce(0) { $0 + $1.x } / count
        let y = hits.reduce(0) { $0 + $1.y } / count
        center = (x, y)
        let deadZone = Self.centred * mark.faceSizeCM
        vertical = abs(y) <= deadZone ? nil : (y > 0 ? .up : .down)
        horizontal = abs(x) <= deadZone ? nil : (x > 0 ? .right : .left)
    }
}

// MARK: - Wording

extension SessionGroup {
    /// How an archer corrects for where the group sits: a sighted bow moves
    /// its sight towards the group; a bow shot without a sight aims away
    /// from it instead.
    public enum Correction: Sendable { case sight, aim }

    /// The correction as an instruction: "Move sight down and right", or
    /// "Aim a little higher and left". nil without hits; "Sight is centred"
    /// or "Aim is centred" when neither axis needs a change.
    public func instruction(for correction: Correction) -> String? {
        guard center != nil else { return nil }
        switch correction {
        case .sight:
            let moves = [vertical.map { $0 == .up ? "up" : "down" },
                         horizontal.map { $0 == .right ? "right" : "left" }].compactMap { $0 }
            return moves.isEmpty ? "Sight is centred" : "Move sight \(moves.joined(separator: " and "))"
        case .aim:
            // A group low and right needs aiming higher and to the left.
            let moves = [vertical.map { $0 == .up ? "lower" : "higher" },
                         horizontal.map { $0 == .right ? "left" : "right" }].compactMap { $0 }
            return moves.isEmpty ? "Aim is centred" : "Aim a little \(moves.joined(separator: " and "))"
        }
    }

    /// Decimal places worth showing for a measurement in whatever unit it
    /// is shown in: one below 10, none from 10 up. A landing found from a
    /// few pixels is not good to a millimetre on a big group.
    public static func fractionDigits(forDisplaying value: Double) -> Int {
        // Rounded to one place, 9.96 would read 10.0: show it as 10.
        (abs(value) * 10).rounded() / 10 < 10 ? 1 : 0
    }
}
