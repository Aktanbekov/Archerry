import AVFoundation
import CoreGraphics
import CoreImage
import CoreText
import Foundation

/// A session's highlights as one video: for every arrow, a lead-in, its
/// flight slowed down with the path traced as it flies, the landing marked
/// where it stopped; then one frame holding every landing, numbered.
///
/// The same composition plays in the app (`playerItem()`) and exports to a
/// file (`export(to:)`), and the same code draws the marks for both, so what
/// is saved is what was watched.
public final class HighlightReel: @unchecked Sendable {
    public struct Segment: Sendable, Equatable {
        /// The shot this stretch shows, or nil for the closing summary.
        public var shotNumber: Int?
        public var start: Double
        public var duration: Double
    }

    /// How a stretch of the reel is cut from the source and drawn on.
    struct Piece {
        var shotNumber: Int?
        var sourceStart: Double
        var sourceDuration: Double
        /// Source seconds per reel second: 1 plays normally, 0.25 is 4x slow,
        /// 0 holds one frame.
        var rate: Double
        var withAudio: Bool
    }

    public static let leadIn = 1.0
    public static let tail = 1.2
    /// The flight plays this many times slower than life.
    public static let slowdown = 4.0
    public static let summaryHold = 3.0

    public let composition: AVComposition
    /// The composition's picture with the marks drawn on, by
    /// `HighlightCompositor`: for export and still images.
    public let videoComposition: AVVideoComposition
    public let segments: [Segment]
    public let duration: Double
    /// The upright picture size, which `drawOverlay` coordinates refer to.
    public let renderSize: CGSize
    private let instructions: [HighlightInstruction]

