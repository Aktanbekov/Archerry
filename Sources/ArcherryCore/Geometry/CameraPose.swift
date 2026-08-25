import Foundation

/// Where the camera is and which way it points, expressed in the local world frame.
///
/// World frame convention: `+x` East, `+y` North, `+z` Up — a local ENU tangent
/// plane whose origin is the session origin (see `LocalTangentPlane`). The ground
/// is taken as the plane `z = 0`, so `height` is the lens height above the ground
/// the archer is standing on.
///
/// Orientation is carried as heading / pitch / roll rather than as a raw
/// quaternion, because that is what the calibration step needs to nudge and what
/// is meaningful to show a user. `init(heading:attitude:)` converts from the
/// CoreMotion quaternion.
public struct CameraPose: Codable, Equatable, Sendable {
    /// Position of the lens in the world frame. `z` is the height above ground.
    public var position: Vec3

    /// Compass bearing of the optical axis: 0 = North, 90 = East, measured clockwise.
    public var heading: Angle

    /// Elevation of the optical axis above horizontal. Negative means looking down,
    /// which is the normal case for a camera watching the ground downrange.
    public var pitch: Angle

    /// Rotation about the optical axis. Positive rolls the camera clockwise as seen
    /// from behind it (the scene appears to rotate counter-clockwise).
    public var roll: Angle

    public init(position: Vec3, heading: Angle, pitch: Angle, roll: Angle = .zero) {
        self.position = position
        self.heading = heading
        self.pitch = pitch
        self.roll = roll
    }

    /// Convenience for the common case: camera at the origin of the local frame,
    /// `height` metres above the ground.
    public init(height: Double, heading: Angle, pitch: Angle, roll: Angle = .zero) {
        self.init(position: Vec3(0, 0, height), heading: heading, pitch: pitch, roll: roll)
    }

    public var height: Double {
        get { position.z }
        set { position.z = newValue }
    }

    // MARK: - Camera basis in world coordinates

    /// World-frame direction of the optical axis (camera `+z`).
    public var forward: Vec3 {
        let cp = pitch.cos
        return Vec3(heading.sin * cp, heading.cos * cp, pitch.sin)
    }

    /// World-frame direction of camera `+x` (image right), with roll applied.
    public var right: Vec3 {
        let r0 = levelRight
        let d0 = forward.cross(r0)
        return r0 * roll.cos + d0 * roll.sin
    }

    /// World-frame direction of camera `+y` (image down), with roll applied.
    public var down: Vec3 {
        let r0 = levelRight
        let d0 = forward.cross(r0)
        return r0 * (-roll.sin) + d0 * roll.cos
    }

    /// Image-right before roll: horizontal, perpendicular to the view direction.
    private var levelRight: Vec3 {
        Vec3(heading.cos, -heading.sin, 0)
    }

    /// Rotate a camera-frame vector into the world frame.
    public func worldDirection(fromCamera v: Vec3) -> Vec3 {
        right * v.x + down * v.y + forward * v.z
    }

    /// Rotate a world-frame vector into the camera frame.
    public func cameraDirection(fromWorld v: Vec3) -> Vec3 {
        Vec3(v.dot(right), v.dot(down), v.dot(forward))
    }

    /// World-frame unit ray through a pixel.
    public func worldRay(for pixel: PixelPoint, intrinsics: CameraIntrinsics) -> Vec3 {
        let cameraRay = intrinsics.ray(for: pixel)
        return worldDirection(fromCamera: cameraRay).normalized ?? forward
    }

    /// Compass bearing of a world-frame direction.
    public static func bearing(of direction: Vec3) -> Angle {
        Angle(radians: atan2(direction.x, direction.y)).normalizedPositive
    }

    /// Elevation of a world-frame direction above horizontal.
    public static func elevation(of direction: Vec3) -> Angle {
        let horizontal = (direction.x * direction.x + direction.y * direction.y).squareRoot()
        return Angle(radians: atan2(direction.z, horizontal))
    }

    /// Same pose with the pitch nudged, as produced by `RangeCalibration`.
    public func applying(pitchBias: Angle) -> CameraPose {
        CameraPose(position: position, heading: heading, pitch: pitch + pitchBias, roll: roll)
    }

    /// Same pose at a different lens height.
    public func withHeight(_ newHeight: Double) -> CameraPose {
        CameraPose(position: Vec3(position.x, position.y, newHeight),
                   heading: heading, pitch: pitch, roll: roll)
    }
}

extension CameraPose {
    /// Build orientation from a CoreMotion attitude quaternion plus a true heading.
    ///
    /// Pass the quaternion straight from `CMDeviceMotion.attitude.quaternion`, the
    /// true heading from `CLLocation`/`CLHeading`, and the interface orientation
    /// the frames were captured in. The quaternion supplies pitch and roll; the
    /// heading argument supplies the compass bearing, because CoreMotion's yaw is
    /// referenced to an arbitrary start attitude unless the true-north reference
    /// frame is used.
    public init(height: Double,
                trueHeading: Angle,
                attitude: Quat,
                interfaceOrientation: InterfaceOrientation = .landscapeRight) {
        // In the device frame, the rear camera looks along -z. Rotate that into
        // the CoreMotion reference frame to recover how far above horizontal the
        // optical axis sits, and how far the camera is rolled about it.
        let opticalAxisDevice = Vec3(0, 0, -1)
        let upDevice = interfaceOrientation.imageUpInDeviceFrame

        let axisRef = attitude.rotate(opticalAxisDevice)
        let upRef = attitude.rotate(upDevice)

        let pitch = CameraPose.elevation(of: axisRef)

        // Roll: angle between the camera's up vector and the world-up direction
        // projected into the plane perpendicular to the optical axis.
        let worldUp = Vec3(0, 0, 1)
        let axisUnit = axisRef.normalized ?? Vec3(0, 1, 0)
        let upPerp = worldUp - axisUnit * worldUp.dot(axisUnit)
        let camUpPerp = upRef - axisUnit * upRef.dot(axisUnit)
        var roll = Angle.zero
        if let a = upPerp.normalized, let b = camUpPerp.normalized {
            let s = a.cross(b).dot(axisUnit)
            let c = a.dot(b)
            roll = Angle(radians: atan2(s, c))
        }

        self.init(height: height, heading: trueHeading.normalizedPositive, pitch: pitch, roll: roll)
    }
}

/// Which way the captured frame is oriented on the device.
public enum InterfaceOrientation: String, Codable, Sendable, CaseIterable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight

    /// The direction, in the device's own coordinate frame, that points toward the
    /// top of the captured image.
    var imageUpInDeviceFrame: Vec3 {
        switch self {
        case .portrait: return Vec3(0, 1, 0)
        case .portraitUpsideDown: return Vec3(0, -1, 0)
        case .landscapeLeft: return Vec3(-1, 0, 0)
        case .landscapeRight: return Vec3(1, 0, 0)
        }
    }
}
