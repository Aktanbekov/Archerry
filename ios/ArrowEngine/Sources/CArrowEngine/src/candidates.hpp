// tracker/candidates.py: every frame's motion blobs, for the trajectory
// finder (trajectory_finder.hpp).
//
// The preprocessing is the tracker's own (MotionStage gives the duplicate
// test, the camera motion and the pair difference), so a frame number, a
// pixel and a scene here mean what they mean in the report. Two things
// differ on purpose, as in Python: the background ignores track state (it is
// refreshed at rate 0.25 on every new frame and reset only on a hard cut),
// and the gates are low (min(residual, pair difference) from 4 px^2, peak at
// least max(20, 1.5 x the pair difference's threshold), no area ceiling, no
// shape test, no top-N cut).
//
// Rows and blobs keep the precision the .npz cache gives them (float32
// positions and measures), so a Track seeded from them gets the numbers
// motion_tracker.py's cached_candidate gives it.
#pragma once

#include <opencv2/core.hpp>

#include <cstdint>
#include <string>
#include <vector>

#include "detection.hpp"
#include "params.hpp"

namespace archerry {

struct FrameMotion;

// candidates.py: FRAME_FIELDS
struct CandidateFrame {
    int frame = 0;  // 1-based, as the report's
    double time_s = 0.0;
    bool first = false, duplicate = false, stabilised = false, disturbed = false, hard_cut = false;
    int scene = 0;
    int adaptive = 0, pair_threshold = 0;
    float changed_fraction = 0.0f;
    int blob_start = 0, blob_count = 0;
    // prev->current affine of the previous non-duplicate frame; NaN in
    // Python where none was estimated.
    bool has_matrix = false;
    double matrix[6] = {0, 0, 0, 0, 0, 0};
};

// candidates.py: BLOB_FIELDS
struct CandidateBlob {
    int frame = 0, scene = 0;
    float cx = 0, cy = 0, area = 0;
    float peak = 0, mean = 0, motion_strength = 0, motion_fraction = 0;
    float fg_ratio = 0;
    bool ghost = false;
    float angle = 0, length = 0, width = 0;
    float x1 = 0, y1 = 0, x2 = 0, y2 = 0;
    int16_t bx = 0, by = 0, bw = 0, bh = 0;
};

// A clip's candidates (candidates.py's Cache).
struct CandidateTable {
    double fps = 30.0;
    int width = 0, height = 0;
    std::vector<CandidateFrame> frames;
    std::vector<CandidateBlob> blobs;

    // Index of a 1-based frame number in `frames`.
    size_t row(int frame) const { return static_cast<size_t>(frame - frames.front().frame); }
    // motion_tracker.py: cached_candidate (L2972)
    Candidate candidate(size_t blob) const;

    // A binary file of the table (the engine's own format; candidates.py
    // writes .npz). False if it cannot be written or read.
    bool save(const std::string& path) const;
    bool load(const std::string& path);
};

// candidates.py: build(), one frame at a time, after MotionStage.
class CandidateStage {
public:
    // `valid_bounds` are the first frame's, as the engine set them up. Rows
    // and blobs are appended to `table`.
    CandidateStage(CandidateTable& table, const Params& params, int border, cv::Vec4i valid_bounds, double fps,
                   bool stabilise, cv::Size size);

    // The next analysed frame (frame_idx is 1-based and counts skipped
    // frames, as the engine's does): `gray` blurred, `motion` from
    // MotionStage.
    void push(int frame_idx, const cv::Mat& gray, const FrameMotion& motion);
    // Frames never analysed: rows only, as duplicates.
    void skip(int first_frame, int frames);

    CandidateTable& table;

private:
    cv::Vec4i valid_bounds_for(const cv::Mat& gray) const;

    Params params_;
    int border_;
    bool stabilise_;
    cv::Vec4i valid_bounds_;
    cv::Mat background_;  // CV_32F
    int scene_ = 0;
};

}  // namespace archerry