    /// Builds the reel. With no shots there is nothing to show, and this
    /// returns nil.
    public static func make(asset: AVAsset, shots: [TrackedShot]) async throws -> HighlightReel? {
        guard !shots.isEmpty,
              let sourceVideo = try await asset.loadTracks(withMediaType: .video).first
        else { return nil }
        let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first
        let (naturalSize, transform, frameRate) = try await sourceVideo.load(
            .naturalSize, .preferredTransform, .nominalFrameRate)
        let duration = try await asset.load(.duration).seconds
        let rotation = VideoTrackInfo.rotation(of: transform)
        let upright = rotation % 180 == 0 ? naturalSize : CGSize(width: naturalSize.height, height: naturalSize.width)
        let frameDuration = 1.0 / Double(frameRate > 0 ? frameRate : 30)

        let pieces = plan(shots: shots.sorted { $0.startTime < $1.startTime }, duration: duration,
                          frameDuration: frameDuration)

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return nil }
        // Plain playback (playerItem()) turns the picture upright from this;
        // the compositor reads untransformed frames and turns them itself.
        videoTrack.preferredTransform = transform
        let audioTrack = sourceAudio == nil ? nil : composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)

        var cursor = CMTime.zero
        var instructions: [HighlightInstruction] = []
        var segments: [Segment] = []
        let scale: CMTimeScale = 600
        for piece in pieces {
            let source = CMTimeRange(start: CMTime(seconds: piece.sourceStart, preferredTimescale: scale),
                                     duration: CMTime(seconds: piece.sourceDuration, preferredTimescale: scale))
            try videoTrack.insertTimeRange(source, of: sourceVideo, at: cursor)
            var length = source.duration
            if piece.rate != 1 {
                let seconds = piece.rate == 0 ? summaryHold : piece.sourceDuration / piece.rate
                length = CMTime(seconds: seconds, preferredTimescale: scale)
                videoTrack.scaleTimeRange(CMTimeRange(start: cursor, duration: source.duration), toDuration: length)
            }
            if let audioTrack {
                if piece.withAudio, piece.rate == 1, let sourceAudio {
                    try? audioTrack.insertTimeRange(source, of: sourceAudio, at: cursor)
                } else {
                    audioTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: length))
                }
            }
            let range = CMTimeRange(start: cursor, duration: length)
            instructions.append(HighlightInstruction(
                timeRange: range,
                trackID: videoTrack.trackID,
                piece: piece,
                shots: shots,
                rotation: rotation,
                renderSize: upright
            ))
            if let last = segments.last, last.shotNumber == piece.shotNumber {
                segments[segments.count - 1].duration += length.seconds
            } else {
                segments.append(Segment(shotNumber: piece.shotNumber, start: cursor.seconds, duration: length.seconds))
            }
            cursor = CMTimeAdd(cursor, length)
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = HighlightCompositor.self
        videoComposition.renderSize = upright
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.instructions = instructions
        return HighlightReel(composition: composition, videoComposition: videoComposition,
                             segments: segments, duration: cursor.seconds, renderSize: upright,
                             instructions: instructions)
    }

    private init(composition: AVComposition, videoComposition: AVVideoComposition,
                 segments: [Segment], duration: Double, renderSize: CGSize,
                 instructions: [HighlightInstruction]) {
        self.composition = composition
        self.videoComposition = videoComposition
        self.segments = segments
        self.duration = duration
        self.renderSize = renderSize
        self.instructions = instructions
    }

    /// Where each shot's stretch of the source goes, in order.
    static func plan(shots: [TrackedShot], duration: Double, frameDuration: Double) -> [Piece] {
        var pieces: [Piece] = []
        var covered = 0.0
        for shot in shots {
            let start = max(covered, max(0, shot.startTime - leadIn))
            let end = min(duration, max(shot.impactTime, shot.lastSeenTime) + tail)
            guard end - start >= frameDuration else { continue }
            let slowStart = min(max(start, shot.startTime - 0.2), end)
            let slowEnd = min(max(slowStart, shot.impactTime + 0.3), end)
            if slowStart - start >= frameDuration {
                pieces.append(Piece(shotNumber: shot.number, sourceStart: start,
                                    sourceDuration: slowStart - start, rate: 1, withAudio: true))
            }
            if slowEnd - slowStart >= frameDuration {
                pieces.append(Piece(shotNumber: shot.number, sourceStart: slowStart,
                                    sourceDuration: slowEnd - slowStart, rate: 1 / slowdown, withAudio: false))
            }
            if end - slowEnd >= frameDuration {
                pieces.append(Piece(shotNumber: shot.number, sourceStart: slowEnd,
                                    sourceDuration: end - slowEnd, rate: 1, withAudio: true))
            }
            covered = end
        }
        // The closing summary: the picture a second after the last arrow
        // landed, held, with every landing on it.
        if let last = shots.last {
            let still = min(max(0, last.impactTime + 1.0), max(0, duration - frameDuration))
            pieces.append(Piece(shotNumber: nil, sourceStart: still, sourceDuration: frameDuration,
                                rate: 0, withAudio: false))
        }
        return pieces
    }

    /// The reel to play, upright but without its marks: draw them over the
    /// picture with `drawOverlay(in:at:)` at the player's current time.
    ///
    /// Apps built with Xcode 27 cannot play a composition through a custom
    /// compositor: the item fails with AVFoundation error -11800 (underlying
    /// -12784), even for a compositor that only passes frames through
    /// (developer.apple.com/forums/thread/837179). Export and still images
    /// through the compositor still work.
    public func playerItem() -> AVPlayerItem {
        AVPlayerItem(asset: composition)
    }

    /// Draws the marks the reel shows `time` seconds in, as the compositor
    /// draws them on the exported picture. `cg` must be in picture
    /// coordinates: origin top left, y down, `renderSize` across.
    public func drawOverlay(in cg: CGContext, at time: Double) {
        let at = CMTime(seconds: max(0, time), preferredTimescale: 600)
        guard let instruction = instructions.last(where: { CMTimeCompare($0.timeRange.start, at) <= 0 })
            ?? instructions.first
        else { return }
        HighlightOverlay.draw(in: cg, size: renderSize, shots: instruction.shots,
                              shotNumber: instruction.piece.shotNumber,
                              time: instruction.sourceTime(at: at))
    }

    public func segment(forShot number: Int) -> Segment? {
        segments.first { $0.shotNumber == number }
    }

    /// The shot shown at `time` seconds into the reel, nil in the summary.
    public func shotNumber(at time: Double) -> Int? {
        segments.last { $0.start <= time + 1e-6 }?.shotNumber
    }

    public enum ExportFailure: Error {
        case cannotExport
        case failed(String)
    }

    /// Writes the reel to `url` as H.264 in an MPEG-4 file.
    public func export(to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        else { throw ExportFailure.cannotExport }
        session.videoComposition = videoComposition
        session.outputURL = url
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }
        guard session.status == .completed else {
            throw ExportFailure.failed(session.error?.localizedDescription ?? "export did not complete")
        }
    }
}

// MARK: - Composition instruction

