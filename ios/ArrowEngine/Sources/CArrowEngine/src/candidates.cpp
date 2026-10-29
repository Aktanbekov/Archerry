#include "candidates.hpp"

#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <limits>

#include <opencv2/imgproc.hpp>

#include "engine.hpp"
#include "pyutil.hpp"
#include "stabiliser.hpp"

namespace archerry {

namespace {
// candidates.py constants
constexpr double BACKGROUND_RATE = 0.25;
constexpr double MIN_AREA = 4;
constexpr double PEAK_FLOOR = 20.0;
constexpr double PEAK_RATIO = 1.50;
constexpr double GHOST_RATIO = 0.65;

double fraction_above(const cv::Mat& image, const cv::Vec4i& b, double level) {
    const int x0 = b[0], y0 = b[1], x1 = b[2], y1 = b[3];
    if (x1 <= x0 || y1 <= y0) return 1.0;
    uint64_t count = 0;
    for (int y = y0; y < y1; ++y) {
        const uint8_t* row = image.ptr<uint8_t>(y);
        for (int x = x0; x < x1; ++x)
            if (row[x] > level) ++count;
    }
    return static_cast<double>(count) / (static_cast<double>(x1 - x0) * (y1 - y0));
}
}  // namespace

// motion_tracker.py: cached_candidate (L2972): a Candidate rebuilt from one
// row of the blobs, in the cache's precision.
Candidate CandidateTable::candidate(size_t index) const {
    const CandidateBlob& b = blobs[index];
    Candidate c;
    c.cx = b.cx;
    c.cy = b.cy;
    c.area = b.area;
    c.box = {b.bx, b.by, b.bw, b.bh};
    c.length = b.length;
    c.aspect = static_cast<double>(b.length) / std::max(static_cast<double>(b.width), 1e-6);
    c.angle = b.angle;
    c.p1 = {b.x1, b.y1};
    c.p2 = {b.x2, b.y2};
    c.strength = b.mean;
    c.threshold = frames[row(b.frame)].adaptive;
    c.motion_strength = b.motion_strength;
    c.motion_fraction = b.motion_fraction;
    return c;
}

CandidateStage::CandidateStage(CandidateTable& table_, const Params& params, int border, cv::Vec4i valid_bounds,
                               double fps, bool stabilise, cv::Size size)
    : table(table_), params_(params), border_(border), stabilise_(stabilise), valid_bounds_(valid_bounds) {
    table.fps = fps;
    table.width = size.width;
    table.height = size.height;
}

cv::Vec4i CandidateStage::valid_bounds_for(const cv::Mat& gray) const {
    const cv::Vec4i b = content_bounds(gray);
    return {std::min(b[0] + border_, b[2] - 1), std::min(b[1] + border_, b[3] - 1),
            std::max(b[2] - border_, b[0] + border_ + 1), std::max(b[3] - border_, b[1] + border_ + 1)};
}

void CandidateStage::skip(int first_frame, int frames) {
    for (int i = 0; i < frames; ++i) {
        CandidateFrame row;
        row.frame = first_frame + i;
        row.time_s = (row.frame - 1) / table.fps;
        row.duplicate = true;
        row.scene = scene_;
        row.blob_start = static_cast<int>(table.blobs.size());
        table.frames.push_back(row);
    }
}

// candidates.py: build(), the per-frame body (L190-L262), and frame_blobs
// (L112).
void CandidateStage::push(int frame_idx, const cv::Mat& gray, const FrameMotion& motion) {
    CandidateFrame row;
    row.frame = frame_idx;
    row.time_s = (frame_idx - 1) / table.fps;
    row.scene = scene_;
    row.blob_start = static_cast<int>(table.blobs.size());
    if (motion.kind == FrameMotion::Kind::First) {
        gray.convertTo(background_, CV_32F);
        row.first = true;
        table.frames.push_back(row);
        return;
    }
    if (motion.kind == FrameMotion::Kind::Duplicate) {
        // Nothing new to detect, and the background is not aged towards a
        // repeated image.
        row.duplicate = true;
        table.frames.push_back(row);
        return;
    }
    const cv::Size shape = gray.size();
    const cv::Mat& matrix = motion.matrix;
    if (!matrix.empty()) background_ = Stabiliser::warp(background_, matrix, shape);
    const cv::Mat& pair_diff = motion.pair_diff;
    cv::Mat bg_u8(shape, CV_8U);
    for (int y = 0; y < shape.height; ++y) {
        const float* b = background_.ptr<float>(y);
        uint8_t* o = bg_u8.ptr<uint8_t>(y);
        for (int x = 0; x < shape.width; ++x) o[x] = trunc_u8(b[x]);
    }
    cv::Mat full_residual;
    cv::absdiff(bg_u8, gray, full_residual);
    const int vx0 = valid_bounds_[0], vy0 = valid_bounds_[1], vx1 = valid_bounds_[2], vy1 = valid_bounds_[3];
    cv::Mat residual = cv::Mat::zeros(shape, CV_8U);
    if (vx1 > vx0 && vy1 > vy0) {
        const cv::Rect valid(vx0, vy0, vx1 - vx0, vy1 - vy0);
        full_residual(valid).copyTo(residual(valid));
    }
    const int adaptive = adaptive_diff_threshold(residual, valid_bounds_, params_.thresh);
    const int pair_threshold = adaptive_diff_threshold(pair_diff, valid_bounds_, params_.thresh);
    const double changed_fraction = fraction_above(pair_diff, valid_bounds_, std::max(22, adaptive));
    const bool alignment_failed = stabilise_ && matrix.empty();
    const bool hard_cut = changed_fraction > 0.18 || (alignment_failed && changed_fraction > 0.055);
    const bool disturbed = changed_fraction > 0.025 || hard_cut;

    // frame_blobs: all blobs of min(residual, pair_diff) that pass the low
    // gates.
    const int level = std::max(8, pair_threshold);
    const double peak_gate = std::max(PEAK_FLOOR, PEAK_RATIO * level);
    cv::Mat current_motion;
    cv::min(residual, pair_diff, current_motion);
    DetectParams gates;
    gates.thresh = level;
    gates.min_area = MIN_AREA;
    gates.max_area = std::numeric_limits<double>::infinity();
    gates.min_aspect = 0;
    gates.max_aspect = std::numeric_limits<double>::infinity();
    std::vector<CandidateBlob> blobs;
    for (const Candidate& cand : find_candidates(current_motion, gates)) {
        const cv::Rect box(cand.box.x, cand.box.y, cand.box.w, cand.box.h);
        std::vector<uint8_t> motion_all, motion_active, foreground_active;
        uint8_t peak = 0;
        for (int y = box.y; y < box.y + box.height; ++y) {
            const uint8_t* m = pair_diff.ptr<uint8_t>(y);
            const uint8_t* f = residual.ptr<uint8_t>(y);
            const uint8_t* c = current_motion.ptr<uint8_t>(y);
            for (int x = box.x; x < box.x + box.width; ++x) {
                motion_all.push_back(m[x]);
                if (m[x] > level) {
                    motion_active.push_back(m[x]);
                    foreground_active.push_back(f[x]);
                }
                peak = std::max(peak, c[x]);
            }
        }
        if (motion_active.empty()) continue;
        if (peak < peak_gate) continue;
        const double motion_median = np_median_u8(motion_active);
        const double fg_ratio = np_median_u8(foreground_active) / std::max(motion_median, 1.0);
        CandidateBlob b;
        b.frame = frame_idx;
        b.cx = static_cast<float>(cand.cx);
        b.cy = static_cast<float>(cand.cy);
        b.area = static_cast<float>(cand.area);
        b.peak = peak;
        b.mean = static_cast<float>(cand.strength);
        b.motion_strength = static_cast<float>(np_percentile_u8(motion_all, 85));
        b.motion_fraction =
            static_cast<float>(static_cast<double>(motion_active.size()) / static_cast<double>(box.area()));
        b.fg_ratio = static_cast<float>(fg_ratio);
        b.ghost = fg_ratio < GHOST_RATIO;
        b.angle = static_cast<float>(cand.angle);
        b.length = static_cast<float>(cand.length);
        b.width = static_cast<float>(cand.length / cand.aspect);
        b.x1 = static_cast<float>(cand.p1.x);
        b.y1 = static_cast<float>(cand.p1.y);
        b.x2 = static_cast<float>(cand.p2.x);
        b.y2 = static_cast<float>(cand.p2.y);
        b.bx = static_cast<int16_t>(box.x);
        b.by = static_cast<int16_t>(box.y);
        b.bw = static_cast<int16_t>(box.width);
        b.bh = static_cast<int16_t>(box.height);
        blobs.push_back(b);
    }

    if (hard_cut) {
        // As in the tracker, the cut frame opens the new scene.
        gray.convertTo(background_, CV_32F);
        valid_bounds_ = valid_bounds_for(gray);
        scene_ += 1;
    } else {
        cv::accumulateWeighted(gray, background_, BACKGROUND_RATE);
    }
    row.scene = scene_;
    row.stabilised = !matrix.empty();
    row.disturbed = disturbed;
    row.hard_cut = hard_cut;
    row.adaptive = adaptive;
    row.pair_threshold = pair_threshold;
    row.changed_fraction = static_cast<float>(changed_fraction);
    row.blob_count = static_cast<int>(blobs.size());
    if (!matrix.empty()) {
        row.has_matrix = true;
        for (int i = 0; i < 6; ++i) row.matrix[i] = matrix.at<double>(i / 3, i % 3);
    }
    for (CandidateBlob& b : blobs) {
        b.scene = scene_;
        table.blobs.push_back(b);
    }
    table.frames.push_back(row);
}

namespace {
constexpr char kMagic[4] = {'A', 'E', 'C', 'T'};
constexpr uint32_t kVersion = 1;

template <typename T>
void put(std::string& out, T value) {
    out.append(reinterpret_cast<const char*>(&value), sizeof(T));
}
template <typename T>
bool get(const std::string& in, size_t& at, T& value) {
    if (at + sizeof(T) > in.size()) return false;
    std::memcpy(&value, in.data() + at, sizeof(T));
    at += sizeof(T);
    return true;
}
}  // namespace

// Layout (little-endian, packed): "AECT", u32 version, f8 fps, i4 width,
// i4 height, u32 frames, u32 blobs; then each frame (i4 frame, f8 time_s,
// u1 first, duplicate, stabilised, disturbed, hard_cut, i4 scene, adaptive,
// pair_threshold, f4 changed_fraction, i4 blob_start, blob_count,
// u1 has_matrix, f8 matrix[6]) and each blob (i4 frame, scene, f4 cx, cy,
// area, peak, mean, motion_strength, motion_fraction, fg_ratio, u1 ghost,
// f4 angle, length, width, x1, y1, x2, y2, i2 bx, by, bw, bh).
bool CandidateTable::save(const std::string& path) const {
    std::string out(kMagic, 4);
    put(out, kVersion);
    put(out, fps);
    put<int32_t>(out, width);
    put<int32_t>(out, height);
    put<uint32_t>(out, static_cast<uint32_t>(frames.size()));
    put<uint32_t>(out, static_cast<uint32_t>(blobs.size()));
    for (const CandidateFrame& f : frames) {
        put<int32_t>(out, f.frame);
        put(out, f.time_s);
        for (bool flag : {f.first, f.duplicate, f.stabilised, f.disturbed, f.hard_cut}) put<uint8_t>(out, flag);
        put<int32_t>(out, f.scene);
        put<int32_t>(out, f.adaptive);
        put<int32_t>(out, f.pair_threshold);
        put(out, f.changed_fraction);
        put<int32_t>(out, f.blob_start);
        put<int32_t>(out, f.blob_count);
        put<uint8_t>(out, f.has_matrix);
        for (double m : f.matrix) put(out, m);
    }
    for (const CandidateBlob& b : blobs) {
        put<int32_t>(out, b.frame);
        put<int32_t>(out, b.scene);
        for (float v : {b.cx, b.cy, b.area, b.peak, b.mean, b.motion_strength, b.motion_fraction, b.fg_ratio})
            put(out, v);
        put<uint8_t>(out, b.ghost);
        for (float v : {b.angle, b.length, b.width, b.x1, b.y1, b.x2, b.y2}) put(out, v);
        for (int16_t v : {b.bx, b.by, b.bw, b.bh}) put(out, v);
    }
    std::ofstream file(path, std::ios::binary);
    file.write(out.data(), static_cast<std::streamsize>(out.size()));
    return static_cast<bool>(file);
}

bool CandidateTable::load(const std::string& path) {
    std::ifstream file(path, std::ios::binary);
    if (!file) return false;
    const std::string in((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
    size_t at = 4;
    if (in.size() < 4 || std::memcmp(in.data(), kMagic, 4) != 0) return false;
    uint32_t version = 0, frame_count = 0, blob_count = 0;
    int32_t w = 0, h = 0;
    if (!get(in, at, version) || version != kVersion || !get(in, at, fps) || !get(in, at, w) || !get(in, at, h) ||
        !get(in, at, frame_count) || !get(in, at, blob_count))
        return false;
    width = w;
    height = h;
    frames.assign(frame_count, {});
    blobs.assign(blob_count, {});
    auto flag = [&](bool& value) {
        uint8_t v = 0;
        const bool ok = get(in, at, v);
        value = v != 0;
        return ok;
    };
    for (CandidateFrame& f : frames) {
        int32_t i32 = 0;
        bool ok = get(in, at, i32);
        f.frame = i32;
        ok = ok && get(in, at, f.time_s) && flag(f.first) && flag(f.duplicate) && flag(f.stabilised) &&
             flag(f.disturbed) && flag(f.hard_cut);
        int32_t scene = 0, adaptive = 0, pair = 0, start = 0, count = 0;
        ok = ok && get(in, at, scene) && get(in, at, adaptive) && get(in, at, pair) &&
             get(in, at, f.changed_fraction) && get(in, at, start) && get(in, at, count) && flag(f.has_matrix);
        for (double& m : f.matrix) ok = ok && get(in, at, m);
        if (!ok) return false;
        f.scene = scene;
        f.adaptive = adaptive;
        f.pair_threshold = pair;
        f.blob_start = start;
        f.blob_count = count;
    }
    for (CandidateBlob& b : blobs) {
        int32_t frame = 0, scene = 0;
        bool ok = get(in, at, frame) && get(in, at, scene);
        for (float* v : {&b.cx, &b.cy, &b.area, &b.peak, &b.mean, &b.motion_strength, &b.motion_fraction,
                         &b.fg_ratio})
            ok = ok && get(in, at, *v);
        ok = ok && flag(b.ghost);
        for (float* v : {&b.angle, &b.length, &b.width, &b.x1, &b.y1, &b.x2, &b.y2}) ok = ok && get(in, at, *v);
        for (int16_t* v : {&b.bx, &b.by, &b.bw, &b.bh}) ok = ok && get(in, at, *v);
        if (!ok) return false;
        b.frame = frame;
        b.scene = scene;
    }
    return at == in.size();
}

}  // namespace archerry
