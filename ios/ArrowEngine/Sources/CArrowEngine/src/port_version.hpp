#pragma once

namespace archerry {

// `git hash-object` of the Python files this engine mirrors:
// tracker/motion_tracker.py, tracker/candidates.py and
// tracker/trajectory_finder.py. tracker/port_parity.py warns when a file has
// moved on; `git log` / `git diff` against these blobs shows what to mirror.
constexpr const char* kPortOfPython = "93e62619b62462f253258e47aaecf0233e23dd91";
constexpr const char* kPortOfCandidates = "159ab198cf68e9e0d97931774f4304795c068b60";
constexpr const char* kPortOfFinder = "776ae20927c5dcf9c0e482014b000a26fc8b2429";

}  // namespace archerry
