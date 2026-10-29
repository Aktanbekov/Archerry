// motion_tracker.py: Stabiliser (L146)
#pragma once

#include <opencv2/core.hpp>

#include <vector>

namespace archerry {

// What Stabiliser.estimate computes from one frame alone: the features it
// tracks from it, and the optical-flow pyramid both of its LK calls build
// from it. They depend on nothing else, so they can be computed for many
// frames at once, ahead of the tracker. The pyramid carries derivatives, and
// calcOpticalFlowPyrLK given it returns exactly what it returns given the
// image (it builds the same pyramid inside).
struct StabiliserFeatures {
    std::vector<cv::Point2f> corners;
    std::vector<cv::Mat> pyramid;

    bool empty() const { return pyramid.empty(); }
};

class Stabiliser {
public:
    // main() builds Stabiliser(max_corners=300).
    static constexpr int kMaxCorners = 300;

    static StabiliserFeatures features(const cv::Mat& gray, int max_corners = kMaxCorners);

    // Estimate prev->current camera motion. Returns an empty Mat when the
    // warp is not trustworthy (a cut, or a corrupt flow estimate).
    static cv::Mat estimate(const StabiliserFeatures& prev, const StabiliserFeatures& cur,
                            cv::Size size);

    // cv2.warpAffine with INTER_LINEAR and BORDER_REPLICATE.
    static cv::Mat warp(const cv::Mat& image, const cv::Mat& matrix, cv::Size size);
};

}  // namespace archerry
