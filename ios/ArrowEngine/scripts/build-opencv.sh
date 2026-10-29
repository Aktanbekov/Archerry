#!/bin/bash
# Builds OpenCV from official source as Vendor/opencv2.xcframework for the
# arrow engine: iOS device, iOS simulator and macOS (the arrow-track harness),
# arm64 only, static, with only the modules the tracker uses.
#
# The version matches the Python tracker's opencv-python (5.0.0), so the port
# runs the same OpenCV code the player does. Needs cmake (brew install cmake)
# and Xcode. Takes 20-40 minutes. Re-running is a no-op once built.
#
# OpenCV's Apple script makes a deep (macOS-style) framework bundle for every
# slice, and the app build refuses to embed a deep bundle on iOS. The library
# is static and needs no embedding, so the slices are repackaged as a
# library-type xcframework: libopencv2.a plus headers under opencv2/.
set -euo pipefail

OPENCV_TAG="5.0.0"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$HERE/.opencv"
SRC="$WORK/src"
OUT="$WORK/out"
VENDOR="$HERE/Vendor"
STAMP="$VENDOR/opencv-build-info.txt"

# Modules the tracker needs: core, imgproc, geometry (contours, minAreaRect,
# estimateAffinePartial2D), flann (geometry needs it), features
# (goodFeaturesToTrack), video (calcOpticalFlowPyrLK, KalmanFilter).
WITHOUT=(objc java js python ts world calib dnn highgui imgcodecs objdetect
         photo ptcloud stereo stitching videoio)
FLAGS="tag=$OPENCV_TAG without=${WITHOUT[*]} slices=ios-arm64,ios-sim-arm64,macos-arm64 ios=17.0 macos=14.0 std=c++17 no-fast-math O3-checked"
# The iOS slices also need carotene and LAPACK switched on (see
# prepare_source).
IOS_FLAGS="$FLAGS ios-carotene ios-lapack ios-new-lapack"
PACKAGING="package=static-library"

if [[ -f "$STAMP" ]] && grep -qxF "$FLAGS" "$STAMP" && grep -qxF "$IOS_FLAGS" "$STAMP" &&
   grep -qxF "$PACKAGING" "$STAMP" && [[ -d "$VENDOR/opencv2.xcframework" ]]; then
    echo "opencv2.xcframework is up to date ($OPENCV_TAG)."
    exit 0
fi

