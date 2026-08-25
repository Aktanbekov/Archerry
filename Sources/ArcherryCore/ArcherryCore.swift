import Foundation

/// # ArcherryCore
///
/// The measurement engine behind Archerry, an app for finding the arrows you shot.
///
/// After half a dozen arrows nobody remembers which way each one went, and the
/// ones that miss the target are the ones that disappear. The app records the
/// session and afterwards shows where each arrow ended up. This package is the
/// part that does the arithmetic: no camera, no UI, no Apple frameworks beyond
/// Foundation, so all of it can be tested off-device.
///
/// ## Conventions
///
/// Getting these wrong is the main way this kind of code goes quietly wrong, so
/// they are stated once here and followed everywhere.
///
/// - **World frame.** `+x` East, `+y` North, `+z` Up. Metres. A local tangent
///   plane about the session origin, which is the shooting position — see
///   `LocalTangentPlane`. The ground is the plane `z = 0`.
/// - **Camera frame.** `+x` image right, `+y` image down, `+z` along the optical
///   axis. The usual computer-vision convention.
/// - **Headings.** Compass bearings: 0 is North, 90 is East, measured clockwise.
/// - **Pitch.** Elevation above horizontal. Negative is looking down.
/// - **Angles.** Always an `Angle`, never a bare `Double`. Degrees and radians
///   have been mixed up in enough projects already.
/// - **Pixels.** Origin at the top-left of the image.
///
/// ## What is here
///
/// - `Math` — `Vec3`, `Quat`, `Angle`.
/// - `Geometry` — the camera model, the ground-plane solve, the one-tap
///   calibration, and two-sighting triangulation.
/// - `Geodesy` — local metres to and from latitude and longitude.
/// - `Ballistics` — arrow flight, for shots nobody saw land.
/// - `Audio` — finds the shots in the session recording so the video does not
///   have to be scrubbed.
/// - `Detection` — frame differencing and blob shape. Groundwork for automatic
///   arrow detection; see below.
/// - `Model` — sessions, shots, marks, and their storage.
/// - `Finder` — turning a solved position into directions to walk.
///
/// ## The one thing to understand before trusting any of it
///
/// A camera localises a point on the ground far better across the line of sight
/// than along it. For a lens `h` metres up looking at a point `d` metres away,
/// with `e` the angular error of the mark:
///
/// - cross-range error is about `d * e`
/// - downrange error is about `(d^2 + h^2)/h * e`
///
/// Their ratio, `(d^2 + h^2)/(h*d)`, never falls below 2 and is over thirty at
/// 50 m from a 1.5 m tripod. So a single mark gives a long thin search region
/// pointing away from the camera, and the honest instruction is "walk out on this
/// line and sweep", which is what `RetrievalGuidance` produces. Three things
/// improve it, in order of effect: crossing a second sighting taken a few metres
/// to the side (`Triangulation`), mounting the camera higher, and calibrating
/// against a target at a known distance (`RangeCalibration`).
///
/// ## Status
///
/// The manual path is complete: record, chapter the recording by audio, tap each
/// arrow on a still, get directions back to it. Automatic arrow detection is
/// deliberately unfinished — `BackgroundModel`, `BlobExtractor` and
/// `CameraMotionClassifier` are the pieces it needs, but linking streak
/// candidates into a flight track wants real footage to tune against, and the app
/// is useful without it.
public enum Archerry {
    public static let version = "0.1.0"
}
