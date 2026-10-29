// The gray the Python tracker sees, computed from a decoded 4:2:0 frame.
//
// The player reads video with OpenCV's FFmpeg backend, which converts each
// frame to BGR with swscale, and then takes COLOR_BGR2GRAY of that. Both
// steps are integer table arithmetic, so the result is an exact function of
// each pixel's Y and its 2x2 block's Cb and Cr:
//   - swscale's C yuv2rgb tables, BT.601 coefficients, video range. OpenCV
//     does not pass the stream's colour tags, so BT.709 clips are converted
//     as BT.601 too.
//   - BGR2GRAY with 15-bit weights, (3735 B + 19235 G + 9798 R + 2^14) >> 15,
//     which is what the opencv-python 5.0 wheel computes (it differs from the
//     14-bit textbook weights on 0.3% of colours).
// Checked against the wheel on session1 and every example clip: identical on
// every pixel. H.264 decoding is bit-exact, so the phone's AVFoundation
// planes are the planes FFmpeg decodes.
#pragma once

#include <cstddef>
#include <cstdint>

namespace archerry {

// Converts a biplanar 4:2:0 frame (Y plane, then interleaved Cb/Cr at half
// resolution, as in a 420v CVPixelBuffer) to the player's gray.
void player_gray_from_ycbcr(const uint8_t* y, size_t y_stride, const uint8_t* cbcr, size_t cbcr_stride,
                            int width, int height, uint8_t* out, size_t out_stride);

// The same conversion for one pixel with planar inputs, for tests.
uint8_t player_gray(int y, int cb, int cr);

}  // namespace archerry
