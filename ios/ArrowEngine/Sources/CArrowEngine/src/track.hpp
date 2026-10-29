// motion_tracker.py: Track (L937-L1892)
#pragma once

#include <opencv2/core.hpp>
#include <opencv2/video/tracking.hpp>

#include <deque>
#include <map>
#include <optional>
#include <string>
#include <vector>

#include "acquirer.hpp"
#include "detection.hpp"
#include "frame_patch.hpp"
#include "params.hpp"

namespace archerry {

struct Prediction {
    Point2d pred;
    Point2d velocity;
    double rms = 0.0;
};

struct WobbleObservation {
    int frame = 0;
    Point2d pivot;
    Point2d free;
    double angle = 0.0;
    double length = 0.0;
};

struct LandingHit {
    int frame = 0;
    double x = 0.0, y = 0.0;
};

// Reported with a shot: the conditions acquisition happened in (L3170).
struct Acquisition {
    int candidates = 0;
    int high_signal = 0;
    int adaptive_threshold = 0;
    double residual_fraction = 0.0;
    double changed_fraction = 0.0;
    bool cluttered = false;
    double camera_shift_px = 0.0;
    int observations = 0;
    // Tracks seeded by the trajectory finder (main(), L4089): its score and
    // whether a release was heard near the flight's start.
    std::optional<double> finder_score;
    std::optional<bool> heard;
};

// motion_tracker.py: Track.impact_window (L1358): where the wobble search
// looks. The expected pivot is float32, as Python computes it.
struct ImpactWindow {
    float x = 0.0f, y = 0.0f;
    double radius = 0.0;
    double speed = 0.0;
};

class Track {
public:
    Track(double cx, double cy, float vx, float vy, int frame_idx, bool allow_frame_holds,
          int max_recoveries);
    // motion_tracker.py: Track.from_observations (L872)
    static Track from_observations(const std::vector<Observation>& observations,
                                   bool allow_frame_holds, int max_recoveries);

    Point2d predict();
    void correct(const Candidate& cand, int frame_idx);
    void coast() { misses += 1; }
    Point2d velocity() const;
    Point2d measured_velocity() const;
    Prediction trajectory_prediction(int frame_idx) const;
    bool measurement_is_flight(const Candidate& cand, int frame_idx,
                               std::string* reason = nullptr) const;
    void begin_impact_search(int frame_idx);
    void add_impact_residual(const cv::Mat& residual) { push_residual(residual.clone()); }
    void remember_impact_background(const cv::Mat& aligned_previous, const Params& params);
    // Returns the difference image and its local threshold.
    std::pair<cv::Mat, int> impact_difference(const cv::Mat& gray, const cv::Mat& fallback,
                                              int threshold, int tolerance = 0);
    std::optional<ImpactWindow> impact_window(const Params& params) const;
    // `gray`, when given, lets the confirmed pivot be traced along the shaft
    // to its tip (Track._trace_tip).
    std::optional<Point2d> observe_impact_wobble(const cv::Mat& pair_diff,
                                                 const cv::Mat& impact_diff, int threshold,
                                                 const Params& params, int frame_idx,
                                                 const cv::Mat* gray = nullptr);
    std::optional<Point2d> stable_landing(const std::optional<Point2d>& point, int frame_idx,
                                          const Params& params);
    std::optional<Point2d> persistent_impact(int threshold, const Params& params,
                                             cv::Size frame_shape) const;
    void apply_affine(const cv::Mat& matrix);

    cv::KalmanFilter kf;
    int misses = 0;
    std::vector<Point2d> history;
    std::vector<Point2d> tip_history;
    std::vector<int> frame_history;
    std::optional<Box> last_box;
    std::optional<double> last_angle;
    Point2d last_measurement;
    int last_frame = 0;
    int start_frame = 0;
    double peak_speed = 0.0;
    int stationary_hits = 0;
    int slow_hits = 0;
    bool allow_frame_holds = false;
    int recovery_count = 0;
    int max_recoveries = 1;
    bool last_was_recovery = false;
    bool confirmed = false;
    bool weak_acquisition = false;
    bool impact_search = false;
    std::optional<int> impact_start_frame;
    std::optional<cv::Matx33d> impact_camera_transform;
    std::deque<cv::Mat> impact_residuals;          // maxlen 8
    std::deque<FramePatch> impact_references;      // maxlen 3
    cv::Mat impact_structure;
    std::deque<WobbleObservation> impact_wobble_observations;  // maxlen 12 * WOBBLE_LINES_PER_FRAME
    bool wobble_confirmed = false;
    std::deque<LandingHit> landing_hits;           // maxlen 3
    std::optional<Acquisition> acquisition;
    // A track seeded by the trajectory finder (main(), L4089): it takes the
    // finder's later points, by frame, and nothing else.
    bool from_finder = false;
    std::map<int, Candidate> finder_points;

private:
    void push_residual(cv::Mat residual);
    Point2d trace_tip(const cv::Mat& gray, float pivot_x, float pivot_y, double direction,
                      bool direction_is_float, double length, const Params& params) const;
};

}  // namespace archerry
