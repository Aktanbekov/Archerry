// swift-tools-version:5.9
//
// The arrow engine: the Python tracker's detection and tracking, ported to
// C++ on the same OpenCV, with a Swift API for the app and a command-line
// harness (arrow-track) that runs it on the Mac.
//
// Vendor/opencv2.xcframework is built from source by scripts/build-opencv.sh
// and is not checked in.
import PackageDescription

let package = Package(
    name: "ArrowEngine",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ArrowEngine", targets: ["ArrowEngine"]),
        .executable(name: "arrow-track", targets: ["arrow-track"]),
    ],
    targets: [
        .binaryTarget(name: "opencv2", path: "Vendor/opencv2.xcframework"),
        .target(
            name: "CArrowEngine",
            dependencies: ["opencv2"],
            cxxSettings: [
                // Optimised even in Debug builds: the per-pixel work is far
                // too slow at -O0 to test live tracking. No FMA contraction,
                // so a*b+c rounds twice, as numpy's separate operations do.
                .unsafeFlags(["-O2", "-ffp-contract=off"]),
            ],
            linkerSettings: [
                .linkedFramework("Accelerate"),
                // The macOS slice is built with OpenCL; the engine never uses
                // it (it works on Mat, not UMat), but the library links it.
                .linkedFramework("OpenCL", .when(platforms: [.macOS])),
                .linkedLibrary("z"),
            ]
        ),
        .target(name: "ArrowEngine", dependencies: ["CArrowEngine"]),
        .executableTarget(name: "arrow-track", dependencies: ["ArrowEngine"]),
        .testTarget(name: "ArrowEngineTests", dependencies: ["ArrowEngine"]),
    ],
    cxxLanguageStandard: .cxx17
)
