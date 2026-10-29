#include "gates.hpp"

#include <algorithm>
#include <cmath>

#include "pyutil.hpp"

namespace archerry {

// motion_tracker.py: rank_candidates (L1727)
std::vector<Candidate> rank_candidates(const std::vector<Candidate>& candidates,
                                       const Track* track, const Params& params,
                                       const std::optional<Point2d>& pred) {
    if (candidates.empty()) return {};
    if (track == nullptr || !pred) {
        std::vector<Candidate> sorted = candidates;
        auto key = [](const Candidate& c) {
            return c.strength * std::sqrt(std::max(c.area, 1.0)) * std::min(c.aspect, 6.0);
        };
        std::stable_sort(sorted.begin(), sorted.end(),
                         [&](const Candidate& a, const Candidate& b) { return key(a) > key(b); });
        return sorted;
    }
    const double px = pred->x, py = pred->y;
    const Prediction fitted = track->trajectory_prediction(track->last_frame + 1);
    const double vx = fitted.velocity.x, vy = fitted.velocity.y;
    const double speed = std::hypot(vx, vy);
    const std::optional<double> direction =
        speed > 1.0 ? std::optional<double>(np_degrees(std::atan2(vy, vx))) : std::nullopt;
    double gate = std::max(0.48 * params.search_px, 0.75 * speed + 6.0);
    gate *= 1.0 + 0.35 * track->misses;
    std::vector<std::pair<double, const Candidate*>> scored;
    for (const Candidate& cand : candidates) {
        // Distance orders candidates; the trajectory check decides.
        const double distance = std::hypot(cand.cx - px, cand.cy - py);
        double size_penalty = 0.0;
        if (track->last_box) {
            const int previous_area = std::max(track->last_box->w * track->last_box->h, 1);
            const int current_area = std::max(cand.box.w * cand.box.h, 1);
            size_penalty = std::fabs(std::log(static_cast<double>(current_area) / previous_area)) *
                           std::min(14.0, gate * 0.16);
        }
        double angle_penalty = 0.0;
        if (direction && cand.aspect >= 1.35) {
            const double axis_error = angle_difference(cand.angle, *direction);
            if (axis_error > 82.0 && track->stationary_hits == 0) continue;
            angle_penalty = axis_error * 0.18;
        }
        const double strength_bonus = std::min(cand.strength, 255.0) * 0.015;
        scored.push_back({distance + size_penalty + angle_penalty - strength_bonus, &cand});
    }
    std::stable_sort(scored.begin(), scored.end(),
                     [](const auto& a, const auto& b) { return a.first < b.first; });
    std::vector<Candidate> out;
    out.reserve(scored.size());
    for (const auto& item : scored) out.push_back(*item.second);
    return out;
}

// motion_tracker.py: candidate_continues_flight (L1788)
// Signal, dropout and physical gates for a locked track.
bool candidate_continues_flight(const Track& track, const Candidate& candidate, int frame_idx,
                                std::string* reason) {
    auto veto = [&](const char* name) {
        if (reason) *reason = name;
        return false;
    };
    if (track.misses > 3) return veto("dropout_budget");
    if (track.misses >= 2 && (candidate.motion_strength < std::max(26.0, 1.8 * candidate.threshold) ||
                              candidate.motion_fraction < 0.15))
        return veto("stale_motion");
    if (track.misses && track.recovery_count >= track.max_recoveries) {
        // Beyond the ordinary budget require fresh motion and a tighter fit,
        // so a bright static residual cannot repeatedly hijack the trajectory.
        const Prediction p = track.trajectory_prediction(frame_idx);
        const double error = std::hypot(candidate.cx - p.pred.x, candidate.cy - p.pred.y);
        const bool fresh_motion = candidate.motion_fraction >= 0.15 &&
                                  candidate.motion_strength >= std::max(20.0, 1.10 * candidate.threshold);
        if (!fresh_motion || error > std::max(4.0, 0.55 * std::hypot(p.velocity.x, p.velocity.y) + 2.0 * p.rms))
            return veto("recovery_quota");
    }
    const double ratio = track.misses ? 1.50 : 1.38;
    const double signal_floor = std::max(candidate.threshold + (track.misses ? 8.0 : 3.0),
                                         ratio * std::max(candidate.threshold, 1));
    const bool pairwise_motion = candidate.motion_fraction >= 0.08 &&
                                 candidate.motion_strength >= std::max(14.0, 0.90 * std::max(candidate.threshold, 1));
    // A bright frozen-background edge is not fresh movement.
    const bool static_signal = candidate.strength >= std::max(signal_floor, 1.8 * candidate.threshold);
    if (!(static_signal || pairwise_motion)) return veto("signal_floor");
    return track.measurement_is_flight(candidate, frame_idx, reason);
}

// motion_tracker.py: flight_frames_required (L2414)
int flight_frames_required(double fps) {
    return static_cast<int>(std::min(7.0, std::max(3.0, py_round(0.16 * fps))));
}

// motion_tracker.py: credible_flight (L2427)
// Enough measured evidence to emit a shot instead of a false landing.
bool credible_flight(const Track* track, double min_speed, int required, bool landed) {
    if (track == nullptr) return false;
    const bool confirmed_landing = landed || track->wobble_confirmed;
    if (track->history.size() < 3) return false;
    // Duration is measured on the source clock rather than in detections.
    const int span = track->frame_history.back() - track->frame_history.front() + 1;
    if (!confirmed_landing) {
        const int needed = required + (track->weak_acquisition ? 3 : 0);
        if (span < std::max(3, needed)) return false;
    }
    const Point2d& first = track->history.front();
    const Point2d& last = track->history.back();
    const int elapsed = std::max(1, track->frame_history.back() - track->frame_history.front());
    const double net_speed = std::hypot(last.x - first.x, last.y - first.y) / elapsed;
    return track->peak_speed >= min_speed && net_speed >= 0.35 * min_speed;
}

// motion_tracker.py: _intersect_rois (L2477)
std::optional<Box> intersect_rois(const std::optional<Box>& first, const std::optional<Box>& second) {
    if (!first) return second;
    if (!second) return first;
    const int x0 = std::max(first->x, second->x), y0 = std::max(first->y, second->y);
    const int x1 = std::min(first->x + first->w, second->x + second->w);
    const int y1 = std::min(first->y + first->h, second->y + second->h);
    // An explicit empty ROI, not "unbounded", when the regions do not overlap.
    if (x1 <= x0 || y1 <= y0) return Box{x0, y0, 0, 0};
    return Box{x0, y0, x1 - x0, y1 - y0};
}

}  // namespace archerry
