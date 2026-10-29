#include "stabiliser.hpp"

#include <cmath>
#include <vector>

#include <opencv2/features.hpp>
#include <opencv2/geometry.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/video/tracking.hpp>

#include "pyutil.hpp"

namespace archerry {

namespace {
const cv::Size kWindow(21, 21);
constexpr int kLevels = 3;
}  // namespace

// motion_tracker.py: Stabiliser.estimate (L171-L174), and the pyramids its
// calcOpticalFlowPyrLK calls (L179, L187) build from the frame.
StabiliserFeatures Stabiliser::features(const cv::Mat& gray, int max_corners) {
    StabiliserFeatures f;
    cv::goodFeaturesToTrack(gray, f.corners, max_corners, 0.01, 20, cv::noArray(), 7, false, 0.04);
    cv::buildOpticalFlowPyramid(gray, f.pyramid, kWindow, kLevels, true);
    return f;
}

// motion_tracker.py: Stabiliser.estimate (L161)
cv::Mat Stabiliser::estimate(const StabiliserFeatures& prev, const StabiliserFeatures& cur, cv::Size size) {
    const std::vector<cv::Point2f>& pts_prev = prev.corners;
    if (pts_prev.size() < 12) return {};

    std::vector<cv::Point2f> pts_cur, pts_back;
    std::vector<uint8_t> status, status_back;
    std::vector<float> err, err_back;
    cv::calcOpticalFlowPyrLK(prev.pyramid, cur.pyramid, pts_prev, pts_cur, status, err, kWindow, kLevels);
    if (pts_cur.empty()) return {};
    cv::calcOpticalFlowPyrLK(cur.pyramid, prev.pyramid, pts_cur, pts_back, status_back, err_back, kWindow,
                             kLevels);
    if (pts_back.empty()) return {};

    std::vector<cv::Point2f> good_prev, good_cur;
    for (size_t i = 0; i < pts_prev.size(); ++i) {
        if (status[i] != 1 || status_back[i] != 1) continue;
        const float fb_error = norm_f(pts_prev[i].x - pts_back[i].x, pts_prev[i].y - pts_back[i].y);
        if (!(fb_error < 1.5f)) continue;
        good_prev.push_back(pts_prev[i]);
        good_cur.push_back(pts_cur[i]);
    }
    if (good_prev.size() < 12) return {};

    std::vector<uint8_t> inliers;
    cv::Mat matrix = cv::estimateAffinePartial2D(good_prev, good_cur, inliers, cv::RANSAC, 3.0);
    if (matrix.empty()) return {};

    const double a = matrix.at<double>(0, 0), b = matrix.at<double>(0, 1);
    const double c = matrix.at<double>(1, 0), d = matrix.at<double>(1, 1);
    const double scale = std::sqrt(std::fabs(a * d - b * c));
    const double rotation = np_degrees(std::atan2(c, a));
    const double translation = std::hypot(matrix.at<double>(0, 2), matrix.at<double>(1, 2));
    const double diag = std::hypot(static_cast<double>(size.height), static_cast<double>(size.width));
    int inlier_count = 0;
    for (uint8_t v : inliers) inlier_count += v ? 1 : 0;
    const double inlier_ratio = inlier_count / static_cast<double>(std::max<size_t>(good_prev.size(), 1));

    // Adjacent handheld frames can move, but a huge scale/rotation/jump is a
    // cut or a corrupt optical-flow estimate, never useful stabilisation.
    if (!(0.90 <= scale && scale <= 1.10) || std::fabs(rotation) > 12.0 ||
        translation > 0.12 * diag || inlier_count < 10 || inlier_ratio < 0.35)
        return {};
    return matrix;
}

// motion_tracker.py: Stabiliser.warp (L246)
cv::Mat Stabiliser::warp(const cv::Mat& image, const cv::Mat& matrix, cv::Size size) {
    cv::Mat out;
    cv::warpAffine(image, out, matrix, size, cv::INTER_LINEAR, cv::BORDER_REPLICATE);
    return out;
}

}  // namespace archerry
