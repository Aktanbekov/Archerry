// motion_tracker.py: rank_candidates, candidate_continues_flight,
// flight_frames_required, credible_flight, _intersect_rois
// (L1727-L1840, L2414-L2490)
#pragma once

#include <optional>
#include <string>
#include <vector>

#include "detection.hpp"
#include "track.hpp"

namespace archerry {

std::vector<Candidate> rank_candidates(const std::vector<Candidate>& candidates,
                                       const Track* track, const Params& params,
                                       const std::optional<Point2d>& pred);

bool candidate_continues_flight(const Track& track, const Candidate& candidate, int frame_idx,
                                std::string* reason = nullptr);

int flight_frames_required(double fps);

bool credible_flight(const Track* track, double min_speed, int required = 7, bool landed = false);

std::optional<Box> intersect_rois(const std::optional<Box>& first, const std::optional<Box>& second);

}  // namespace archerry
