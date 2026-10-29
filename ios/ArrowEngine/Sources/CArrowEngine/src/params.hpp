// Tunables and resolution scaling, mirrored from tracker/motion_tracker.py.
//
// This engine is a port of the Python tracker's detection and tracking, not
// a separate design: every function names the Python function it follows,
// with the line it started at in the version recorded in port_version.hpp.
// A change to detection or tracking is made in Python first (where the
// player's diagnostic views and tracker/shot_regression.py are), then
// mirrored here and checked with tracker/port_parity.py.
#pragma once

#include <cmath>

namespace archerry {

// motion_tracker.py: DEFAULTS (L53)
struct Params {
    int thresh = 55;
    int blur = 9;
    int min_area = 200;
    int max_area = 6000;
    int min_aspect = 15;   // x10
    int max_aspect = 120;  // x10
    int search_px = 200;
};

// motion_tracker.py: module constants (L69-L142)
constexpr int ACQUIRE_CONFIRM_FRAMES = 3;
constexpr int ACQUIRE_CLUTTER_CANDIDATES = 20;
constexpr double ACQUIRE_CLUTTER_RESIDUAL = 0.003;
constexpr int ACQUIRE_CLUTTER_CONFIRM_FRAMES = 5;
constexpr double ACQUIRE_SIGNAL_RATIO = 1.50;
constexpr int BORDER_PX = 120;
constexpr double TRACK_AREA_RELAX = 0.3;
constexpr int TRACK_ASPECT_RELAX = 10;  // x10
inline double ref_diag() { return std::hypot(2160.0, 3840.0); }
// How far one observation of a wobbling shaft may point from the others, the
// distinct lines kept from each frame of a wobble search, the shortest median
// shaft (as a fraction of search_px) a wobble may be confirmed from, and how
// still its pivot must stay against its free end.
constexpr double WOBBLE_MAX_SWING_DEG = 35.0;
constexpr int WOBBLE_LINES_PER_FRAME = 6;
constexpr double WOBBLE_MIN_LENGTH = 0.35;
constexpr double WOBBLE_PIVOT_STILLNESS = 0.75;
// LandingWatch: its beam admits streaks up to this multiple of max_area, a
// chain must have this many points before its stop is searched for a
// landing, at most this many searches run at once, over this many recent
// frames.
constexpr int LANDING_WATCH_AREA_FACTOR = 8;
constexpr int LANDING_WATCH_MIN_OBSERVATIONS = 3;
constexpr int LANDING_WATCH_MAX_SEARCHES = 2;
constexpr int LANDING_WATCH_HISTORY = 6;
// Shake an impact may give the target face, as a fraction of search_px.
constexpr double IMPACT_SHIFT_TOLERANCE = 0.04;
// How long after a landing the shaking it causes can pass for a new flight.
constexpr double LANDING_SETTLE_S = 1.0;

}  // namespace archerry
