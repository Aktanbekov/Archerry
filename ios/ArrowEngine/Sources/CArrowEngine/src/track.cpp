#include "track.hpp"

#include <algorithm>
#include <cmath>
#include <initializer_list>
#include <limits>
#include <map>

#include <opencv2/imgproc.hpp>

#include "pyutil.hpp"

namespace archerry {

namespace {

constexpr size_t kResidualMax = 8;
constexpr size_t kReferenceMax = 3;
constexpr size_t kWobbleMax = 12 * WOBBLE_LINES_PER_FRAME;
constexpr size_t kLandingHitsMax = 3;

double np_median_d(std::vector<double> v) {
    std::sort(v.begin(), v.end());
    const size_t n = v.size();
    if (n % 2 == 1) return v[n / 2];
    return (v[n / 2 - 1] + v[n / 2]) / 2.0;
}

// np.median(np.float32(points), axis=0)
Point2d median_points_f(const std::vector<Point2d>& points) {
    std::vector<float> xs, ys;
    for (const Point2d& p : points) {
        xs.push_back(static_cast<float>(p.x));
        ys.push_back(static_cast<float>(p.y));
    }
    return {np_median_f(xs), np_median_f(ys)};
}

// np.int32 of a float32 coordinate: truncation toward zero.
cv::Point int_point(float x, float y) {
    return {static_cast<int>(x), static_cast<int>(y)};
}

// A CV_32F matrix from row-major values, as np.array(..., np.float32) builds
// it. OpenCV 5 deprecates the Mat_ << comma initialiser.
cv::Mat float_mat(int rows, int cols, std::initializer_list<float> values) {
    CV_Assert(values.size() == static_cast<size_t>(rows * cols));
    return cv::Mat(rows, cols, CV_32F, const_cast<float*>(values.begin())).clone();
}

}  // namespace

// motion_tracker.py: Track.__init__ (L819)
Track::Track(double cx, double cy, float vx, float vy, int frame_idx, bool allow_frame_holds_,
             int max_recoveries_)
    : kf(4, 2, 0, CV_32F) {
    kf.transitionMatrix = float_mat(4, 4, {1, 0, 1, 0, 0, 1, 0, 1, 0, 0, 1, 0, 0, 0, 0, 1});
    kf.measurementMatrix = cv::Mat::eye(2, 4, CV_32F);
    kf.processNoiseCov = float_mat(4, 4, {0.5f, 0, 0, 0, 0, 0.5f, 0, 0, 0, 0, 2.0f, 0, 0, 0, 0, 2.0f});
    kf.measurementNoiseCov = cv::Mat::eye(2, 2, CV_32F) * 1.5f;
    kf.errorCovPost = cv::Mat::eye(4, 4, CV_32F) * 4.0f;
    kf.statePost = float_mat(4, 1, {static_cast<float>(cx), static_cast<float>(cy), vx, vy});

    history = {{cx, cy}};
    tip_history = {{cx, cy}};
    frame_history = {frame_idx};
    last_measurement = {cx, cy};
    last_frame = frame_idx;
    start_frame = frame_idx;
    peak_speed = std::hypot(vx, vy);
    allow_frame_holds = allow_frame_holds_;
    max_recoveries = max_recoveries_;
}

Track Track::from_observations(const std::vector<Observation>& observations,
                               bool allow_frame_holds, int max_recoveries) {
    std::vector<float> dxs, dys;
    for (size_t i = 0; i + 1 < observations.size(); ++i) {
        const Observation& a = observations[i];
        const Observation& b = observations[i + 1];
        const int dt = std::max(1, b.frame - a.frame);
        dxs.push_back(static_cast<float>((b.cx - a.cx) / dt));
        dys.push_back(static_cast<float>((b.cy - a.cy) / dt));
    }
    float vx = 0.0f, vy = 0.0f;
    if (!dxs.empty()) {
        vx = np_median_f(dxs);
        vy = np_median_f(dys);
    }
    const Observation& last = observations.back();
    Track track(last.cx, last.cy, vx, vy, last.frame, allow_frame_holds, max_recoveries);
    track.history.clear();
    track.tip_history.clear();
    track.frame_history.clear();
    for (const Observation& o : observations) {
        track.history.push_back({o.cx, o.cy});
        // Python multiplies by the np.float32 velocity, so the projections
        // compare in single precision.
        const float proj1 = static_cast<float>(o.p1.x) * vx + static_cast<float>(o.p1.y) * vy;
        const float proj2 = static_cast<float>(o.p2.x) * vx + static_cast<float>(o.p2.y) * vy;
        track.tip_history.push_back(proj1 >= proj2 ? o.p1 : o.p2);
        track.frame_history.push_back(o.frame);
    }
    track.start_frame = observations.front().frame;
    track.last_frame = last.frame;
    track.last_measurement = {last.cx, last.cy};
    track.last_box = last.box;
    track.last_angle = last.angle;
    track.confirmed = true;
    // Lower-contrast tracks may form, but need a longer flight or a landing
    // before they are reportable as shots.
    track.weak_acquisition = false;
    for (const Observation& o : observations)
        if (o.strength < std::max(32.0, 2.0 * std::max(o.threshold, 1))) track.weak_acquisition = true;
    return track;
}

// motion_tracker.py: Track.predict (L909)
Point2d Track::predict() {
    const cv::Mat& s = kf.predict();
    return {s.at<float>(0, 0), s.at<float>(1, 0)};
}

// motion_tracker.py: Track.correct (L913)
void Track::correct(const Candidate& cand, int frame_idx) {
    const int dt = std::max(1, frame_idx - last_frame);
    const double dx = (cand.cx - last_measurement.x) / dt;
    const double dy = (cand.cy - last_measurement.y) / dt;
    const double observed_speed = std::hypot(dx, dy);
    const Point2d direction = observed_speed > 1.0 ? Point2d{dx, dy} : velocity();
    const double previous_peak = std::max(peak_speed, 1.0);
    const double stationary_limit = std::max(2.0, 0.12 * previous_peak);
    const bool was_recovery = misses > 0;
    if (peak_speed > 4.0 && observed_speed <= stationary_limit)
        stationary_hits += 1;
    else
        stationary_hits = 0;
    if (observed_speed <= 0.30 * previous_peak)
        slow_hits += 1;
    else
        slow_hits = 0;
    if (was_recovery) recovery_count += 1;
    last_was_recovery = was_recovery;
    peak_speed = std::max(peak_speed, observed_speed);

    cv::Mat measurement = float_mat(2, 1, {static_cast<float>(cand.cx), static_cast<float>(cand.cy)});
    kf.correct(measurement);
    misses = 0;
    last_box = cand.box;
    last_angle = cand.angle;
    last_measurement = {cand.cx, cand.cy};
    last_frame = frame_idx;
    history.push_back({cand.cx, cand.cy});
    tip_history.push_back(cand.tip(direction.x, direction.y));
    frame_history.push_back(frame_idx);
    impact_search = false;
    impact_start_frame.reset();
    impact_camera_transform.reset();
    impact_structure = cv::Mat();
    impact_wobble_observations.clear();
    wobble_confirmed = false;
    landing_hits.clear();
    if (history.size() > 120) {
        history.erase(history.begin());
        tip_history.erase(tip_history.begin());
        frame_history.erase(frame_history.begin());
    }
}

// motion_tracker.py: Track.velocity (L973)
Point2d Track::velocity() const {
    return {kf.statePost.at<float>(2, 0), kf.statePost.at<float>(3, 0)};
}

// motion_tracker.py: Track.measured_velocity (L977)
Point2d Track::measured_velocity() const {
    if (history.size() < 2) return velocity();
    std::vector<float> dxs, dys;
    const size_t start = std::max<size_t>(1, history.size() >= 5 ? history.size() - 5 : 0);
    for (size_t i = start; i < history.size(); ++i) {
        const int dt = std::max(1, frame_history[i] - frame_history[i - 1]);
        dxs.push_back(static_cast<float>((history[i].x - history[i - 1].x) / dt));
        dys.push_back(static_cast<float>((history[i].y - history[i - 1].y) / dt));
    }
    return {np_median_f(dxs), np_median_f(dys)};
}

// motion_tracker.py: Track.trajectory_prediction (L989)
// Predict from the measured flight path, not from the last blob alone.
Prediction Track::trajectory_prediction(int frame_idx) const {
    const int target_frame = frame_idx;
    if (history.size() < 3) {
        const int dt = std::max(0, target_frame - last_frame);
        const Point2d v = measured_velocity();
        return {{last_measurement.x + v.x * dt, last_measurement.y + v.y * dt}, v, 0.0};
    }
    const int count = std::min<int>(12, static_cast<int>(history.size()));
    const size_t offset = history.size() - count;
    std::vector<double> frames(count), px(count), py(count);
    for (int i = 0; i < count; ++i) {
        frames[i] = frame_history[offset + i];
        px[i] = history[offset + i].x;
        py[i] = history[offset + i].y;
    }
    const double origin_frame = frames.back();
    std::vector<double> times(count);
    for (int i = 0; i < count; ++i) times[i] = frames[i] - origin_frame;
    const int degree = (count >= 6 && frames.back() - frames.front() >= 5) ? 2 : 1;
    const std::vector<double> weights = np_linspace(0.72, 1.0, count);
    std::vector<bool> keep(count, true);

    auto fit = [&](const std::vector<bool>& mask, std::vector<double>& cx, std::vector<double>& cy) {
        std::vector<double> t, x, y, w;
        for (int i = 0; i < count; ++i) {
            if (!mask[i]) continue;
            t.push_back(times[i]);
            x.push_back(px[i]);
            y.push_back(py[i]);
            w.push_back(weights[i]);
        }
        cx = np_polyfit(t, x, degree, w);
        cy = np_polyfit(t, y, degree, w);
    };
    std::vector<double> coeff_x, coeff_y;
    fit(keep, coeff_x, coeff_y);
    std::vector<double> errors(count);
    for (int i = 0; i < count; ++i) {
        const double ex = px[i] - np_polyval(coeff_x, times[i]);
        const double ey = py[i] - np_polyval(coeff_y, times[i]);
        errors[i] = std::sqrt(ex * ex + ey * ey);
    }
    if (count >= 7) {
        const double median = np_median_d(errors);
        std::vector<double> deviations(count);
        for (int i = 0; i < count; ++i) deviations[i] = std::fabs(errors[i] - median);
        const double mad = np_median_d(deviations);
        const double cutoff = std::max(2.0, median + 3.5 * std::max(mad, 0.5));
        std::vector<bool> trimmed(count);
        int kept_count = 0;
        for (int i = 0; i < count; ++i) {
            trimmed[i] = errors[i] <= cutoff;
            kept_count += trimmed[i] ? 1 : 0;
        }
        if (kept_count >= degree + 3 && kept_count != count) {
            keep = trimmed;
            fit(keep, coeff_x, coeff_y);
            std::vector<double> kept_errors;
            for (int i = 0; i < count; ++i) {
                if (!keep[i]) continue;
                const double ex = px[i] - np_polyval(coeff_x, times[i]);
                const double ey = py[i] - np_polyval(coeff_y, times[i]);
                kept_errors.push_back(std::sqrt(ex * ex + ey * ey));
            }
            errors = kept_errors;
        }
    }

    const double t = static_cast<double>(target_frame) - origin_frame;
    Point2d pred{np_polyval(coeff_x, t), np_polyval(coeff_y, t)};
    Point2d vel{np_polyval(np_polyder(coeff_x), t), np_polyval(np_polyder(coeff_y), t)};
    double rms = 0.0;
    if (!errors.empty()) {
        std::vector<double> squares(errors.size());
        for (size_t i = 0; i < errors.size(); ++i) squares[i] = errors[i] * errors[i];
        rms = std::sqrt(np_sum(squares) / static_cast<double>(squares.size()));
    }
    // Perspective makes an approaching target shrink the image velocity
    // sharply; a quadratic fitted through that deceleration eventually
    // predicts the arrow flying backwards. Continue along the last measured
    // segment when the fit reverses.
    const int last_dt = std::max(1, frame_history[frame_history.size() - 1] - frame_history[frame_history.size() - 2]);
    const Point2d recent{(px[count - 1] - px[count - 2]) / last_dt, (py[count - 1] - py[count - 2]) / last_dt};
    const Point2d displacement{pred.x - px[count - 1], pred.y - py[count - 1]};
    if (degree == 2 && (vel.x * recent.x + vel.y * recent.y <= 0 ||
                        displacement.x * recent.x + displacement.y * recent.y < 0)) {
        vel = recent;
        pred = {px[count - 1] + std::max(0.0, t) * recent.x, py[count - 1] + std::max(0.0, t) * recent.y};
    }
    return {pred, vel, rms};
}

// motion_tracker.py: Track.measurement_is_flight (L1062)
// Reject nearby background blobs that do not continue the trajectory.
bool Track::measurement_is_flight(const Candidate& cand, int frame_idx, std::string* reason) const {
    auto veto = [&](const char* name) {
        if (reason) *reason = name;
        return false;
    };
    const int dt = std::max(1, frame_idx - last_frame);
    const double dx = (cand.cx - last_measurement.x) / dt;
    const double dy = (cand.cy - last_measurement.y) / dt;
    const double speed = std::hypot(dx, dy);
    const Prediction prediction = trajectory_prediction(frame_idx);
    const Point2d expected = prediction.pred;
    const double vx = prediction.velocity.x, vy = prediction.velocity.y;
    const double fit_rms = prediction.rms;
    const double expected_speed = std::max(std::hypot(vx, vy), 1.0);
    const Point2d mv = measured_velocity();
    const double recent_speed = std::max(std::hypot(mv.x, mv.y), 1.0);
    const float dir_x = static_cast<float>(vx) / static_cast<float>(expected_speed);
    const float dir_y = static_cast<float>(vy) / static_cast<float>(expected_speed);
    const float err_x = static_cast<float>(cand.cx - expected.x);
    const float err_y = static_cast<float>(cand.cy - expected.y);
    const double along_error = std::fabs(static_cast<double>(err_x * dir_x + err_y * dir_y));
    const double cross_error = std::fabs(static_cast<double>(err_x * dir_y - err_y * dir_x));
    // The cross-track allowance is resolution and speed relative.
    const double base = std::max(2.0, 0.26 * std::max(peak_speed, expected_speed));
    double along_limit = std::max({2.0 * base, 0.60 * expected_speed * dt, 2.8 * fit_rms + base});
    double cross_limit = std::max({base, 0.24 * expected_speed * dt, 2.0 * fit_rms + 0.5 * base});
    // The corridor is at least as wide as the disagreement between the
    // quadratic forecast and continuing the last measured velocity.
    const double model_spread = std::hypot(expected.x - (last_measurement.x + mv.x * dt),
                                           expected.y - (last_measurement.y + mv.y * dt));
    along_limit += model_spread;
    cross_limit += model_spread;

    // Duplicated/interpolated frames can hold a strongly moving arrow nearly
    // still; admit at most two such holds near the fitted path.
    const bool slow_hold = allow_frame_holds && slow_hits < 2 &&
                           speed <= 0.30 * std::max(peak_speed, expected_speed) &&
                           std::hypot(err_x, err_y) <= std::max(1.25 * base, 0.45 * expected_speed * dt + base) &&
                           cand.motion_fraction >= 0.08;
    if (slow_hold) {
        const double hold_limit = std::max(1.25 * base, 0.45 * expected_speed * dt + base);
        along_limit = std::max(along_limit, hold_limit);
        cross_limit = std::max(cross_limit, hold_limit);
    }

    if (speed < std::max(1.5, 0.07 * peak_speed) && !slow_hold) return veto("too_slow");
    if (speed > 2.4 * std::max({recent_speed, expected_speed, peak_speed * 0.5})) return veto("too_fast");
    if (speed > 0.0 && expected_speed > 1.0) {
        const double direction_error = std::fabs(
            py_mod(np_degrees(std::atan2(dy, dx)) - np_degrees(std::atan2(vy, vx)) + 180.0, 360.0) - 180.0);
        if (direction_error > 45.0 && !slow_hold) return veto("direction");
    }
    if (along_error > along_limit || cross_error > cross_limit)
        return veto(along_error > along_limit ? "along_corridor" : "cross_corridor");
    if (cand.aspect >= 1.35) {
        const double direction_angle = np_degrees(std::atan2(vy, vx));
        if (angle_difference(cand.angle, direction_angle) > 82.0 && !slow_hold) return veto("streak_angle");
    }
    return true;
}

// motion_tracker.py: Track.begin_impact_search (L1292)
void Track::begin_impact_search(int frame_idx) {
    if (!impact_search) {
        impact_search = true;
        impact_start_frame = frame_idx;
        impact_camera_transform = cv::Matx33d::eye();
        impact_residuals.clear();
        impact_wobble_observations.clear();
        wobble_confirmed = false;
    }
}

void Track::push_residual(cv::Mat residual) {
    impact_residuals.push_back(std::move(residual));
    while (impact_residuals.size() > kResidualMax) impact_residuals.pop_front();
}

// motion_tracker.py: Track.remember_impact_background (L1304)
void Track::remember_impact_background(const cv::Mat& aligned_previous, const Params& params) {
    const double x = last_measurement.x, y = last_measurement.y;
    const Point2d v = measured_velocity();
    // Enough prearrival context for the whole shaft after impact.
    const double radius = std::max(2.0 * params.search_px, 4.0 * std::hypot(v.x, v.y));
    const int h = aligned_previous.rows, w = aligned_previous.cols;
    const int x0 = std::max(0, static_cast<int>(x - radius));
    const int y0 = std::max(0, static_cast<int>(y - radius));
    const int x1 = std::min(w, static_cast<int>(x + radius + 1));
    const int y1 = std::min(h, static_cast<int>(y + radius + 1));
    if (x1 > x0 && y1 > y0) {
        impact_references.emplace_back(aligned_previous, Box{x0, y0, x1 - x0, y1 - y0});
        while (impact_references.size() > kReferenceMax) impact_references.pop_front();
    }
}

// motion_tracker.py: Track.impact_difference (L1323)
std::pair<cv::Mat, int> Track::impact_difference(const cv::Mat& gray, const cv::Mat& fallback,
                                                 int threshold, int tolerance) {
    if (impact_references.empty()) return {fallback, threshold};
    const FramePatch& reference = impact_references.front();
    cv::Mat difference = reference.residual(gray, tolerance);
    // A landed shaft introduces edges in the current image; a disappeared
    // shaft over a flat current patch does not.
    static const cv::Mat five = cv::Mat::ones(5, 5, CV_8U);
    static const cv::Mat three = cv::Mat::ones(3, 3, CV_8U);
    cv::Mat local_detail;
    cv::morphologyEx(gray, local_detail, cv::MORPH_GRADIENT, five);
    const int level = std::max(3, py_round_int(0.12 * threshold));
    cv::Mat detailed = local_detail >= level;  // 0 / 255
    detailed.setTo(1, detailed);               // Python's astype(np.uint8): 0 / 1
    cv::Mat structured;
    cv::dilate(detailed, structured, three);
    impact_structure = structured;
    const int local_threshold = adaptive_diff_threshold(difference, reference.bounds(), threshold);
    return {difference, local_threshold};
}

namespace {
// motion_tracker.py: Track._line_support (L1347). Pixels under a thick line,
// drawn as Python draws it on a full frame, but only over the line's own
// bounding box: integer translation does not change OpenCV's raster.
std::pair<double, double> line_support(const cv::Mat& image, cv::Point p1, cv::Point p2,
                                       int threshold, int thickness = 3) {
    const int t = std::max(1, thickness);
    const int pad = t + 2;
    cv::Rect rect(std::min(p1.x, p2.x) - pad, std::min(p1.y, p2.y) - pad,
                  std::abs(p1.x - p2.x) + 2 * pad + 1, std::abs(p1.y - p2.y) + 2 * pad + 1);
    rect &= cv::Rect(0, 0, image.cols, image.rows);
    if (rect.empty()) return {0.0, 0.0};
    cv::Mat sample = cv::Mat::zeros(rect.size(), CV_8U);
    cv::line(sample, p1 - rect.tl(), p2 - rect.tl(), cv::Scalar(255), t);
    std::vector<uint8_t> values;
    uint64_t above = 0;
    for (int y = 0; y < rect.height; ++y) {
        const uint8_t* s = sample.ptr<uint8_t>(y);
        const uint8_t* im = image.ptr<uint8_t>(rect.y + y) + rect.x;
        for (int x = 0; x < rect.width; ++x) {
            if (!s[x]) continue;
            values.push_back(im[x]);
            if (im[x] >= threshold) ++above;
        }
    }
    if (values.empty()) return {0.0, 0.0};
    const double fraction = static_cast<double>(above) / static_cast<double>(values.size());
    return {fraction, np_percentile_u8(values, 85)};
}
}  // namespace

// motion_tracker.py: Track.impact_window (L1358)
// Where the wobble search looks; none when the track has no measured motion.
std::optional<ImpactWindow> Track::impact_window(const Params& params) const {
    if (tip_history.empty()) return std::nullopt;
    const float origin_x = static_cast<float>(tip_history.back().x);
    const float origin_y = static_cast<float>(tip_history.back().y);
    const Point2d v = measured_velocity();
    const double speed = std::hypot(v.x, v.y);
    if (speed < 1.0) return std::nullopt;
    const float dir_x = static_cast<float>(v.x) / static_cast<float>(speed);
    const float dir_y = static_cast<float>(v.y) / static_cast<float>(speed);
    const float lead = static_cast<float>(0.35 * speed);
    ImpactWindow window;
    window.x = origin_x + lead * dir_x;
    window.y = origin_y + lead * dir_y;
    window.radius = std::max(1.5 * params.search_px, 3.0 * speed);
    window.speed = speed;
    return window;
}

namespace {
// An axis as np.float32([np.cos(np.radians(a)), np.sin(np.radians(a))]):
// in single precision when `a` is a float32 value, in double precision
// and then rounded when it is a Python float.
cv::Point2f unit_axis(double angle, bool angle_is_float) {
    if (angle_is_float) {
        const float r = np_radians_f(static_cast<float>(angle));
        return {std::cos(r), std::sin(r)};
    }
    const double r = np_radians(angle);
    return {static_cast<float>(std::cos(r)), static_cast<float>(std::sin(r))};
}

// np.median(points, axis=0) of float32 points.
cv::Point2f median_point(const std::vector<cv::Point2f>& points) {
    std::vector<float> xs, ys;
    for (const cv::Point2f& p : points) {
        xs.push_back(p.x);
        ys.push_back(p.y);
    }
    return {np_median_f(xs), np_median_f(ys)};
}

// motion_tracker.py: _wobble_consensus.spread:
// float(np.median(np.linalg.norm(points - np.median(points, axis=0), axis=1))).
double spread_of(const std::vector<cv::Point2f>& points) {
    const cv::Point2f centre = median_point(points);
    std::vector<float> norms;
    for (const cv::Point2f& p : points) norms.push_back(norm_f(p.x - centre.x, p.y - centre.y));
    return np_median_f(norms);
}

struct Swing {
    std::vector<int> members;  // indices into the observations, ascending
    double centre_angle = 0.0;
};

// motion_tracker.py: _wobble_consensus (L476)
// The largest set of wobble lines that agree on one shaft and one pivot.
std::optional<Swing> wobble_consensus(const std::vector<WobbleObservation>& observations,
                                      const Params& params) {
    const int n = static_cast<int>(observations.size());
    if (n < 4) return std::nullopt;
    std::vector<int> frames(n);
    std::vector<cv::Point2f> pivots(n), frees(n);
    std::vector<float> angles(n), lengths(n);
    for (int i = 0; i < n; ++i) {
        const WobbleObservation& o = observations[i];
        frames[i] = o.frame;
        pivots[i] = {static_cast<float>(o.pivot.x), static_cast<float>(o.pivot.y)};
        frees[i] = {static_cast<float>(o.free.x), static_cast<float>(o.free.y)};
        angles[i] = static_cast<float>(o.angle);
        lengths[i] = static_cast<float>(o.length);
    }
    const double across_limit = std::max(12.0, 0.30 * params.search_px);

    auto agreeing = [&](cv::Point2f centre, double centre_angle, bool angle_is_float, double length) {
        const cv::Point2f axis = unit_axis(centre_angle, angle_is_float);
        const cv::Point2f normal(-axis.y, axis.x);
        // numpy compares the float32 projections with these limits in
        // float32 (NEP 50: a Python float takes the array's type).
        const float across_f = static_cast<float>(across_limit);
        const float along_f = static_cast<float>(std::max(across_limit, 0.25 * length));
        std::map<int, std::pair<double, int>> chosen;
        for (int i = 0; i < n; ++i) {
            const float dx = pivots[i].x - centre.x, dy = pivots[i].y - centre.y;
            const float along = dx * axis.x + dy * axis.y;
            const float across = dx * normal.x + dy * normal.y;
            if (direction_difference(angles[i], centre_angle) > WOBBLE_MAX_SWING_DEG ||
                std::fabs(across) > across_f || std::fabs(along) > along_f)
                continue;
            const double distance = std::fabs(static_cast<double>(across)) + 0.5 * std::fabs(static_cast<double>(along));
            auto it = chosen.find(frames[i]);
            if (it == chosen.end() || distance < it->second.first) chosen[frames[i]] = {distance, i};
        }
        std::vector<int> members;
        for (const auto& [frame, item] : chosen) members.push_back(item.second);
        std::sort(members.begin(), members.end());
        return members;
    };
    auto pick = [](const std::vector<cv::Point2f>& points, const std::vector<int>& members) {
        std::vector<cv::Point2f> out;
        for (int i : members) out.push_back(points[i]);
        return out;
    };

    // Both ends of an end-on arrow can gather the same frames. The embedded
    // end stays where it is while the free end swings: among sets the right
    // way round, most frames win, then the stiller pivot.
    std::vector<int> best;
    bool have_best = false;
    size_t best_count = 0;
    double best_spread = 0.0;
    for (int i = 0; i < n; ++i) {
        const std::vector<int> members = agreeing(pivots[i], angles[i], true, lengths[i]);
        if (members.size() < 2) continue;
        const double pivot_spread = spread_of(pick(pivots, members));
        if (pivot_spread > WOBBLE_PIVOT_STILLNESS * spread_of(pick(frees, members))) continue;
        // key = (len(members), -pivot_spread), the larger wins
        if (!have_best || members.size() > best_count ||
            (members.size() == best_count && -pivot_spread > -best_spread)) {
            best = members;
            best_count = members.size();
            best_spread = pivot_spread;
            have_best = true;
        }
    }
    auto mean_angle = [&](const std::vector<int>& members) {
        std::vector<double> chosen_angles;
        for (int i : members) chosen_angles.push_back(angles[i]);
        return mean_direction(chosen_angles);
    };
    for (int round = 0; round < 2; ++round) {
        if (best.size() < 4) return std::nullopt;
        std::vector<float> chosen_lengths;
        for (int i : best) chosen_lengths.push_back(lengths[i]);
        best = agreeing(median_point(pick(pivots, best)), mean_angle(best), false, np_median_f(chosen_lengths));
    }
    if (best.size() < 4) return std::nullopt;
    int lo = frames[best.front()], hi = lo;
    for (int i : best) {
        lo = std::min(lo, frames[i]);
        hi = std::max(hi, frames[i]);
    }
    if (hi - lo < 5) return std::nullopt;
    return Swing{best, mean_angle(best)};
}

// cv2.remap of float32 points, INTER_LINEAR with BORDER_REPLICATE, as float32.
std::vector<float> sample_at(const cv::Mat& image, const std::vector<cv::Point2f>& points) {
    const int n = static_cast<int>(points.size());
    cv::Mat map_x(1, n, CV_32F), map_y(1, n, CV_32F);
    for (int i = 0; i < n; ++i) {
        map_x.at<float>(0, i) = points[i].x;
        map_y.at<float>(0, i) = points[i].y;
    }
    cv::Mat out, out_f;
    cv::remap(image, out, map_x, map_y, cv::INTER_LINEAR, cv::BORDER_REPLICATE);
    out.convertTo(out_f, CV_32F);
    return std::vector<float>(out_f.begin<float>(), out_f.end<float>());
}

// motion_tracker.py: Track._trace_tip.contrast: mean of the two sides minus
// the line itself, per point. `points` are already float32.
std::vector<float> line_contrast(const cv::Mat& image, const std::vector<cv::Point2f>& points,
                                 cv::Point2f offset) {
    std::vector<cv::Point2f> plus, minus;
    for (const cv::Point2f& p : points) {
        plus.push_back({p.x + offset.x, p.y + offset.y});
        minus.push_back({p.x - offset.x, p.y - offset.y});
    }
    const std::vector<float> a = sample_at(image, plus), b = sample_at(image, minus), c = sample_at(image, points);
    std::vector<float> out(points.size());
    for (size_t i = 0; i < points.size(); ++i) out[i] = 0.5f * (a[i] + b[i]) - c[i];
    return out;
}

// np.arange(start, stop, step) for floats: ceil((stop - start) / step)
// values. numpy sets the first two and fills the rest as start + i * delta,
// with delta read back as their difference.
std::vector<double> np_arange(double start, double stop, double step) {
    const long count = static_cast<long>(std::max(0.0, std::ceil((stop - start) / step)));
    std::vector<double> out;
    if (count > 0) out.push_back(start);
    if (count > 1) out.push_back(start + step);
    const double delta = count > 1 ? out[1] - out[0] : step;
    for (long i = 2; i < count; ++i) out.push_back(start + static_cast<double>(i) * delta);
    return out;
}

bool inside_frame(const std::vector<cv::Point2d>& points, int w, int h) {
    double min_x = INFINITY, max_x = -INFINITY, min_y = INFINITY, max_y = -INFINITY;
    for (const cv::Point2d& p : points) {
        min_x = std::min(min_x, p.x);
        max_x = std::max(max_x, p.x);
        min_y = std::min(min_y, p.y);
        max_y = std::max(max_y, p.y);
    }
    return 0 <= min_x && max_x < w - 1 && 0 <= min_y && max_y < h - 1;
}

std::vector<cv::Point2f> as_float(const std::vector<cv::Point2d>& points) {
    std::vector<cv::Point2f> out;
    for (const cv::Point2d& p : points) out.push_back({static_cast<float>(p.x), static_cast<float>(p.y)});
    return out;
}
}  // namespace

// motion_tracker.py: Track.observe_impact_wobble (L1375)
// Confirm an embedded arrow from a stable pivot and swinging shaft.
std::optional<Point2d> Track::observe_impact_wobble(const cv::Mat& pair_diff,
                                                    const cv::Mat& impact_diff, int threshold,
                                                    const Params& params, int frame_idx,
                                                    const cv::Mat* gray) {
    if (wobble_confirmed || tip_history.empty()) return std::nullopt;
    if (pair_diff.size() != impact_diff.size()) return std::nullopt;

    const std::optional<ImpactWindow> window = impact_window(params);
    if (!window) return std::nullopt;
    const float expected_x = window->x, expected_y = window->y;
    const double speed = window->speed;
    const float radius_f = static_cast<float>(window->radius);
    const int h = pair_diff.rows, w = pair_diff.cols;
    const int x0 = std::max(0, static_cast<int>(std::floor(expected_x - radius_f)));
    const int y0 = std::max(0, static_cast<int>(std::floor(expected_y - radius_f)));
    const int x1 = std::min(w, static_cast<int>(std::ceil(expected_x + radius_f + 1.0f)));
    const int y1 = std::min(h, static_cast<int>(std::ceil(expected_y + radius_f + 1.0f)));
    if (x1 <= x0 || y1 <= y0) return std::nullopt;

    // Propose the complete shaft from the prearrival difference; pairwise
    // support is still mandatory below.
    const cv::Mat local = impact_diff(cv::Rect(x0, y0, x1 - x0, y1 - y0));
    const int line_threshold = std::max(8, py_round_int(0.62 * threshold));
    cv::Mat binary = local >= line_threshold;
    static const cv::Mat three = cv::Mat::ones(3, 3, CV_8U);
    cv::morphologyEx(binary, binary, cv::MORPH_CLOSE, three);
    const int min_length = std::max(16, py_round_int(0.24 * params.search_px));
    std::vector<cv::Vec4i> lines;
    cv::HoughLinesP(binary, lines, 1, kPi / 360.0, std::max(8, py_round_int(0.18 * min_length)),
                    min_length, std::max(6, py_round_int(0.14 * params.search_px)));

    struct Proposal {
        double score;
        cv::Point2f pivot, free;
        double angle, length;
    };
    std::vector<Proposal> candidates;
    const double pivot_limit = std::max(0.70 * params.search_px, 1.15 * speed);
    const double strength_limit = std::max(15.0, 1.10 * threshold);
    for (const cv::Vec4i& l : lines) {
        const cv::Point2f p1(static_cast<float>(l[0] + x0), static_cast<float>(l[1] + y0));
        const cv::Point2f p2(static_cast<float>(l[2] + x0), static_cast<float>(l[3] + y0));
        const double length = norm_f(p2.x - p1.x, p2.y - p1.y);
        if (length < min_length) continue;
        const auto [pair_support, pair_strength] =
            line_support(pair_diff, int_point(p1.x, p1.y), int_point(p2.x, p2.y), line_threshold);
        const auto [impact_support, impact_strength] =
            line_support(impact_diff, int_point(p1.x, p1.y), int_point(p2.x, p2.y), line_threshold);
        if (std::min(pair_support, impact_support) < 0.38 ||
            std::min(pair_strength, impact_strength) < strength_limit)
            continue;
        // Either end may be the embedded one; the frames decide, since only
        // the embedded end stays put (wobble_consensus).
        for (const auto& [pivot, free] : {std::pair{p1, p2}, std::pair{p2, p1}}) {
            const double pivot_error = norm_f(pivot.x - expected_x, pivot.y - expected_y);
            if (pivot_error > pivot_limit) continue;
            // The pivot must be an end of the shaft: past an embedded tip
            // there is only target face, while a shaking seam carries on.
            const float divisor = static_cast<float>(std::max(length, 1e-6));
            const cv::Point2f outward((pivot.x - free.x) / divisor, (pivot.y - free.y) / divisor);
            const float near = 4.0f;
            const float far = static_cast<float>(std::max(10.0, 0.25 * length));
            const auto [beyond, beyond_strength] = line_support(
                impact_diff, int_point(pivot.x + near * outward.x, pivot.y + near * outward.y),
                int_point(pivot.x + far * outward.x, pivot.y + far * outward.y), line_threshold);
            (void)beyond_strength;
            if (beyond > 0.5) continue;
            const double angle = np_degrees_f(std::atan2(free.y - pivot.y, free.x - pivot.x));
            const double score = pivot_error - 0.08 * length - 10.0 * std::min(pair_support, impact_support);
            candidates.push_back({score, pivot, free, angle, length});
        }
    }

    // Keep a few distinct lines per frame rather than only the best: which
    // of them is the arrow only shows across frames.
    std::stable_sort(candidates.begin(), candidates.end(),
                     [](const Proposal& a, const Proposal& b) { return a.score < b.score; });
    std::vector<Proposal> kept;
    for (const Proposal& item : candidates) {
        bool duplicate = false;
        for (const Proposal& other : kept) {
            if (norm_f(item.pivot.x - other.pivot.x, item.pivot.y - other.pivot.y) < 6.0f &&
                direction_difference(item.angle, other.angle) < 4.0) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) continue;
        kept.push_back(item);
        if (static_cast<int>(kept.size()) >= WOBBLE_LINES_PER_FRAME) break;
    }

    if (!impact_wobble_observations.empty() && frame_idx - impact_wobble_observations.back().frame > 3)
        impact_wobble_observations.clear();
    for (const Proposal& item : kept) {
        impact_wobble_observations.push_back(
            {frame_idx, {item.pivot.x, item.pivot.y}, {item.free.x, item.free.y}, item.angle, item.length});
        while (impact_wobble_observations.size() > kWobbleMax) impact_wobble_observations.pop_front();
    }

    const std::vector<WobbleObservation> observations(impact_wobble_observations.begin(),
                                                      impact_wobble_observations.end());
    const std::optional<Swing> swing = wobble_consensus(observations, params);
    if (!swing) return std::nullopt;
    std::vector<cv::Point2f> pivots, frees;
    std::vector<float> lengths;
    std::vector<double> offsets;
    for (int i : swing->members) {
        const WobbleObservation& o = observations[i];
        pivots.push_back({static_cast<float>(o.pivot.x), static_cast<float>(o.pivot.y)});
        frees.push_back({static_cast<float>(o.free.x), static_cast<float>(o.free.y)});
        lengths.push_back(static_cast<float>(o.length));
        offsets.push_back(signed_direction(static_cast<float>(o.angle), swing->centre_angle));
    }
    const cv::Point2f axis = unit_axis(swing->centre_angle, false);
    float free_spread = 0.0f;
    for (const cv::Point2f& a : frees)
        for (const cv::Point2f& b : frees) free_spread = std::max(free_spread, norm_f(a.x - b.x, a.y - b.y));
    const auto [lo, hi] = std::minmax_element(offsets.begin(), offsets.end());
    const double angle_span = *hi - *lo;
    const double median_length = np_median_f(lengths);
    // A pivot that stays put through four frames while the shaft swings is
    // the impact evidence; the length bar only keeps out specks.
    if (median_length < WOBBLE_MIN_LENGTH * params.search_px ||
        free_spread < std::max(18.0, 0.12 * median_length) || angle_span < 4.0)
        return std::nullopt;
    wobble_confirmed = true;
    // Hough segments stop short of the tip and never run past it: take a
    // robust quarter from the tip end along the shaft, and the median across.
    const cv::Point2f centre = median_point(pivots);
    const cv::Point2f normal(-axis.y, axis.x);
    std::vector<float> along, across;
    for (const cv::Point2f& p : pivots) {
        const float dx = p.x - centre.x, dy = p.y - centre.y;
        along.push_back(dx * axis.x + dy * axis.y);
        across.push_back(dx * normal.x + dy * normal.y);
    }
    const float a25 = static_cast<float>(np_percentile_f(along, 25));
    const float across_median = np_median_f(across);
    const float pivot_x = (centre.x + axis.x * a25) + normal.x * across_median;
    const float pivot_y = (centre.y + axis.y * a25) + normal.y * across_median;
    if (gray == nullptr) return Point2d{pivot_x, pivot_y};
    // The shaft as it lies in this frame, if this frame saw it.
    for (int i : swing->members) {
        if (observations[i].frame == frame_idx)
            return trace_tip(*gray, pivot_x, pivot_y, observations[i].angle, true, median_length, params);
    }
    return trace_tip(*gray, pivot_x, pivot_y, swing->centre_angle, false, median_length, params);
}

// motion_tracker.py: Track._trace_tip (L1564)
// Follow the shaft past a pivot that Hough left short of the tip: walk
// along the thin line darker (or lighter) than both its sides, and accept
// the walk only where the prearrival view showed no such line.
Point2d Track::trace_tip(const cv::Mat& gray, float pivot_x, float pivot_y, double direction,
                         bool direction_is_float, double length, const Params& params) const {
    const cv::Point2f unit = unit_axis(direction, direction_is_float);
    const cv::Point2f out(-unit.x, -unit.y);  // towards the tip
    const cv::Point2f side(-out.y, out.x);
    const double width = std::max(3.0, 0.05 * params.search_px);
    const float width_f = static_cast<float>(width);
    const cv::Point2f offset(width_f * side.x, width_f * side.y);
    const int h = gray.rows, w = gray.cols;
    const Point2d pivot{pivot_x, pivot_y};

    // Where is the line, and which way does it contrast?
    const double reach = 0.8 * std::max(length, static_cast<double>(params.search_px));
    const double spread = std::max(4.0, 0.12 * params.search_px);
    const std::vector<double> lateral_offsets = np_arange(-spread, spread + 0.25, 0.5);
    const std::vector<double> steps = np_arange(0.0, 6.5, 1.0);
    std::vector<cv::Point2d> grid;
    for (double o : lateral_offsets)
        for (double s : steps)
            grid.push_back({(static_cast<double>(pivot_x) + s * static_cast<double>(out.x)) + o * static_cast<double>(side.x),
                            (static_cast<double>(pivot_y) + s * static_cast<double>(out.y)) + o * static_cast<double>(side.y)});
    if (!inside_frame(grid, w, h)) return pivot;
    const std::vector<float> grid_contrast = line_contrast(gray, as_float(grid), offset);
    const size_t per_row = steps.size();
    std::vector<float> found;
    for (size_t r = 0; r < lateral_offsets.size(); ++r) {
        std::vector<float> row(grid_contrast.begin() + r * per_row, grid_contrast.begin() + (r + 1) * per_row);
        found.push_back(np_median_f(row));
    }
    size_t strongest = 0;
    for (size_t i = 1; i < found.size(); ++i)
        if (std::fabs(found[i]) > std::fabs(found[strongest])) strongest = i;
    const float polarity = found[strongest] >= 0 ? 1.0f : -1.0f;
    const double level = std::fabs(static_cast<double>(found[strongest]));
    if (level < 8.0) return pivot;
    double lateral = lateral_offsets[strongest];

    std::vector<cv::Point2d> walked;
    std::vector<double> recent{level};
    int gap = 0;
    const std::vector<double> trial_steps = np_arange(-1.5, 1.75, 0.5);
    for (double step : np_arange(1.0, reach, 1.0)) {
        std::vector<double> trial_offsets;
        for (double t : trial_steps) trial_offsets.push_back(lateral + t);
        std::vector<cv::Point2d> trial;
        for (double t : trial_offsets)
            trial.push_back({(static_cast<double>(pivot_x) + static_cast<double>(out.x) * step) + t * static_cast<double>(side.x),
                             (static_cast<double>(pivot_y) + static_cast<double>(out.y) * step) + t * static_cast<double>(side.y)});
        if (!inside_frame(trial, w, h)) break;
        std::vector<float> values = line_contrast(gray, as_float(trial), offset);
        for (float& v : values) v = polarity * v;
        size_t best = 0;
        for (size_t i = 1; i < values.size(); ++i)
            if (values[i] > values[best]) best = i;
        std::vector<double> last_ten(recent.end() - std::min<size_t>(10, recent.size()), recent.end());
        // An np.float32 compared with a Python float: in float32.
        if (values[best] >= static_cast<float>(std::max(6.0, 0.4 * np_median_d(last_ten)))) {
            lateral = trial_offsets[best];
            walked.push_back(trial[best]);
            recent.push_back(values[best]);
            gap = 0;
        } else {
            gap += 1;
            if (gap > 3) break;
        }
    }
    if (walked.empty()) return pivot;
    if (impact_references.empty() || impact_references.front().image().empty())
        return {walked.back().x, walked.back().y};
    // The walk ends where the line was already there before the arrow came.
    const FramePatch& reference = impact_references.front();
    const cv::Vec4i bounds = reference.bounds();
    const int ih = reference.image().rows, iw = reference.image().cols;
    const std::vector<cv::Point2f> path = as_float(walked);
    std::vector<cv::Point2f> local;
    const float right = static_cast<float>(iw - 1 - width), bottom = static_cast<float>(ih - 1 - width);
    for (const cv::Point2f& p : path) {
        const cv::Point2f q(p.x - static_cast<float>(bounds[0]), p.y - static_cast<float>(bounds[1]));
        if (!(q.x >= width_f && q.x < right && q.y >= width_f && q.y < bottom)) return pivot;
        local.push_back(q);
    }
    const std::vector<float> before = line_contrast(reference.image(), local, offset);
    const std::vector<float> now = line_contrast(gray, path, offset);
    size_t end = 0;
    int run = 0;
    for (size_t i = 0; i < path.size(); ++i) {
        const bool was_there = polarity * before[i] >= 0.5f * (polarity * now[i]);
        run = was_there ? run + 1 : 0;
        if (run >= 3) break;
        if (!was_there) end = i + 1;
    }
    if (end == 0) return pivot;
    return {walked[end - 1].x, walked[end - 1].y};
}

// motion_tracker.py: Track.stable_landing (L1666)
// Hold a proposed landing until the same point is found again.
std::optional<Point2d> Track::stable_landing(const std::optional<Point2d>& point, int frame_idx,
                                             const Params& params) {
    if (!point) return std::nullopt;
    if (!landing_hits.empty() && frame_idx - landing_hits.back().frame > 4) landing_hits.clear();
    landing_hits.push_back({frame_idx, point->x, point->y});
    while (landing_hits.size() > kLandingHitsMax) landing_hits.pop_front();
    if (landing_hits.size() < kLandingHitsMax) return std::nullopt;
    std::vector<Point2d> points;
    for (const auto& hit : landing_hits) points.push_back({hit.x, hit.y});
    const Point2d centre = median_points_f(points);
    float spread = 0.0f;
    for (const Point2d& p : points)
        spread = std::max(spread, norm_f(static_cast<float>(p.x) - static_cast<float>(centre.x),
                                         static_cast<float>(p.y) - static_cast<float>(centre.y)));
    if (spread > std::max(6.0, 0.10 * params.search_px)) return std::nullopt;
    return centre;
}

// motion_tracker.py: Track.persistent_impact (L1693)
// Find a stable new shaft/change in a forward trajectory corridor.
std::optional<Point2d> Track::persistent_impact(int threshold, const Params& params,
                                                cv::Size frame_shape) const {
    if (impact_residuals.size() < 5 || tip_history.empty()) return std::nullopt;
    DetectParams detect = detect_params(params);
    detect.thresh = std::max(8, py_round_int(0.62 * threshold));
    detect.min_area = std::max(2, static_cast<int>(params.min_area * 0.08));
    detect.max_area = std::max(params.max_area, static_cast<int>(params.max_area * 2));
    detect.min_aspect = 10;
    detect.max_aspect = std::max(200, params.max_aspect);

    const float origin_x = static_cast<float>(tip_history.back().x);
    const float origin_y = static_cast<float>(tip_history.back().y);
    const Point2d v = measured_velocity();
    const double vx = v.x, vy = v.y;
    const double speed = std::hypot(vx, vy);
    if (speed < 1.0) return std::nullopt;
    const float dir_x = static_cast<float>(vx) / static_cast<float>(speed);
    const float dir_y = static_cast<float>(vy) / static_cast<float>(speed);
    // A landing must be close to the one-frame continuation of the last tip.
    const double forward = std::max(0.65 * params.search_px, speed * 2.0);
    const double width = std::max(6.0, 0.22 * params.search_px);
    const double back = last_box ? std::max(width, static_cast<double>(std::max(last_box->w, last_box->h))) : width;
    const float start_x = origin_x - dir_x * static_cast<float>(back);
    const float start_y = origin_y - dir_y * static_cast<float>(back);
    const float end_x = origin_x + dir_x * static_cast<float>(forward);
    const float end_y = origin_y + dir_y * static_cast<float>(forward);
    const int thickness = std::max(3, py_round_int(2.0 * width));
    const cv::Point start = int_point(start_x, start_y), end = int_point(end_x, end_y);

    // Python takes the median of every residual over the whole frame and then
    // keeps only the corridor; the median is computed over the corridor's
    // bounding box alone, which leaves the same image.
    const int pad = thickness + 2;
    cv::Rect area(std::min(start.x, end.x) - pad, std::min(start.y, end.y) - pad,
                  std::abs(start.x - end.x) + 2 * pad + 1, std::abs(start.y - end.y) + 2 * pad + 1);
    area &= cv::Rect(0, 0, frame_shape.width, frame_shape.height);
    cv::Mat persistent = cv::Mat::zeros(frame_shape, CV_8U);
    if (!area.empty()) {
        cv::Mat corridor = cv::Mat::zeros(area.size(), CV_8U);
        cv::line(corridor, start - area.tl(), end - area.tl(), cv::Scalar(255), thickness);
        const size_t n = impact_residuals.size();
        std::vector<uint8_t> stack(n);
        for (int y = 0; y < area.height; ++y) {
            const uint8_t* c = corridor.ptr<uint8_t>(y);
            uint8_t* out = persistent.ptr<uint8_t>(area.y + y) + area.x;
            for (int x = 0; x < area.width; ++x) {
                if (!c[x]) continue;
                for (size_t i = 0; i < n; ++i) stack[i] = impact_residuals[i].ptr<uint8_t>(area.y + y)[area.x + x];
                std::sort(stack.begin(), stack.end());
                // np.median(...).astype(np.uint8): an even count averages
                // the middle pair, then truncates.
                const int median = n % 2 == 1 ? stack[n / 2] : (stack[n / 2 - 1] + stack[n / 2]) / 2;
                out[x] = static_cast<uint8_t>(median & c[x]);
            }
        }
    }
    const std::vector<Candidate> candidates = find_candidates(persistent, detect);
    if (candidates.empty()) return std::nullopt;

    const double direction_angle = np_degrees(std::atan2(vy, vx));
    const float expected_x = origin_x + dir_x * static_cast<float>(0.35 * speed);
    const float expected_y = origin_y + dir_y * static_cast<float>(0.35 * speed);
    std::optional<std::pair<double, Point2d>> best;
    for (const Candidate& cand : candidates) {
        const Point2d raw_tip = cand.tip(vx, vy);
        float tip_x = static_cast<float>(raw_tip.x), tip_y = static_cast<float>(raw_tip.y);
        const float delta_x = tip_x - origin_x, delta_y = tip_y - origin_y;
        const double along = delta_x * dir_x + delta_y * dir_y;
        const double perpendicular = std::fabs(static_cast<double>(delta_x * dir_y - delta_y * dir_x));
        if (!(-0.5 * width <= along && along <= forward) || perpendicular > width) continue;
        const double axis_error = angle_difference(cand.angle, direction_angle);
        // Only a shaft-like object aligned with the incoming flight, or a
        // strong compact change next to a recent prearrival reference.
        const bool compact = cand.aspect < 1.6;
        if (compact) {
            if (impact_references.empty() ||
                cand.strength < std::max(20.0, 1.8 * detect.thresh) ||
                norm_f(delta_x, delta_y) > std::max(width, speed))
                continue;
            tip_x = static_cast<float>(cand.cx);
            tip_y = static_cast<float>(cand.cy);
        } else if (axis_error > 35.0) {
            continue;
        }
        const cv::Rect box(cand.box.x, cand.box.y, cand.box.w, cand.box.h);
        const cv::Mat support = persistent(box) > detect.thresh;
        if (cv::countNonZero(support) == 0) continue;
        bool faded = false;
        const size_t n = impact_residuals.size();
        for (size_t i = (n >= 2 ? n - 2 : 0); i < n; ++i) {
            const cv::Mat region = impact_residuals[i](box);
            int total = 0, lit = 0;
            for (int y = 0; y < box.height; ++y) {
                const uint8_t* s = support.ptr<uint8_t>(y);
                const uint8_t* r = region.ptr<uint8_t>(y);
                for (int x = 0; x < box.width; ++x) {
                    if (!s[x]) continue;
                    ++total;
                    if (r[x] > detect.thresh) ++lit;
                }
            }
            if (static_cast<double>(lit) / total < 0.6) faded = true;
        }
        if (faded) continue;
        if (!impact_structure.empty()) {
            const cv::Mat structure = impact_structure(box);
            int total = 0, lit = 0;
            for (int y = 0; y < box.height; ++y) {
                const uint8_t* s = support.ptr<uint8_t>(y);
                const uint8_t* r = structure.ptr<uint8_t>(y);
                for (int x = 0; x < box.width; ++x) {
                    if (!s[x]) continue;
                    ++total;
                    if (r[x] != 0) ++lit;
                }
            }
            if (total == 0 || static_cast<double>(lit) / total < 0.20) continue;
        }
        if (!compact) {
            // A true landing has a stable forward endpoint; a still-flying
            // shaft keeps advancing.
            const int margin = std::max(3, py_round_int(0.08 * params.search_px));
            const int rx0 = std::max(0, box.x - margin), ry0 = std::max(0, box.y - margin);
            const int rx1 = std::min(frame_shape.width, box.x + box.width + margin);
            const int ry1 = std::min(frame_shape.height, box.y + box.height + margin);
            std::vector<double> endpoints;
            for (const cv::Mat& frame : impact_residuals) {
                std::vector<float> projections;
                for (int y = ry0; y < ry1; ++y) {
                    const uint8_t* r = frame.ptr<uint8_t>(y);
                    for (int x = rx0; x < rx1; ++x)
                        if (r[x] > detect.thresh)
                            projections.push_back(static_cast<float>(x) * dir_x + static_cast<float>(y) * dir_y);
                }
                if (projections.size() < 3) continue;
                endpoints.push_back(np_percentile_f(projections, 95));
            }
            if (endpoints.size() >= 4) {
                const auto [mn, mx] = std::minmax_element(endpoints.begin(), endpoints.end());
                if (*mx - *mn > std::max(3.0, 0.04 * params.search_px)) continue;
            }
        }
        const double expected_error = norm_f(tip_x - expected_x, tip_y - expected_y);
        if (expected_error > std::max(0.45 * params.search_px, 1.8 * speed)) continue;
        const double score = expected_error + perpendicular + 0.45 * axis_error - 0.10 * cand.strength;
        if (!best || score < best->first) best = {score, Point2d{tip_x, tip_y}};
    }
    if (!best) return std::nullopt;
    return best->second;
}

// motion_tracker.py: Track.apply_affine (L1815)
// Keep state/history attached to the world while the camera moves.
void Track::apply_affine(const cv::Mat& matrix) {
    if (impact_search && impact_camera_transform) {
        cv::Matx33d camera = cv::Matx33d::eye();
        for (int r = 0; r < 2; ++r)
            for (int c = 0; c < 3; ++c) camera(r, c) = matrix.at<double>(r, c);
        impact_camera_transform = camera * (*impact_camera_transform);
    }
    // Python rewrites statePost in place; its statePre edit lands on a copy
    // (OpenCV allocated that Mat), and predict() rebuilds statePre anyway.
    {
        const float a = static_cast<float>(matrix.at<double>(0, 0)), b = static_cast<float>(matrix.at<double>(0, 1));
        const float c = static_cast<float>(matrix.at<double>(1, 0)), d = static_cast<float>(matrix.at<double>(1, 1));
        const float tx = static_cast<float>(matrix.at<double>(0, 2)), ty = static_cast<float>(matrix.at<double>(1, 2));
        cv::Mat& s = kf.statePost;
        const float x = s.at<float>(0, 0), y = s.at<float>(1, 0);
        const float vx = s.at<float>(2, 0), vy = s.at<float>(3, 0);
        s.at<float>(0, 0) = (a * x + b * y) + tx;
        s.at<float>(1, 0) = (c * x + d * y) + ty;
        s.at<float>(2, 0) = a * vx + b * vy;
        s.at<float>(3, 0) = c * vx + d * vy;
    }
    auto warp_points = [&](std::vector<Point2d>& points) {
        if (points.empty()) return;
        std::vector<cv::Point2f> in;
        for (const Point2d& p : points) in.push_back({static_cast<float>(p.x), static_cast<float>(p.y)});
        const std::vector<cv::Point2f> out = transform_points(in, matrix);
        for (size_t i = 0; i < points.size(); ++i) points[i] = {out[i].x, out[i].y};
    };
    warp_points(history);
    warp_points(tip_history);
    last_measurement = history.back();
    if (!impact_wobble_observations.empty()) {
        for (WobbleObservation& o : impact_wobble_observations) {
            const std::vector<cv::Point2f> out = transform_points(
                {{static_cast<float>(o.pivot.x), static_cast<float>(o.pivot.y)},
                 {static_cast<float>(o.free.x), static_cast<float>(o.free.y)}},
                matrix);
            const float ax = out[1].x - out[0].x, ay = out[1].y - out[0].y;
            o.pivot = {out[0].x, out[0].y};
            o.free = {out[1].x, out[1].y};
            o.angle = np_degrees_f(std::atan2(ay, ax));
            o.length = norm_f(ax, ay);
        }
    }
    if (!landing_hits.empty()) {
        std::vector<cv::Point2f> in;
        for (const auto& hit : landing_hits) in.push_back({static_cast<float>(hit.x), static_cast<float>(hit.y)});
        const std::vector<cv::Point2f> out = transform_points(in, matrix);
        for (size_t i = 0; i < landing_hits.size(); ++i) {
            landing_hits[i].x = out[i].x;
            landing_hits[i].y = out[i].y;
        }
    }
    for (FramePatch& reference : impact_references) reference.apply_affine(matrix);
    for (cv::Mat& residual : impact_residuals) {
        cv::Mat warped;
        cv::warpAffine(residual, warped, matrix, residual.size(), cv::INTER_LINEAR, cv::BORDER_CONSTANT);
        residual = warped;
    }
    if (!impact_structure.empty()) {
        cv::Mat warped;
        cv::warpAffine(impact_structure, warped, matrix, impact_structure.size(), cv::INTER_NEAREST,
                       cv::BORDER_CONSTANT);
        impact_structure = warped;
    }
    if (last_box) {
        const float x = static_cast<float>(last_box->x), y = static_cast<float>(last_box->y);
        const float w = static_cast<float>(last_box->w), h = static_cast<float>(last_box->h);
        const std::vector<cv::Point2f> out = transform_points({{x, y}, {x + w, y}, {x + w, y + h}, {x, y + h}}, matrix);
        float min_x = out[0].x, min_y = out[0].y, max_x = out[0].x, max_y = out[0].y;
        for (const auto& p : out) {
            min_x = std::min(min_x, p.x);
            min_y = std::min(min_y, p.y);
            max_x = std::max(max_x, p.x);
            max_y = std::max(max_y, p.y);
        }
        const int lo_x = static_cast<int>(std::floor(min_x)), lo_y = static_cast<int>(std::floor(min_y));
        const int hi_x = static_cast<int>(std::ceil(max_x)), hi_y = static_cast<int>(std::ceil(max_y));
        last_box = Box{lo_x, lo_y, std::max(1, hi_x - lo_x), std::max(1, hi_y - lo_y)};
    }
}

}  // namespace archerry
