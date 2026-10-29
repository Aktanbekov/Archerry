// Checks ported from the Python tracker's unit tests (tracker/test_*.py),
// for the paths the parity clips rarely reach.
#pragma once

#include <string>

namespace archerry {

// Runs every check; returns the number of failures and a summary.
int run_selftest(std::string& summary);

}  // namespace archerry