final class HighlightInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    let trackID: CMPersistentTrackID
    let piece: HighlightReel.Piece
    let shots: [TrackedShot]
    let rotation: Int
    let renderSize: CGSize

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, piece: HighlightReel.Piece,
         shots: [TrackedShot], rotation: Int, renderSize: CGSize) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.requiredSourceTrackIDs = [NSNumber(value: trackID)]
        self.piece = piece
        self.shots = shots
        self.rotation = rotation
        self.renderSize = renderSize
    }

    /// The source time a reel time shows: what the overlay is drawn for.
    func sourceTime(at compositionTime: CMTime) -> Double {
        let offset = max(0, CMTimeSubtract(compositionTime, timeRange.start).seconds)
        return piece.sourceStart + offset * piece.rate
    }
}

// MARK: - Compositor

/// Turns each source frame upright and draws the overlays on it.
final class HighlightCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let renderQueue = DispatchQueue(label: "archerry.highlights.render")
    private let context = CIContext(options: [.cacheIntermediates: false])

    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        renderQueue.async {
            guard let instruction = request.videoCompositionInstruction as? HighlightInstruction,
                  let source = request.sourceFrame(byTrackID: instruction.trackID),
                  let output = request.renderContext.newPixelBuffer()
            else {
                request.finish(with: NSError(domain: "HighlightCompositor", code: 1))
                return
            }
            self.render(source: source, into: output, instruction: instruction,
                        time: instruction.sourceTime(at: request.compositionTime))
            request.finish(withComposedVideoFrame: output)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        renderQueue.sync {}
    }

    private func render(source: CVPixelBuffer, into output: CVPixelBuffer,
                        instruction: HighlightInstruction, time: Double) {
        let width = CVPixelBufferGetWidth(output), height = CVPixelBufferGetHeight(output)
        var image = CIImage(cvPixelBuffer: source).oriented(Self.orientation(forRotation: instruction.rotation))
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        if image.extent.width != CGFloat(width) || image.extent.height != CGFloat(height) {
            image = image.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / image.extent.width,
                                                            y: CGFloat(height) / image.extent.height))
        }
        context.render(image, to: output)

        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let base = CVPixelBufferGetBaseAddress(output),
              let cg = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                 bytesPerRow: CVPixelBufferGetBytesPerRow(output),
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                     | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        // Draw in picture coordinates: origin top left, y down.
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: 1, y: -1)
        HighlightOverlay.draw(in: cg, size: CGSize(width: width, height: height),
                              shots: instruction.shots, shotNumber: instruction.piece.shotNumber,
                              time: time)
    }

    static func orientation(forRotation rotation: Int) -> CGImagePropertyOrientation {
        switch rotation {
        case 90: return .right
        case 180: return .down
        case 270: return .left
        default: return .up
        }
    }
}

// MARK: - Drawing

