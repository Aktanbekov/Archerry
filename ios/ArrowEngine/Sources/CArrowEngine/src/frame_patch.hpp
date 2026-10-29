// motion_tracker.py: FramePatch (L584)
#pragma once

#include <opencv2/core.hpp>

#include "detection.hpp"

namespace archerry {

// A bounded recent-frame reference that follows camera motion. Only the crop
// is retained; pixels outside its warped support never contribute.
class FramePatch {
public:
    FramePatch(const cv::Mat& gray, const Box& roi);
    // A box with fractional corners (x, y, width, height), as Python passes
    // one: the crop is floored and ceiled to whole pixels.
    FramePatch(const cv::Mat& gray, double x, double y, double width, double height);

    // (x0, y0, x1, y1)
    cv::Vec4i bounds() const {
        return {origin_.x, origin_.y, origin_.x + image_.cols, origin_.y + image_.rows};
    }
    void apply_affine(const cv::Mat& matrix);
    // Absolute current/reference difference, zero outside known support.
    // With a `tolerance` of t pixels, a pixel counts as changed only by how
    // far it lies outside the range of the reference within t pixels of it.
    cv::Mat residual(const cv::Mat& gray, int tolerance = 0) const;
    // The reference crop (CV_32F), empty once it has left the picture.
    const cv::Mat& image() const { return image_; }

private:
    cv::Size frame_shape_;  // (cols, rows)
    cv::Point origin_;
    cv::Mat image_;  // CV_32F
    cv::Mat valid_;  // CV_8U, 255 where known
};

}  // namespace archerry
