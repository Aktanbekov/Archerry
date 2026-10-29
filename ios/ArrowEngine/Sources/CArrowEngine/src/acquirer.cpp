#include "acquirer.hpp"

#include <algorithm>
#include <cmath>

#include "pyutil.hpp"

namespace archerry {

std::vector<cv::Point2f> transform_points(const std::vector<cv::Point2f>& points,
                                          const cv::Mat& matrix) {
    if (points.empty()) return {};
    std::vector<cv::Point2f> out;
    cv::transform(points, out, matrix);
    return out;
}

// motion_tracker.py: Observation.transformed (L595)
Observation Observation::transformed(const cv::Mat& matrix) const {
    Observation clone(*this);
    const float x = static_cast<float>(box.x), y = static_cast<float>(box.y);
    const float w = static_cast<float>(box.w), h = static_cast<float>(box.h);
    const std::vector<cv::Point2f> points = {
        {static_cast<float>(cx), static_cast<float>(cy)},
        {static_cast<float>(p1.x), static_cast<float>(p1.y)},
        {static_cast<float>(p2.x), static_cast<float>(p2.y)},
        {x, y}, {x + w, y}, {x + w, y + h}, {x, y + h},
    };
    const std::vector<cv::Point2f> out = transform_points(points, matrix);
    clone.cx = out[0].x;
    clone.cy = out[0].y;
    clone.p1 = {out[1].x, out[1].y};
    clone.p2 = {out[2].x, out[2].y};
    float min_x = out[3].x, min_y = out[3].y, max_x = out[3].x, max_y = out[3].y;
    for (int i = 4; i < 7; ++i) {
        min_x = std::min(min_x, out[i].x);
        min_y = std::min(min_y, out[i].y);
        max_x = std::max(max_x, out[i].x);
        max_y = std::max(max_y, out[i].y);
    }
    const int x0 = static_cast<int>(std::floor(min_x)), y0 = static_cast<int>(std::floor(min_y));
    const int x1 = static_cast<int>(std::ceil(max_x)), y1 = static_cast<int>(std::ceil(max_y));
    clone.box = {x0, y0, std::max(1, x1 - x0), std::max(1, y1 - y0)};
    const float ax = out[2].x - out[1].x, ay = out[2].y - out[1].y;
    clone.length = std::hypot(ax, ay);
    clone.angle = np_degrees_f(std::atan2(ay, ax));
    return clone;
}

// motion_tracker.py: Tracklet.velocity (L627)
Point2d Tracklet::velocity() const {
    if (observations.size() < 2) return {0.0, 0.0};
    const Observation& a = observations[observations.size() - 2];
    const Observation& b = observations.back();
    const int dt = std::max(1, b.frame - a.frame);
    return {(b.cx - a.cx) / dt, (b.cy - a.cy) / dt};
}

Tracklet Tracklet::transformed(const cv::Mat& matrix) const {
    Tracklet out;
    out.score = score;
    out.id = id;
    out.parent = parent;
    out.observations.reserve(observations.size());
    for (const Observation& o : observations) out.observations.push_back(o.transformed(matrix));
    return out;
}

void TrajectoryAcquirer::transform(const cv::Mat& matrix) {
    for (Tracklet& h : hypotheses) h = h.transformed(matrix);
}

// motion_tracker.py: TrajectoryAcquirer._still_occupied (L659)
// An object cannot be in two places at once: a row of stationary blobs
// otherwise chains into a convincing "fast" path.
bool TrajectoryAcquirer::still_occupied(const std::vector<Candidate>& observed,
                                        const Observation& last, double moved) {
    const double radius = std::max(8.0, 0.35 * moved);
    const double floor = 0.75 * std::max(last.strength, 1.0);
    for (const Candidate& other : observed) {
        if (other.strength >= floor && std::hypot(other.cx - last.cx, other.cy - last.cy) <= radius)
            return true;
    }
    return false;
}

// motion_tracker.py: TrajectoryAcquirer._transition (L681)
std::optional<double> TrajectoryAcquirer::transition(const Tracklet& tracklet,
                                                     const Candidate& cand, int frame,
                                                     double min_speed, double max_speed,
                                                     double diag,
                                                     const std::vector<Candidate>& observed) {
    const Observation& last = tracklet.observations.back();
    const int dt = frame - last.frame;
    if (!(1 <= dt && dt <= 2)) return std::nullopt;
    const double dx = cand.cx - last.cx, dy = cand.cy - last.cy;
    const double speed = std::hypot(dx, dy) / dt;
    if (speed < min_speed || speed > std::min(max_speed, 0.8 * diag)) return std::nullopt;
    if (still_occupied(observed, last, std::hypot(dx, dy))) return std::nullopt;
    const double move_angle = np_degrees(std::atan2(dy, dx));
    const double current_axis_error = angle_difference(cand.angle, move_angle);
    const double previous_axis_error = angle_difference(last.angle, move_angle);
    // Both streaks should broadly agree with the displacement.
    if (current_axis_error > 60.0 || previous_axis_error > 75.0) return std::nullopt;

    double penalty = (current_axis_error + 0.5 * previous_axis_error) / 24.0;
    if (tracklet.observations.size() >= 2) {
        const Point2d v = tracklet.velocity();
        const double old_speed = std::max(std::hypot(v.x, v.y), 1e-6);
        const double direction_error =
            std::fabs(py_mod(move_angle - np_degrees(std::atan2(v.y, v.x)) + 180.0, 360.0) - 180.0);
        if (direction_error > 45.0 || !(0.30 <= speed / old_speed && speed / old_speed <= 3.0))
            return std::nullopt;
        const double pred_x = last.cx + v.x * dt, pred_y = last.cy + v.y * dt;
        const double prediction_error = std::hypot(cand.cx - pred_x, cand.cy - pred_y);
        if (prediction_error > std::max(12.0, old_speed * 0.9 * dt)) return std::nullopt;
        penalty += direction_error / 15.0 + prediction_error / std::max(old_speed, 8.0);
    }
    return penalty;
}

// motion_tracker.py: TrajectoryAcquirer._confirmed (L720)
bool TrajectoryAcquirer::confirmed(const Tracklet& tracklet, double min_speed,
                                   int min_observations) {
    const auto& obs = tracklet.observations;
    if (static_cast<int>(obs.size()) < std::max(3, min_observations)) return false;
    const Point2d v = tracklet.velocity();
    (void)v;
    const Observation& first = obs.front();
    const Observation& last = obs.back();
    const int elapsed = std::max(1, last.frame - first.frame);
    const double net_speed = std::hypot(last.cx - first.cx, last.cy - first.cy) / elapsed;
    if (net_speed < min_speed) return false;
    // Singular values of the centred float32 points, through the 2x2 scatter
    // matrix (np.linalg.svd in Python).
    const size_t n = obs.size();
    float sx = 0.0f, sy = 0.0f;
    for (const Observation& o : obs) {
        sx += static_cast<float>(o.cx);
        sy += static_cast<float>(o.cy);
    }
    const float mx = sx / static_cast<float>(n), my = sy / static_cast<float>(n);
    double sxx = 0.0, syy = 0.0, sxy = 0.0;
    for (const Observation& o : obs) {
        const double cxv = static_cast<float>(o.cx) - mx;
        const double cyv = static_cast<float>(o.cy) - my;
        sxx += cxv * cxv;
        syy += cyv * cyv;
        sxy += cxv * cyv;
    }
    const double trace = sxx + syy;
    const double det = sxx * syy - sxy * sxy;
    const double disc = std::sqrt(std::max(0.0, trace * trace / 4.0 - det));
    const double s0 = std::sqrt(std::max(0.0, trace / 2.0 + disc));
    const double s1 = std::sqrt(std::max(0.0, trace / 2.0 - disc));
    const double linearity = s1 / std::max(s0, 1e-6);
    return linearity < 0.35 && tracklet.score / static_cast<double>(n - 1) < 5.0;
}

// motion_tracker.py: TrajectoryAcquirer.update (L738)
std::optional<std::vector<Observation>> TrajectoryAcquirer::update(
    const std::vector<Candidate>& candidates, int frame, double min_speed, cv::Size frame_shape,
    int min_observations) {
    const double diag = std::hypot(static_cast<double>(frame_shape.height),
                                   static_cast<double>(frame_shape.width));
    const double max_speed = 12.0 * min_speed;
    std::vector<Candidate> ranked;
    for (const Candidate& c : candidates) {
        if (c.strength >= std::max(20.0, ACQUIRE_SIGNAL_RATIO * std::max(c.threshold, 1)))
            ranked.push_back(c);
    }
    auto key = [](const Candidate& c) {
        return c.strength * std::sqrt(std::max(c.area, 1.0)) * std::min(c.aspect, 6.0);
    };
    std::stable_sort(ranked.begin(), ranked.end(),
                     [&](const Candidate& a, const Candidate& b) { return key(a) > key(b); });
    if (ranked.size() > 20) ranked.resize(20);

    std::vector<Tracklet> extended;
    for (const Tracklet& hypothesis : hypotheses) {
        for (const Candidate& cand : ranked) {
            const auto penalty =
                transition(hypothesis, cand, frame, min_speed, max_speed, diag, candidates);
            if (!penalty) continue;
            Tracklet t;
            t.observations = hypothesis.observations;
            t.observations.emplace_back(frame, cand);
            t.score = hypothesis.score + *penalty;
            t.id = next_id_++;
            t.parent = hypothesis.id;
            extended.push_back(std::move(t));
        }
    }

    std::vector<Tracklet> survivors = extended;
    for (const Tracklet& h : hypotheses)
        if (frame - h.observations.back().frame <= 1) survivors.push_back(h);
    for (const Candidate& c : ranked) {
        Tracklet t;
        t.observations.emplace_back(frame, c);
        t.id = next_id_++;
        survivors.push_back(std::move(t));
    }
    auto order = [](const Tracklet& a, const Tracklet& b) {
        if (a.observations.size() != b.observations.size())
            return a.observations.size() > b.observations.size();
        return a.score < b.score;
    };
    std::stable_sort(survivors.begin(), survivors.end(), order);

    // Collapse hypotheses ending at the same candidate.
    std::vector<Tracklet> kept;
    for (Tracklet& hypothesis : survivors) {
        const Observation& end = hypothesis.observations.back();
        bool duplicate = false;
        for (const Tracklet& other : kept) {
            const Observation& oe = other.observations.back();
            if (other.observations.size() == hypothesis.observations.size() &&
                oe.frame == end.frame && std::hypot(oe.cx - end.cx, oe.cy - end.cy) < 3.0) {
                duplicate = true;
                break;
            }
        }
        if (!duplicate) kept.push_back(hypothesis);
        if (static_cast<int>(kept.size()) >= max_hypotheses_) break;
    }
    hypotheses = std::move(kept);

    std::vector<Tracklet> confirmed_list;
    for (const Tracklet& h : extended)
        if (confirmed(h, min_speed, min_observations)) confirmed_list.push_back(h);
    if (confirmed_list.empty()) return std::nullopt;
    std::stable_sort(confirmed_list.begin(), confirmed_list.end(), order);
    std::vector<Observation> winner = confirmed_list.front().observations;
    clear();
    return winner;
}

}  // namespace archerry
