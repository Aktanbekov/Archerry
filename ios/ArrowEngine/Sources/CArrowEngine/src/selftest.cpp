#include "selftest.hpp"

#include <cmath>
#include <functional>
#include <sstream>
#include <vector>

#include <opencv2/imgproc.hpp>

#include "acquirer.hpp"
#include "detection.hpp"
#include "gates.hpp"
#include "pyutil.hpp"
#include "track.hpp"

namespace archerry {

namespace {

struct Check {
    const char* name;
    std::function<bool()> run;
};

Candidate make_candidate(double cx, double cy, double angle = 0.0, double strength = 80.0,
                         double area = 120.0, double aspect = 4.0, int threshold = 20) {
    Candidate c;
    c.cx = cx;
    c.cy = cy;
    c.area = area;
    c.aspect = aspect;
    c.angle = angle;
    c.length = 20.0;
    c.box = {static_cast<int>(cx) - 10, static_cast<int>(cy) - 3, 20, 6};
    const double t = np_radians(angle);
    c.p1 = {cx - std::cos(t) * 10.0, cy - std::sin(t) * 10.0};
    c.p2 = {cx + std::cos(t) * 10.0, cy + std::sin(t) * 10.0};
    c.strength = strength;
    c.threshold = threshold;
    return c;
}

std::vector<Check> checks() {
    return {
        {"python round is half to even",
         [] { return py_round(2.5) == 2.0 && py_round(3.5) == 4.0 && py_round(-0.5) == -0.0; }},
        {"python round(x, n) keeps the binary value's decimal",
         [] { return py_round_n(2.675, 2) == 2.67 && py_round_n(0.125, 2) == 0.12; }},
        {"float modulo takes the divisor's sign",
         [] { return py_mod(-30.0, 180.0) == 150.0 && py_mod(190.0, 180.0) == 10.0; }},
        {"numpy percentile interpolates as _lerp",
         [] {
             std::vector<uint8_t> v = {0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100};
             std::vector<uint8_t> w = {1, 2, 3, 4};
             return np_percentile_u8(v, 85) == 85.0 && std::fabs(np_percentile_u8(w, 85) - 3.55) < 1e-12;
         }},
        {"numpy median averages the middle pair",
         [] {
             std::vector<uint8_t> v = {3, 1, 4, 2};
             return np_median_u8(v) == 2.5;
         }},
        {"angle difference is unoriented",
         [] { return angle_difference(10.0, 190.0) == 0.0 && angle_difference(0.0, 100.0) == 80.0; }},
        // test_motion_tracker.py: test_disjoint_intersection_remains_an_explicit_empty_roi
        {"disjoint ROIs intersect to an explicit empty ROI",
         [] {
             const auto r = intersect_rois(Box{0, 0, 10, 10}, Box{20, 20, 5, 5});
             return r && r->w == 0 && r->h == 0;
         }},
        // test_motion_tracker.py: test_identical_frame_is_a_duplicate and neighbours
        {"duplicate frames: identical, codec noise, a small arrow",
         [] {
             cv::Mat a(120, 160, CV_8U, cv::Scalar(90));
             cv::Mat noisy = a.clone();
             for (int i = 0; i < 8; ++i) noisy.at<uint8_t>(10 + i, 10) = 110;
             cv::Mat arrow = a.clone();
             cv::line(arrow, {40, 40}, {60, 45}, cv::Scalar(200), 1);
             return is_duplicate_frame(a, a) && is_duplicate_frame(a, noisy) &&
                    !is_duplicate_frame(a, arrow) && !is_duplicate_frame(a, cv::Mat());
         }},
        // test_motion_tracker.py: test_confirms_three_coherent_fast_observations
        {"acquirer confirms three coherent fast observations",
         [] {
             TrajectoryAcquirer acquirer;
             std::optional<std::vector<Observation>> result;
             for (int i = 0; i < 3; ++i) {
                 const std::vector<Candidate> cands = {make_candidate(100 + 30.0 * i, 200 + 10.0 * i, 18.43)};
                 result = acquirer.update(cands, i + 1, 15.0, cv::Size(1080, 1920));
             }
             return result && result->size() == 3;
         }},
        // test_motion_tracker.py: test_rejects_a_sharp_turn_and_slow_motion
        {"acquirer rejects a sharp turn",
         [] {
             TrajectoryAcquirer acquirer;
             std::optional<std::vector<Observation>> result;
             const double xs[] = {100, 130, 130};
             const double ys[] = {200, 200, 230};
             const double angles[] = {0, 0, 90};
             for (int i = 0; i < 3; ++i) {
                 const std::vector<Candidate> cands = {make_candidate(xs[i], ys[i], angles[i])};
                 result = acquirer.update(cands, i + 1, 15.0, cv::Size(1080, 1920));
             }
             return !result.has_value();
         }},
        // test_motion_tracker.py: test_a_row_of_static_blobs_is_not_a_flight
        {"a row of static blobs is not a flight",
         [] {
             TrajectoryAcquirer acquirer;
             std::optional<std::vector<Observation>> result;
             std::vector<Candidate> row;
             for (int k = 0; k < 5; ++k) row.push_back(make_candidate(100 + 30.0 * k, 200, 0.0));
             for (int i = 0; i < 5; ++i) result = acquirer.update(row, i + 1, 15.0, cv::Size(1080, 1920));
             return !result.has_value();
         }},
        // test_impact_detection.py: test_required_flight_is_a_duration_not_a_frame_count
        {"required flight is a duration",
         [] {
             return flight_frames_required(30.0) == 5 && flight_frames_required(240.0) == 7 &&
                    flight_frames_required(15.0) == 3;
         }},
        // test_impact_detection.py: test_short_unconfirmed_flight_is_not_a_shot
        {"short unconfirmed flight is not a shot, a landed one is",
         [] {
             Track track(100, 100, 30.0f, 0.0f, 1, false, 1);
             track.history = {{100, 100}, {130, 100}, {160, 100}};
             track.frame_history = {1, 2, 3};
             track.peak_speed = 30.0;
             return !credible_flight(&track, 15.0, 5, false) && credible_flight(&track, 15.0, 5, true);
         }},
        // test_flight_recovery.py: test_widening_does_not_admit_a_blob_off_the_path
        {"track corridor rejects a blob off the path",
         [] {
             std::vector<Observation> obs;
             for (int i = 0; i < 4; ++i) obs.emplace_back(i + 1, make_candidate(100 + 30.0 * i, 300, 0.0));
             Track track = Track::from_observations(obs, false, 1);
             const Candidate on = make_candidate(220, 300, 0.0);
             const Candidate off = make_candidate(220, 380, 0.0);
             return track.measurement_is_flight(on, 5) && !track.measurement_is_flight(off, 5);
         }},
        // test_landing_reference.py: test_recent_reference_is_bounded_and_detects_only_local_change
        {"frame patch detects only local change inside its crop",
         [] {
             cv::Mat gray(200, 200, CV_8U, cv::Scalar(50));
             FramePatch patch(gray, Box{50, 50, 40, 40});
             cv::Mat current = gray.clone();
             current.at<uint8_t>(60, 60) = 150;
             current.at<uint8_t>(150, 150) = 150;
             const cv::Mat residual = patch.residual(current);
             return residual.at<uint8_t>(60, 60) == 100 && residual.at<uint8_t>(150, 150) == 0;
         }},
    };
}

}  // namespace

int run_selftest(std::string& summary) {
    std::ostringstream out;
    int failures = 0;
    int count = 0;
    for (const Check& check : checks()) {
        ++count;
        bool ok = false;
        try {
            ok = check.run();
        } catch (const std::exception& e) {
            out << "  exception: " << e.what() << "\n";
        }
        if (!ok) {
            ++failures;
            out << "FAIL " << check.name << "\n";
        }
    }
    out << count - failures << " of " << count << " checks passed\n";
    summary = out.str();
    return failures;
}

}  // namespace archerry
