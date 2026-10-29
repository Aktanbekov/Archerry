// Camera and decoder frames turned into the upright gray the tracker
// analyses.
#pragma once

#include <opencv2/core.hpp>

#include <cstddef>
#include <cstdint>

namespace archerry {

// Video-range luma alone (16-235) turned into nearly the gray the Python
// tracker sees, for callers without the chroma plane:
// OpenCV's FFmpeg backend converts YUV to BGR with swscale and the tracker
// takes BGR2GRAY of that. On neutral pixels the textbook expansion is
// (Y-16)*255/219, but swscale's fixed-point path lands about 1.4 levels
// lower. This line was fitted to OpenCV 5.0's decode of the iPhone H.264
// clips (BT.709, video range) in session1 and example_videos: it matches
// the tracker's gray exactly on 71% of pixels, within 1 level on 99%, with
// no bias (the textbook table read 1.4 levels bright). Chroma moves the
// tracker's gray by well under a level and is ignored.
cv::Mat video_range_lut();

// A new upright gray image from one frame as it was delivered, `width` x
// `height` before `rotation` (clockwise degrees: 0, 90, 180 or 270).
// With `chroma` (the interleaved Cb/Cr plane of a video-range 4:2:0
// biplanar frame) it is exactly the Python tracker's gray; without, it is
// the luma, mapped through `lut` unless that is empty.
cv::Mat upright_gray(const uint8_t* luma, size_t luma_bytes_per_row, const uint8_t* chroma,
                     size_t chroma_bytes_per_row, int width, int height, int rotation, const cv::Mat& lut);

}  // namespace archerry
