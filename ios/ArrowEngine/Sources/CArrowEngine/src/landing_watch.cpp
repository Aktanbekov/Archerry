#include "landing_watch.hpp"

#include <algorithm>
#include <cmath>
#include <set>

#include "pyutil.hpp"

namespace archerry {

// motion_tracker.py: LandingWatch.__init__ (L2034)
LandingWatch::LandingWatch(const Params& params, double min_speed, int impact_wait, bool allow_frame_holds,
                           int max_recoveries)
    : params_(params),
      min_speed_(min_speed),
      impact_wait_(impact_wait),
      allow_frame_holds_(allow_frame_holds),
      max_recoveries_(max_recoveries) {}

// motion_tracker.py: LandingWatch.clear (L2049)
void LandingWatch::clear() {
    acquirer.clear();
    searches.clear();
    history_.clear();
}

// motion_tracker.py: LandingWatch.transform (L2055)
void LandingWatch::transform(const cv::Mat& matrix) {
    acquirer.transform(matrix);
    for (auto& search : searches) search->apply_affine(matrix);
    cv::Matx33d step = cv::Matx33d::eye();
    for (int r = 0; r < 2; ++r)
        for (int c = 0; c < 3; ++c) step(r, c) = matrix.at<double>(r, c);
    for (Remembered& item : history_) item.to_current = step * item.to_current;
}

// motion_tracker.py: LandingWatch.remember (L2067)
void LandingWatch::remember(int frame_idx, const cv::Mat& gray) {
    history_.push_back({frame_idx, gray, cv::Matx33d::eye()});
    while (history_.size() > static_cast<size_t>(LANDING_WATCH_HISTORY)) history_.pop_front();
}

// motion_tracker.py: LandingWatch.observe (L2070)
void LandingWatch::observe(const std::vector<Candidate>& candidates, int frame_idx, cv::Size frame_shape,
                           const Blocked& blocked) {
    const std::vector<Tracklet> before = acquirer.hypotheses;
    // The wide beam only proposes; it never confirms a flight itself.
    acquirer.update(candidates, frame_idx, min_speed_, frame_shape, 1 << 30);
    // Python compares objects: a hypothesis is alive if it is still in the
    // beam, and extended if a hypothesis ending on this frame grew from it.
    std::set<uint64_t> alive, extended;
    for (const Tracklet& h : acquirer.hypotheses) {
        alive.insert(h.id);
        if (h.observations.size() >= 2 && h.observations.back().frame == frame_idx) extended.insert(h.parent);
    }
    std::vector<const std::vector<Observation>*> stopped;
    for (const Tracklet& h : before) {
        if (h.observations.size() >= static_cast<size_t>(LANDING_WATCH_MIN_OBSERVATIONS) && !alive.count(h.id) &&
            !extended.count(h.id))
            stopped.push_back(&h.observations);
    }
    // Several chains can stop at once on the same last blob: keep the
    // longest, which is what remains of the others too.
    std::stable_sort(stopped.begin(), stopped.end(),
                     [](const auto* a, const auto* b) { return a->size() > b->size(); });
    std::vector<Observation> started;
    for (const std::vector<Observation>* observations : stopped) {
        const Observation& last = observations->back();
        bool near = false;
        for (const Observation& other : started)
            if (std::hypot(last.cx - other.cx, last.cy - other.cy) < 3.0) near = true;
        if (near) continue;
        std::vector<Point2d> points;
        for (const Observation& o : *observations) points.push_back({o.cx, o.cy});
        if (blocked && blocked(points, observations->front().frame)) continue;
        if (start(*observations, frame_idx)) started.push_back(last);
    }
}

// motion_tracker.py: LandingWatch.owns (L2104)
// A landing shakes everything near it, and the wide beam readily strings
// that shaking into chains of its own.
bool LandingWatch::owns(const std::vector<Point2d>& points) const {
    for (const auto& search : searches) {
        const std::optional<ImpactWindow> window = search->impact_window(params_);
        if (!window) continue;
        // A Python float minus the np.float32 pivot is float32, and so is
        // np.hypot of it; the radius is compared in float32 too.
        const float radius = static_cast<float>(window->radius);
        for (const Point2d& p : points) {
            const float dx = static_cast<float>(p.x) - window->x;
            const float dy = static_cast<float>(p.y) - window->y;
            if (std::hypot(dx, dy) <= radius) return true;
        }
    }
    return false;
}

// motion_tracker.py: LandingWatch._start (L2122)
bool LandingWatch::start(const std::vector<Observation>& observations, int frame_idx) {
    std::vector<Point2d> points;
    for (const Observation& o : observations) points.push_back({o.cx, o.cy});
    if (owns(points)) return false;
    auto search = std::make_unique<Track>(
        Track::from_observations(observations, allow_frame_holds_, max_recoveries_));
    std::optional<FramePatch> patch = reference(observations, *search);
    if (!patch) return false;
    search->impact_references.push_back(std::move(*patch));
    search->begin_impact_search(frame_idx);
    if (searches.size() >= static_cast<size_t>(LANDING_WATCH_MAX_SEARCHES)) {
        // Give up the search with the least wobble seen so far, the oldest
        // among equals.
        auto weakest = searches.begin();
        for (auto it = searches.begin(); it != searches.end(); ++it)
            if ((*it)->impact_wobble_observations.size() < (*weakest)->impact_wobble_observations.size())
                weakest = it;
        searches.erase(weakest);
    }
    searches.push_back(std::move(search));
    return true;
}

// motion_tracker.py: LandingWatch._reference (L2147)
// The landing region as it looked before the arrow came near it: two flight
// frames back, the arrow was at least two of its own steps away.
std::optional<FramePatch> LandingWatch::reference(const std::vector<Observation>& observations,
                                                  const Track& search) const {
    const int wanted = observations[observations.size() >= 3 ? observations.size() - 3 : 0].frame;
    const Remembered* older = nullptr;
    for (const Remembered& item : history_)
        if (item.frame <= wanted) older = &item;
    if (older == nullptr) return std::nullopt;
    const double x = search.last_measurement.x, y = search.last_measurement.y;
    const Point2d v = search.measured_velocity();
    const double radius = std::max(2.0 * params_.search_px, 4.0 * std::hypot(v.x, v.y));
    const cv::Matx33d back = older->to_current.inv();
    const double corners[4][2] = {{x - radius, y - radius}, {x + radius, y - radius},
                                  {x + radius, y + radius}, {x - radius, y + radius}};
    double lo_x = INFINITY, lo_y = INFINITY, hi_x = -INFINITY, hi_y = -INFINITY;
    for (const auto& c : corners) {
        const cv::Vec3d p = back * cv::Vec3d(c[0], c[1], 1.0);
        lo_x = std::min(lo_x, p[0]);
        lo_y = std::min(lo_y, p[1]);
        hi_x = std::max(hi_x, p[0]);
        hi_y = std::max(hi_y, p[1]);
    }
    FramePatch patch(older->gray, lo_x, lo_y, hi_x - lo_x, hi_y - lo_y);
    cv::Mat to_current(2, 3, CV_64F);
    for (int r = 0; r < 2; ++r)
        for (int c = 0; c < 3; ++c) to_current.at<double>(r, c) = older->to_current(r, c);
    patch.apply_affine(to_current);
    if (patch.image().empty()) return std::nullopt;
    return patch;
}

// motion_tracker.py: LandingWatch.step (L2171)
std::vector<LandingWatch::Found> LandingWatch::step(int frame_idx, const cv::Mat& gray, const cv::Mat& residual,
                                                    const cv::Mat& pair_diff, int adaptive, bool disturbed) {
    std::vector<Found> found;
    const int tolerance = impact_tolerance(params_);
    for (auto it = searches.begin(); it != searches.end();) {
        Track& search = **it;
        search.coast();
        auto [impact_diff, impact_threshold] = search.impact_difference(gray, residual, adaptive, tolerance);
        std::optional<Point2d> landing;
        if (!disturbed) {
            search.add_impact_residual(impact_diff);
            landing = search.observe_impact_wobble(pair_diff, impact_diff, impact_threshold, params_, frame_idx,
                                                   &gray);
            if (!landing && search.misses >= 5) {
                landing = search.stable_landing(
                    search.persistent_impact(impact_threshold, params_, gray.size()), frame_idx, params_);
            }
        }
        if (landing) {
            found.push_back({std::move(*it), *landing});
            it = searches.erase(it);
        } else if (frame_idx - search.last_frame >= impact_wait_) {
            it = searches.erase(it);
        } else {
            ++it;
        }
    }
    return found;
}

// motion_tracker.py: impact_tolerance (L2203)
int impact_tolerance(const Params& params) {
    return std::max(2, py_round_int(IMPACT_SHIFT_TOLERANCE * params.search_px));
}

// motion_tracker.py: already_reported (L2217)
bool already_reported(const std::vector<ShotResult>& completed, const Track& track, const Point2d& landing,
                      int scene, double fps, const Params& params) {
    const int impact = track.last_frame + 1;
    for (const ShotResult& shot : completed) {
        if (shot.scene != scene) continue;
        if (std::abs(shot.impact_frame - impact) > std::max(2, py_round_int(1.0 * fps))) continue;
        if (std::hypot(shot.landing.x - landing.x, shot.landing.y - landing.y) <= 2.0 * params.search_px)
            return true;
    }
    return false;
}

}  // namespace archerry
