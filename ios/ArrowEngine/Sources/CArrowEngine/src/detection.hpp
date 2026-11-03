// motion_tracker.py: Detection (L263-L467)
#pragma once

#include <opencv2/core.hpp>

#include <cmath>
#include <optional>
#include <vector>

#include "params.hpp"

namespace archerry {

struct Point2d {
    double x = 0.0;
    double y = 0.0;
};

// (x, y, width, height), as the Python tuples.
struct Box {
    int x = 0, y = 0, w = 0, h = 0;
};

// motion_tracker.py: Candidate (L266)
struct Candidate {
    double cx = 0.0, cy = 0.0;
    double area = 0.0;
    Box box;
    double aspect = 1.0;
    double angle = 0.0;
    double length = 0.0;
    Point2d p1, p2;
    double strength = 0.0;
    int threshold = 0;
    double motion_strength = 0.0;
    double motion_fraction = 0.0;

    explicit Candidate(const std::vector<cv::Point>& contour);
    Candidate() = default;
    Candidate& translate(double dx, double dy);
    // The leading endpoint of the fitted streak along `velocity`. Python
    // compares the projections in whatever precision velocity carries; the
    // callers pass `float32` where Python's velocity is np.float32.
    Point2d tip(double vx, double vy) const;
};

// Detection limits, the subset of Python's params dict find_candidates reads.
// The limits are doubles because callers open them up to infinity
// (candidates.py's OPEN_GATES, LandingWatch's wide beam).
struct DetectParams {
    int thresh = 55;
    double min_area = 200;
    double max_area = 6000;
    double min_aspect = 15;
    double max_aspect = 120;
};

inline DetectParams detect_params(const Params& p) {
    return {p.thresh, static_cast<double>(p.min_area), static_cast<double>(p.max_area),
            static_cast<double>(p.min_aspect), static_cast<double>(p.max_aspect)};
}

// motion_tracker.py: find_candidates (L321). The mask is display-only in
// Python and is not returned here.
std::vector<Candidate> find_candidates(const cv::Mat& diff, const DetectParams& params,
                                       const std::optional<Box>& roi = std::nullopt);

// motion_tracker.py: adaptive_diff_threshold (L382). bounds = (x0, y0, x1, y1).
int adaptive_diff_threshold(const cv::Mat& diff, const cv::Vec4i& bounds, int ceiling);

// main()'s residual (L2862-L2868): cv2.absdiff of np.clip(background, 0,
// 255).astype(np.uint8) (CV_32F, truncated) and gray (CV_8U), kept inside
// bounds = (x0, y0, x1, y1) and zero outside. One pass, not three.
cv::Mat bounded_residual(const cv::Mat& background, const cv::Mat& gray, const cv::Vec4i& bounds);

// np.mean(image[y0:y1, x0:x1] > level) of a CV_8U image, bounds = (x0, y0,
// x1, y1); 1 for an empty box.
double fraction_above(const cv::Mat& image, const cv::Vec4i& bounds, double level);

// motion_tracker.py: find_flight_candidates (L396)
std::vector<Candidate> find_flight_candidates(const cv::Mat& residual, const cv::Mat& pair_diff,
                                              const Params& params,
                                              const std::optional<Box>& roi,
                                              int noise_threshold);

// motion_tracker.py: angle_difference (L450)
double angle_difference(double a, double b);
// motion_tracker.py: _signed_direction, _direction_difference (L455-L462):
// oriented directions in degrees, a minus b in -180..180 and its size.
double signed_direction(double a, double b);
inline double direction_difference(double a, double b) { return std::fabs(signed_direction(a, b)); }
// motion_tracker.py: _mean_direction (L465): circular mean, in degrees.
double mean_direction(const std::vector<double>& angles);

// motion_tracker.py: is_duplicate_frame (L433)
bool is_duplicate_frame(const cv::Mat& previous, const cv::Mat& current, int level = 12,
                        int tolerance = 8);

// motion_tracker.py: content_bounds (L452). Returns (x0, y0, x1, y1).
cv::Vec4i content_bounds(const cv::Mat& gray, int level = 8);

// Statistics over a box of an image: np.percentile(patch, 85) and the
// fraction of the patch above `level`, as the main loop computes them for
// every candidate (L2951-L2963) and find_flight_candidates does.
double patch_percentile(const cv::Mat& image, const cv::Rect& rect, double q);

}  // namespace archerry