prepare_source() {
    command -v cmake >/dev/null || { echo "cmake is missing: brew install cmake" >&2; exit 1; }
    mkdir -p "$WORK"
    if [[ ! -d "$SRC/.git" ]]; then
        git clone --depth 1 --branch "$OPENCV_TAG" https://github.com/opencv/opencv "$SRC"
    fi
    # The Apple scripts ask git for the current branch (for documentation
    # paths) and fail on a detached tag checkout. A local branch at the tag
    # fixes that without changing any source.
    if [[ -z "$(git -C "$SRC" branch --show-current)" ]]; then
        git -C "$SRC" checkout -q -b "opencv-$OPENCV_TAG"
    fi

    # OpenCV's iOS platform file builds Release with -ffast-math, which the
    # opencv-python wheel the player runs on does not use. Fast-math lets the
    # compiler reorder float arithmetic, so stabiliser and warp results could
    # drift from the player's; build the phone with the wheel's IEEE semantics.
    sed -i '' 's/ -O3 -ffast-math"/ -O3"/' "$SRC/platforms/ios/cmake/Modules/Platform/iOS.cmake"
    if grep -q -- '-ffast-math' "$SRC/platforms/ios/cmake/Modules/Platform/iOS.cmake"; then
        echo "could not remove -ffast-math" >&2
        exit 1
    fi

    # The player's wheel is built with LAPACK from Accelerate and with
    # carotene and KleidiCV as its HAL, and so is the macOS slice. OpenCV
    # turns LAPACK and carotene off on iOS, and its iOS build script cannot
    # pass -D options, so both are opened to iOS here.
    #
    # LAPACK matters for results: estimateAffinePartial2D refines the
    # stabiliser's matrix with J^T J products over every inlier, which go to
    # Accelerate's cblas_dgemm once J has 100 rows. Without it OpenCV sums in
    # its own order, the matrix moves by 1e-8, warpAffine rounds some pixels
    # the other way, and the iOS slice missed one session1 shot and added a
    # false one (port_parity.py stage S). Carotene only makes it faster.
    sed -i '' '/OCV_OPTION(WITH_LAPACK /{n;s/VISIBLE_IF NOT ANDROID AND NOT IOS AND NOT XROS$/VISIBLE_IF NOT ANDROID AND NOT XROS/;}' \
        "$SRC/CMakeLists.txt"
    sed -i '' 's/VISIBLE_IF (ARM OR AARCH64) AND NOT IOS AND NOT XROS)/VISIBLE_IF (ARM OR AARCH64) AND NOT XROS)/' \
        "$SRC/CMakeLists.txt"
    # macOS calls Accelerate's new ILP64 BLAS (cblas_dgemm$NEWLAPACK$ILP64).
    # OpenCV picks it from CMAKE_OSX_DEPLOYMENT_TARGET, which the iOS build
    # leaves empty, so iOS would fall back to the old interface; read the
    # iOS target from the environment as well (only one is ever set here).
    sed -i '' 's/"\${CMAKE_OSX_DEPLOYMENT_TARGET}" VERSION_/"\${CMAKE_OSX_DEPLOYMENT_TARGET}$ENV{IPHONEOS_DEPLOYMENT_TARGET}" VERSION_/' \
        "$SRC/cmake/OpenCVFindLAPACK.cmake"
    if ! grep -A1 'OCV_OPTION(WITH_LAPACK ' "$SRC/CMakeLists.txt" | grep -q 'VISIBLE_IF NOT ANDROID AND NOT XROS$' ||
       ! grep -q 'VISIBLE_IF (ARM OR AARCH64) AND NOT XROS)' "$SRC/CMakeLists.txt" ||
       [[ "$(grep -c 'ENV{IPHONEOS_DEPLOYMENT_TARGET}" VERSION_' "$SRC/cmake/OpenCVFindLAPACK.cmake")" != 2 ]]; then
        echo "could not enable LAPACK and carotene for iOS" >&2
        exit 1
    fi
}

# Builds one group of slices into $OUT/<group>, unless an earlier build with
# the same flags is there. The iOS slices and the macOS slice are built by
# separate runs, each with only its own deployment target in the environment:
# with both set, xcodebuild refuses every iOS build, CMake cannot identify the
# compiler, and OpenCV then configures no optimisation at all (-O0, no NDEBUG),
# which is what happened to the first build.
build_group() {
    local group=$1 flags=$2 target_var=$3 target=$4
    shift 4
    local out="$OUT/$group"
    local xc="$out/opencv2.xcframework"
    if [[ -f "$out/build-flags.txt" ]] && grep -qxF "$flags" "$out/build-flags.txt" && [[ -d "$xc" ]]; then
        echo "Reusing the OpenCV $group build in $out"
        return
    fi
    [[ -n "${SOURCE_READY:-}" ]] || { prepare_source; SOURCE_READY=1; }

    local args=()
    for m in "${WITHOUT[@]}"; do args+=(--without "$m"); done

    rm -rf "$out"
    # With the Xcode generator, CMake 4 reports no compile features, so
    # OpenCV's CMAKE_CXX_STANDARD 17 never reaches the compiler and KleidiCV
    # (C++17) fails. Passing the standard in CXXFLAGS sets it for every C++
    # target.
    env -u MACOSX_DEPLOYMENT_TARGET -u IPHONEOS_DEPLOYMENT_TARGET \
        "$target_var=$target" CXXFLAGS="-std=c++17" \
        python3 "$SRC/platforms/apple/build_xcframework.py" \
            --out "$out" "$@" \
            --build_only_specified_archs \
            --disable-swift \
            "${args[@]}" ||
        # The script's last step copies documentation, which is not built
        # here and fails after the xcframework is complete; the checks below
        # decide.
        echo "build_xcframework.py returned an error; checking its output"

    [[ -d "$xc" ]] || { echo "the $group build produced no xcframework" >&2; exit 1; }

    # Every slice must have been compiled by an identified compiler, with
    # optimisation and without fast-math.
    local status=0
    for project in "$out"/*/build/*/OpenCV.xcodeproj/project.pbxproj; do
        local dir id optimised
        dir="$(dirname "$(dirname "$project")")"
        id="$(grep -h 'set(CMAKE_CXX_COMPILER_ID ' "$dir"/CMakeFiles/*/CMakeCXXCompiler.cmake 2>/dev/null | head -1 || true)"
        optimised="$(grep -c 'GCC_OPTIMIZATION_LEVEL = 3;' "$project" || true)"
        if [[ "$id" != *Clang* ]]; then
            echo "$dir: CMake did not identify the compiler ($id)" >&2
            status=1
        fi
        # One Release configuration per module: core features flann geometry
        # imgproc video.
        if (( optimised < 6 )); then
            echo "$dir: only $optimised targets are built at -O3" >&2
            status=1
        fi
        if grep -q -- '-ffast-math' "$project"; then
            echo "$dir: built with -ffast-math" >&2
            status=1
        fi
    done

    # Every slice must contain the functions the tracker calls, and be built
    # as the wheel is: LAPACK from Accelerate, carotene and KleidiCV.
    for lib in "$xc"/*/opencv2.framework/opencv2; do
        local syms imports
        syms="$(nm -gU "$lib" 2>/dev/null | c++filt)"
        imports="$(nm -u "$lib" 2>/dev/null)"
        grep -q "carotene_o4t::" <<<"$syms" || { echo "no carotene in $lib" >&2; status=1; }
        grep -q "kleidicv" <<<"$syms" || { echo "no KleidiCV in $lib" >&2; status=1; }
        grep -q '#define HAVE_LAPACK' "$(dirname "$lib")/Headers/cvconfig.h" ||
            { echo "no LAPACK in $lib" >&2; status=1; }
        grep -qF '_cblas_dgemm$NEWLAPACK$ILP64' <<<"$imports" ||
            { echo "$lib does not call Accelerate's new cblas_dgemm" >&2; status=1; }
        for f in "cv::goodFeaturesToTrack" "cv::calcOpticalFlowPyrLK" "cv::estimateAffinePartial2D" \
                 "cv::findContours" "cv::minAreaRect" "cv::contourArea" "cv::HoughLinesP" \
                 "cv::accumulateWeighted" "cv::KalmanFilter::predict" "cv::GaussianBlur" "cv::warpAffine"; do
            grep -qF "$f(" <<<"$syms" || { echo "missing $f in $lib" >&2; status=1; }
        done
    done
    [[ $status -eq 0 ]] || exit 1
    echo "$flags" > "$out/build-flags.txt"
}

build_group ios "$IOS_FLAGS" IPHONEOS_DEPLOYMENT_TARGET 17.0 --iphoneos_archs arm64 --iphonesimulator_archs arm64
build_group macos "$FLAGS" MACOSX_DEPLOYMENT_TARGET 14.0 --macos_archs arm64

# Repackage each slice as a static library with its own headers (cvconfig.h
# differs between iOS and macOS). The headers directory holds opencv2/, so
# #include <opencv2/core.hpp> resolves.
PKG="$WORK/pkg"
rm -rf "$PKG"
args=()
for slice in ios/ios-arm64 ios/ios-arm64-simulator macos/macos-arm64; do
    fw="$OUT/${slice%%/*}/opencv2.xcframework/${slice#*/}/opencv2.framework/Versions/A"
    pkg="$PKG/${slice#*/}"
    mkdir -p "$pkg/headers"
    cp -R "$fw/Headers" "$pkg/headers/opencv2"
    cp "$fw/opencv2" "$pkg/libopencv2.a"
    args+=(-library "$pkg/libopencv2.a" -headers "$pkg/headers")
done
rm -rf "$VENDOR/opencv2.xcframework"
mkdir -p "$VENDOR"
xcodebuild -create-xcframework "${args[@]}" -output "$VENDOR/opencv2.xcframework"
{
    echo "$FLAGS"
    echo "$IOS_FLAGS"
    echo "$PACKAGING"
    echo "source: https://github.com/opencv/opencv tag $OPENCV_TAG ($(git -C "$SRC" rev-parse HEAD))"
    for cache in "$OUT"/*/*/build/*/CMakeCache.txt; do
        echo "$(basename "$(dirname "$cache")"): $(grep -E '^OPENCV_ALGO_HINT_DEFAULT|^WITH_KLEIDICV|^WITH_CAROTENE|^LAPACK_IMPL|^OPENCV_OSX_USE_ACCELERATE_NEW_LAPACK' "$cache" | tr '\n' ' ')"
    done
} > "$STAMP"
echo "Built $VENDOR/opencv2.xcframework"
