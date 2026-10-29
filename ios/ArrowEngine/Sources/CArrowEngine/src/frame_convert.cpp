#include "frame_convert.hpp"

#include <algorithm>
#include <cmath>

#include <opencv2/core.hpp>

#include "player_gray.hpp"

namespace archerry {

cv::Mat video_range_lut() {
    cv::Mat lut(1, 256, CV_8U);
    for (int y = 0; y < 256; ++y) {
        const double v = std::nearbyint(1.16490 * y - 20.0873);
        lut.at<uint8_t>(0, y) = static_cast<uint8_t>(std::clamp(v, 0.0, 255.0));
    }
    return lut;
}

cv::Mat upright_gray(const uint8_t* luma, size_t luma_bytes_per_row, const uint8_t* chroma,
                     size_t chroma_bytes_per_row, int width, int height, int rotation, const cv::Mat& lut) {
    cv::Mat gray(height, width, CV_8U);
    if (chroma != nullptr) {
        player_gray_from_ycbcr(luma, luma_bytes_per_row, chroma, chroma_bytes_per_row, width, height,
                               gray.ptr<uint8_t>(), gray.step);
    } else {
        const cv::Mat input(height, width, CV_8U, const_cast<uint8_t*>(luma), luma_bytes_per_row);
        if (lut.empty())
            input.copyTo(gray);
        else
            cv::LUT(input, lut, gray);
    }
    rotation = ((rotation % 360) + 360) % 360;
    if (rotation == 0) return gray;
    cv::Mat upright;
    cv::rotate(gray, upright,
               rotation == 90    ? cv::ROTATE_90_CLOCKWISE
               : rotation == 180 ? cv::ROTATE_180
                                 : cv::ROTATE_90_COUNTERCLOCKWISE);
    return upright;
}

}  // namespace archerry
