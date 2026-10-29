#include "frame_patch.hpp"

#include <cmath>

#include <opencv2/imgproc.hpp>

namespace archerry {

// motion_tracker.py: FramePatch.__init__ (L593)
FramePatch::FramePatch(const cv::Mat& gray, const Box& roi) : FramePatch(gray, roi.x, roi.y, roi.w, roi.h) {}

FramePatch::FramePatch(const cv::Mat& gray, double x, double y, double width, double height) {
    frame_shape_ = gray.size();
    const int h = gray.rows, w = gray.cols;
    const int x0 = std::min(w, std::max(0, static_cast<int>(std::floor(x))));
    const int y0 = std::min(h, std::max(0, static_cast<int>(std::floor(y))));
    const int x1 = std::min(w, std::max(x0, static_cast<int>(std::ceil(x + std::max(0.0, width)))));
    const int y1 = std::min(h, std::max(y0, static_cast<int>(std::ceil(y + std::max(0.0, height)))));
    origin_ = {x0, y0};
    gray(cv::Rect(x0, y0, x1 - x0, y1 - y0)).convertTo(image_, CV_32F);
    valid_ = cv::Mat(image_.size(), CV_8U, cv::Scalar(255));
}

// motion_tracker.py: FramePatch.apply_affine (L614)
void FramePatch::apply_affine(const cv::Mat& matrix) {
    if (image_.empty()) return;
    const double m00 = matrix.at<double>(0, 0), m01 = matrix.at<double>(0, 1), m02 = matrix.at<double>(0, 2);
    const double m10 = matrix.at<double>(1, 0), m11 = matrix.at<double>(1, 1), m12 = matrix.at<double>(1, 2);
    const double x = origin_.x, y = origin_.y;
    const int h = image_.rows, w = image_.cols;
    const double corners[4][2] = {{x, y}, {x + w - 1, y}, {x + w - 1, y + h - 1}, {x, y + h - 1}};
    double min_x = INFINITY, min_y = INFINITY, max_x = -INFINITY, max_y = -INFINITY;
    for (const auto& c : corners) {
        const double px = c[0] * m00 + c[1] * m01 + m02;
        const double py = c[0] * m10 + c[1] * m11 + m12;
        min_x = std::min(min_x, px);
        min_y = std::min(min_y, py);
        max_x = std::max(max_x, px);
        max_y = std::max(max_y, py);
    }
    const int lo_x = static_cast<int>(std::max(0.0, std::floor(min_x)));
    const int lo_y = static_cast<int>(std::max(0.0, std::floor(min_y)));
    const int hi_x = static_cast<int>(std::min(static_cast<double>(frame_shape_.width), std::ceil(max_x) + 1));
    const int hi_y = static_cast<int>(std::min(static_cast<double>(frame_shape_.height), std::ceil(max_y) + 1));
    if (hi_x <= lo_x || hi_y <= lo_y) {
        origin_ = {0, 0};
        image_ = cv::Mat();
        valid_ = cv::Mat();
        return;
    }
    cv::Mat local = matrix.clone();
    local.at<double>(0, 2) += (m00 * x + m01 * y) - lo_x;
    local.at<double>(1, 2) += (m10 * x + m11 * y) - lo_y;
    const cv::Size size(hi_x - lo_x, hi_y - lo_y);
    cv::Mat image, support, valid_f;
    cv::warpAffine(image_, image, local, size, cv::INTER_LINEAR, cv::BORDER_CONSTANT, 0);
    valid_.convertTo(valid_f, CV_32F);
    cv::warpAffine(valid_f, support, local, size, cv::INTER_LINEAR, cv::BORDER_CONSTANT, 0);
    // A linearly interpolated edge is valid only if every contributing source
    // pixel was valid.
    cv::Mat valid(size, CV_8U);
    int x0 = INT32_MAX, y0 = INT32_MAX, x1 = -1, y1 = -1;
    for (int r = 0; r < size.height; ++r) {
        const float* s = support.ptr<float>(r);
        uint8_t* v = valid.ptr<uint8_t>(r);
        for (int c = 0; c < size.width; ++c) {
            v[c] = s[c] >= 254.99f ? 255 : 0;
            if (v[c]) {
                x0 = std::min(x0, c);
                x1 = std::max(x1, c);
                y0 = std::min(y0, r);
                y1 = std::max(y1, r);
            }
        }
    }
    if (x1 < 0) {
        origin_ = {0, 0};
        image_ = cv::Mat();
        valid_ = cv::Mat();
        return;
    }
    // Trim invalid corners so repeated rotations cannot inflate the stored
    // rectangle independently of the actual reference support.
    const cv::Rect keep(x0, y0, x1 + 1 - x0, y1 + 1 - y0);
    origin_ = {lo_x + x0, lo_y + y0};
    image_ = image(keep).clone();
    valid_ = valid(keep).clone();
}

// motion_tracker.py: FramePatch.residual (L675)
cv::Mat FramePatch::residual(const cv::Mat& gray, int tolerance) const {
    cv::Mat residual = cv::Mat::zeros(frame_shape_, CV_8U);
    if (!image_.empty()) {
        const cv::Rect r(origin_.x, origin_.y, image_.cols, image_.rows);
        cv::Mat current, difference;
        gray(r).convertTo(current, CV_32F);
        if (tolerance > 0) {
            const cv::Mat kernel =
                cv::getStructuringElement(cv::MORPH_RECT, cv::Size(2 * tolerance + 1, 2 * tolerance + 1));
            cv::Mat high, low;
            cv::dilate(image_, high, kernel);
            cv::erode(image_, low, kernel);
            // np.maximum(np.maximum(current - high, low - current), 0.0)
            const cv::Mat above = current - high, below = low - current;
            cv::Mat larger;
            cv::max(above, below, larger);
            cv::max(larger, 0.0, difference);
        } else {
            cv::absdiff(current, image_, difference);
        }
        cv::Mat out;
        cv::convertScaleAbs(difference, out);
        out.setTo(0, valid_ == 0);
        out.copyTo(residual(r));
    }
    return residual;
}

}  // namespace archerry
