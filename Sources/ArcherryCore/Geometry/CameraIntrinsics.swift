import Foundation

/// A point in image space, in pixels, origin at the top-left corner.
public struct PixelPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// The pinhole model of the capturing camera.
///
/// Camera coordinate convention (the usual computer-vision one):
/// `+x` right, `+y` down, `+z` forward along the optical axis.
///
/// No lens-distortion model is applied. On an iPhone wide lens the residual
/// radial distortion near the frame edge is on the order of a percent, which at
/// 50 m is a real error source; correcting it is a known follow-up, and marks
/// taken near the centre of the frame are meaningfully more accurate than marks
/// taken at the corners.
public struct CameraIntrinsics: Codable, Equatable, Sendable {
    /// Focal length in pixels, horizontal.
    public var fx: Double
    /// Focal length in pixels, vertical.
    public var fy: Double
    /// Principal point x, in pixels.
    public var cx: Double
    /// Principal point y, in pixels.
    public var cy: Double
    /// Image width in pixels.
    public var width: Double
    /// Image height in pixels.
    public var height: Double

    public init(fx: Double, fy: Double, cx: Double, cy: Double, width: Double, height: Double) {
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.width = width
        self.height = height
    }

    /// Build from the intrinsic matrix `AVCaptureDevice` publishes via
    /// `cameraCalibrationData` / the `kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix`
    /// attachment. This is the accurate path and should be preferred.
    public init(matrixFx: Double, matrixFy: Double, matrixCx: Double, matrixCy: Double,
                width: Double, height: Double) {
        self.init(fx: matrixFx, fy: matrixFy, cx: matrixCx, cy: matrixCy,
                  width: width, height: height)
    }

    /// Fallback for when the capture pipeline does not hand over an intrinsic
    /// matrix: derive focal lengths from the horizontal field of view, assuming
    /// square pixels and a centred principal point.
    public init(horizontalFieldOfView: Angle, width: Double, height: Double) {
        let f = (width / 2.0) / (horizontalFieldOfView / 2.0).tan
        self.init(fx: f, fy: f, cx: width / 2.0, cy: height / 2.0,
                  width: width, height: height)
    }

    /// Fallback keyed on the vertical field of view instead.
    public init(verticalFieldOfView: Angle, width: Double, height: Double) {
        let f = (height / 2.0) / (verticalFieldOfView / 2.0).tan
        self.init(fx: f, fy: f, cx: width / 2.0, cy: height / 2.0,
                  width: width, height: height)
    }

    /// Unit ray through a pixel, in camera coordinates.
    public func ray(for pixel: PixelPoint) -> Vec3 {
        let v = Vec3((pixel.x - cx) / fx, (pixel.y - cy) / fy, 1.0)
        return v.normalized ?? Vec3(0, 0, 1)
    }

    /// Project a camera-space point back to a pixel. `nil` if the point is at or
    /// behind the image plane.
    public func project(_ point: Vec3) -> PixelPoint? {
        guard point.z > 1e-9 else { return nil }
        return PixelPoint(
            x: fx * point.x / point.z + cx,
            y: fy * point.y / point.z + cy
        )
    }

    public func contains(_ pixel: PixelPoint) -> Bool {
        pixel.x >= 0 && pixel.x <= width && pixel.y >= 0 && pixel.y <= height
    }

    public var horizontalFieldOfView: Angle {
        Angle(radians: 2 * atan((width / 2.0) / fx))
    }

    public var verticalFieldOfView: Angle {
        Angle(radians: 2 * atan((height / 2.0) / fy))
    }

    /// Angular size of one pixel at the image centre, vertically. This is the
    /// quantity that sets how precisely a tap can be localised, and it feeds
    /// the uncertainty model in `GroundPlaneSolver`.
    public var verticalInstantaneousFieldOfView: Angle {
        Angle(radians: 1.0 / fy)
    }

    /// Angular size of one pixel at the image centre, horizontally.
    public var horizontalInstantaneousFieldOfView: Angle {
        Angle(radians: 1.0 / fx)
    }

    /// 1080p portrait-held phone, wide lens, as a stand-in for tests and previews.
    public static let preview1080p = CameraIntrinsics(
        verticalFieldOfView: .degrees(60), width: 1920, height: 1080
    )
}