/// The marks drawn over the picture. Coordinates are top-left based.
enum HighlightOverlay {
    static let pathColor = CGColor(red: 1.0, green: 0.84, blue: 0.16, alpha: 1)
    static let seenColor = CGColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1)
    static let estimatedColor = CGColor(red: 1.0, green: 0.58, blue: 0.0, alpha: 1)
    static let shadow = CGColor(red: 0, green: 0, blue: 0, alpha: 0.75)

    static func draw(in cg: CGContext, size: CGSize, shots: [TrackedShot], shotNumber: Int?, time: Double) {
        let unit = min(size.width, size.height) / 1080
        if let shotNumber {
            guard let shot = shots.first(where: { $0.number == shotNumber }) else { return }
            // Earlier arrows stay marked, small, so a group builds up.
            for other in shots where other.number < shotNumber {
                drawLanding(other, in: cg, size: size, unit: unit, compact: true)
            }
            drawFlight(shot, in: cg, size: size, unit: unit, time: time)
            if time >= shot.impactTime {
                drawLanding(shot, in: cg, size: size, unit: unit, compact: false)
            }
            drawCaption("SHOT \(shot.number) OF \(shots.count)", in: cg, size: size, unit: unit)
        } else {
            for shot in shots {
                drawLanding(shot, in: cg, size: size, unit: unit, compact: false)
            }
            drawCaption(shots.count == 1 ? "1 ARROW" : "\(shots.count) ARROWS", in: cg, size: size, unit: unit)
        }
    }

    static func point(_ x: Double, _ y: Double, _ size: CGSize) -> CGPoint {
        CGPoint(x: x * size.width, y: y * size.height)
    }

    /// The path flown so far, as a glowing line with the arrow's head on it.
    static func drawFlight(_ shot: TrackedShot, in cg: CGContext, size: CGSize, unit: CGFloat, time: Double) {
        let seen = shot.path.filter { $0.time <= time + 1e-3 }
        guard !seen.isEmpty else { return }
        var points = seen.map { point($0.x, $0.y, size) }
        // Once the arrow has gone, carry the line on to where it landed.
        if time >= shot.impactTime {
            points.append(point(shot.landingX, shot.landingY, size))
        }
        cg.saveGState()
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        if points.count > 1 {
            cg.setStrokeColor(shadow)
            cg.setLineWidth(9 * unit)
            cg.addLines(between: points)
            cg.strokePath()
            cg.setStrokeColor(pathColor)
            cg.setLineWidth(5 * unit)
            cg.addLines(between: points)
            cg.strokePath()
        }
        if time < shot.impactTime, let head = points.last {
            let r = 9 * unit
            cg.setFillColor(shadow)
            cg.fillEllipse(in: CGRect(x: head.x - r - 2 * unit, y: head.y - r - 2 * unit,
                                      width: 2 * (r + 2 * unit), height: 2 * (r + 2 * unit)))
            cg.setFillColor(pathColor)
            cg.fillEllipse(in: CGRect(x: head.x - r, y: head.y - r, width: 2 * r, height: 2 * r))
        }
        cg.restoreGState()
    }

    /// A ring where the arrow landed with its number beside it: red when it
    /// was seen to stay there, orange when projected from the flight.
    static func drawLanding(_ shot: TrackedShot, in cg: CGContext, size: CGSize, unit: CGFloat, compact: Bool) {
        let center = point(shot.landingX, shot.landingY, size)
        let color = shot.landingSeen ? seenColor : estimatedColor
        let r = (compact ? 11 : 18) * unit
        cg.saveGState()
        cg.setStrokeColor(shadow)
        cg.setLineWidth((compact ? 6 : 8) * unit)
        cg.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        cg.setStrokeColor(color)
        cg.setLineWidth((compact ? 3 : 4.5) * unit)
        cg.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        cg.setFillColor(color)
        let dot = 3.5 * unit
        cg.fillEllipse(in: CGRect(x: center.x - dot, y: center.y - dot, width: 2 * dot, height: 2 * dot))
        // The number sits in a disc up and to the right of the ring.
        let badge = (compact ? 13 : 19) * unit
        let badgeCenter = CGPoint(x: center.x + r + badge * 0.6, y: center.y - r - badge * 0.6)
        cg.setFillColor(shadow)
        cg.fillEllipse(in: CGRect(x: badgeCenter.x - badge - 2 * unit, y: badgeCenter.y - badge - 2 * unit,
                                  width: 2 * (badge + 2 * unit), height: 2 * (badge + 2 * unit)))
        cg.setFillColor(color)
        cg.fillEllipse(in: CGRect(x: badgeCenter.x - badge, y: badgeCenter.y - badge,
                                  width: 2 * badge, height: 2 * badge))
        drawText("\(shot.number)", at: badgeCenter, size: (compact ? 15 : 22) * unit,
                 color: CGColor(red: 1, green: 1, blue: 1, alpha: 1), in: cg)
        cg.restoreGState()
    }

    static func drawCaption(_ text: String, in cg: CGContext, size: CGSize, unit: CGFloat) {
        let height = 64 * unit
        cg.saveGState()
        cg.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
        cg.fill(CGRect(x: 0, y: 0, width: size.width, height: height))
        drawText(text, at: CGPoint(x: size.width / 2, y: height / 2), size: 30 * unit,
                 color: CGColor(red: 1, green: 1, blue: 1, alpha: 1), in: cg)
        cg.restoreGState()
    }

    /// Centred text, upright in the flipped context.
    static func drawText(_ text: String, at center: CGPoint, size: CGFloat, color: CGColor, in cg: CGContext) {
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        cg.saveGState()
        cg.translateBy(x: center.x - bounds.width / 2 - bounds.minX, y: center.y + bounds.height / 2 + bounds.minY)
        cg.scaleBy(x: 1, y: -1)
        cg.textPosition = .zero
        CTLineDraw(line, cg)
        cg.restoreGState()
    }
}
