#include "detection.hpp"

#include <array>

#include <opencv2/geometry.hpp>
#include <opencv2/imgproc.hpp>

#include "pyutil.hpp"

namespace archerry {

// motion_tracker.py: Candidate.__init__ (L273)
Candidate::Candidate(const std::vector<cv::Point>& contour) {
    const cv::Moments m = cv::moments(contour);
    if (m.m00 > 0) {
        cx = m.m10 / m.m00;
        cy = m.m01 / m.m00;
    } else {
        const cv::Rect r = cv::boundingRect(contour);
        cx = r.x + r.width / 2.0;
        cy = r.y + r.height / 2.0;
    }
    area = cv::contourArea(contour);
    const cv::Rect r = cv::boundingRect(contour);
    box = {r.x, r.y, r.width, r.height};

    // minAreaRect gives the true elongation of a blur streak, which an
    // axis-aligned bounding box would miss for diagonal flight paths.
    const cv::RotatedRect rect = cv::minAreaRect(contour);
    const double rcx = rect.center.x, rcy = rect.center.y;
    const double rw = rect.size.width, rh = rect.size.height;
    const double ang = rect.angle;
    const double long_side = std::max(rw, rh);
    const double short_side = std::max(std::min(rw, rh), 1e-6);
    aspect = long_side / short_side;
    length = long_side;
    angle = rw >= rh ? ang : ang + 90.0;
    const double theta = np_radians(angle);
    const double dx = std::cos(theta) * long_side * 0.5;
    const double dy = std::sin(theta) * long_side * 0.5;
    p1 = {rcx - dx, rcy - dy};
    p2 = {rcx + dx, rcy + dy};
}

// motion_tracker.py: Candidate.translate (L302)
Candidate& Candidate::translate(double dx, double dy) {
    cx += dx;
    cy += dy;
    box.x += static_cast<int>(dx);
    box.y += static_cast<int>(dy);
    p1 = {p1.x + dx, p1.y + dy};
    p2 = {p2.x + dx, p2.y + dy};
    return *this;
}

// motion_tracker.py: Candidate.tip (L311)
Point2d Candidate::tip(double vx, double vy) const {
    if (std::fabs(vx) + std::fabs(vy) < 1e-6) return {cx, cy};
    const double projection1 = p1.x * vx + p1.y * vy;
    const double projection2 = p2.x * vx + p2.y * vy;
    return projection1 >= projection2 ? p1 : p2;
}

// motion_tracker.py: find_candidates (L321)
std::vector<Candidate> find_candidates(const cv::Mat& diff, const DetectParams& params,
                                       const std::optional<Box>& roi) {
    // Morphology needs a few pixels of context beyond a tracking ROI.
    cv::Mat work = diff;
    int ox = 0, oy = 0;
    if (roi) {
        if (roi->w <= 0 || roi->h <= 0) return {};
        const int pad = 3;
        const int x0 = std::max(0, roi->x - pad), y0 = std::max(0, roi->y - pad);
        const int x1 = std::min(diff.cols, roi->x + roi->w + pad);
        const int y1 = std::min(diff.rows, roi->y + roi->h + pad);
        if (x1 <= x0 || y1 <= y0) return {};
        work = diff(cv::Rect(x0, y0, x1 - x0, y1 - y0));
        ox = x0;
        oy = y0;
    }
    if (work.empty()) return {};

    cv::Mat mask;
    cv::threshold(work, mask, params.thresh, 255, cv::THRESH_BINARY);
    // An isotropic opening deletes a one- or two-pixel arrow shaft. Closing
    // joins compression-broken pieces.
    static const cv::Mat square = cv::Mat::ones(3, 3, CV_8U);
    static const cv::Mat cross = cv::getStructuringElement(cv::MORPH_CROSS, cv::Size(3, 3));
    cv::morphologyEx(mask, mask, cv::MORPH_CLOSE, square, cv::Point(-1, -1), 1);
    cv::dilate(mask, mask, cross, cv::Point(-1, -1), 1);

    std::vector<std::vector<cv::Point>> contours;
    cv::findContours(mask, contours, cv::RETR_EXTERNAL, cv::CHAIN_APPROX_SIMPLE);

    std::vector<Candidate> out;
    const double min_aspect = params.min_aspect / 10.0;
    const double max_aspect = params.max_aspect / 10.0;
    for (const auto& c : contours) {
        // The area gate first, on the area Candidate computes: most contours
        // are specks, and its moments and minAreaRect cost far more.
        const double area = cv::contourArea(c);
        if (!(params.min_area <= area && area <= params.max_area)) continue;
        Candidate cand(c);
        if (!(min_aspect <= cand.aspect && cand.aspect <= max_aspect)) continue;
        const Box& b = cand.box;
        const cv::Mat patch = work(cv::Rect(b.x, b.y, b.w, b.h));
        if (!patch.empty()) {
            uint64_t sum = 0, count = 0;
            for (int y = 0; y < patch.rows; ++y) {
                const uint8_t* row = patch.ptr<uint8_t>(y);
                for (int x = 0; x < patch.cols; ++x) {
                    if (row[x] > params.thresh) {
                        sum += row[x];
                        ++count;
                    }
                }
            }
            cand.strength = count ? static_cast<double>(sum) / static_cast<double>(count) : 0.0;
        }
        cand.threshold = params.thresh;
        cand.translate(ox, oy);
        if (roi) {
            if (!(roi->x <= cand.cx && cand.cx < roi->x + roi->w && roi->y <= cand.cy &&
                  cand.cy < roi->y + roi->h))
                continue;
        }
        out.push_back(cand);
    }
    return out;
}

cv::Mat bounded_residual(const cv::Mat& background, const cv::Mat& gray, const cv::Vec4i& bounds) {
    cv::Mat residual = cv::Mat::zeros(gray.size(), CV_8U);
    const int x0 = std::max(0, bounds[0]), y0 = std::max(0, bounds[1]);
    const int x1 = std::min(gray.cols, bounds[2]), y1 = std::min(gray.rows, bounds[3]);
    for (int y = y0; y < y1; ++y) {
        const float* b = background.ptr<float>(y);
        const uint8_t* g = gray.ptr<uint8_t>(y);
        uint8_t* o = residual.ptr<uint8_t>(y);
        for (int x = x0; x < x1; ++x) {
            // trunc_u8, written so that it vectorises: NaN and below 0 give
            // 0, 255 and above 255, the rest truncate.
            float v = b[x] > 0.0f ? b[x] : 0.0f;
            v = v < 255.0f ? v : 255.0f;
            const int u = static_cast<int>(v), w = g[x];
            o[x] = static_cast<uint8_t>(u > w ? u - w : w - u);
        }
    }
    return residual;
}

double fraction_above(const cv::Mat& image, const cv::Vec4i& b, double level) {
    const int x0 = b[0], y0 = b[1], x1 = b[2], y1 = b[3];
    if (x1 <= x0 || y1 <= y0) return 1.0;
    const double area = static_cast<double>(x1 - x0) * (y1 - y0);
    // A whole pixel value v is above level exactly when it is above
    // floor(level), so the comparison can be made in bytes.
    if (std::isnan(level)) return 0.0;
    const double floor_level = std::floor(level);
    if (floor_level < 0.0) return 1.0;
    if (floor_level >= 255.0) return 0.0;
    const uint8_t t = static_cast<uint8_t>(floor_level);
    uint64_t count = 0;
    for (int y = y0; y < y1; ++y) {
        const uint8_t* row = image.ptr<uint8_t>(y);
        uint32_t above = 0;
        for (int x = x0; x < x1; ++x) above += row[x] > t;
        count += above;
    }
    return static_cast<double>(count) / area;
}

// motion_tracker.py: adaptive_diff_threshold (L382)
int adaptive_diff_threshold(const cv::Mat& diff, const cv::Vec4i& bounds, int ceiling) {
    const int x0 = std::max(0, bounds[0]), y0 = std::max(0, bounds[1]);
    const int x1 = std::min(diff.cols, bounds[2]), y1 = std::min(diff.rows, bounds[3]);
    std::array<uint64_t, 256> hist{};
    uint64_t n = 0;
    for (int y = y0; y < y1; y += 4) {
        const uint8_t* row = diff.ptr<uint8_t>(y);
        for (int x = x0; x < x1; x += 4) {
            ++hist[row[x]];
            ++n;
        }
    }
    if (n < 64) return std::max(8, ceiling);

    auto kth = [&](uint64_t k) {
        uint64_t cumulative = 0;
        for (int v = 0; v < 256; ++v) {
            cumulative += hist[v];
            if (cumulative > k) return v;
        }
        return 255;
    };
    // np.median on the float32 sample: the middle pair averages in float32,
    // which is exact for integer pixel values.
    float median;
    if (n % 2 == 1) {
        median = static_cast<float>(kth(n / 2));
    } else {
        median = (static_cast<float>(kth(n / 2 - 1)) + static_cast<float>(kth(n / 2))) / 2.0f;
    }
    // Median absolute deviation, over the same histogram.
    std::array<std::pair<float, uint64_t>, 256> deviations;
    for (int v = 0; v < 256; ++v)
        deviations[v] = {std::fabs(static_cast<float>(v) - median), hist[v]};
    std::sort(deviations.begin(), deviations.end(),
              [](const auto& a, const auto& b) { return a.first < b.first; });
    auto kth_deviation = [&](uint64_t k) {
        uint64_t cumulative = 0;
        for (const auto& [d, count] : deviations) {
            cumulative += count;
            if (cumulative > k) return d;
        }
        return deviations.back().first;
    };
    float mad;
    if (n % 2 == 1) {
        mad = kth_deviation(n / 2);
    } else {
        mad = (kth_deviation(n / 2 - 1) + kth_deviation(n / 2)) / 2.0f;
    }
    const double sigma = std::max(1.0, 1.4826 * static_cast<double>(mad));
    const double value = static_cast<double>(median) + 6.0 * sigma + 3.0;
    const double upper = std::max(10, ceiling);
    return static_cast<int>(std::clamp(value, 10.0, upper));
}

double patch_percentile(const cv::Mat& image, const cv::Rect& rect, double q) {
    std::vector<uint8_t> values;
    values.reserve(static_cast<size_t>(rect.area()));
    for (int y = rect.y; y < rect.y + rect.height; ++y) {
        const uint8_t* row = image.ptr<uint8_t>(y);
        values.insert(values.end(), row + rect.x, row + rect.x + rect.width);
    }
    return np_percentile_u8(values, q);
}

// motion_tracker.py: find_flight_candidates (L396)
std::vector<Candidate> find_flight_candidates(const cv::Mat& residual, const cv::Mat& pair_diff,
                                              const Params& params,
                                              const std::optional<Box>& roi,
                                              int noise_threshold) {
    DetectParams detect = detect_params(params);
    detect.thresh = std::max(8, noise_threshold);
    detect.min_area = std::max(2, static_cast<int>(params.min_area * 0.08));
    detect.min_aspect = 10;
    cv::Mat current_motion;
    cv::min(residual, pair_diff, current_motion);
    std::vector<Candidate> candidates = find_candidates(current_motion, detect, roi);
    std::vector<Candidate> out;
    for (Candidate& cand : candidates) {
        const cv::Rect r(cand.box.x, cand.box.y, cand.box.w, cand.box.h);
        std::vector<uint8_t> motion_active, foreground_active, motion_all;
        motion_all.reserve(static_cast<size_t>(r.area()));
        for (int y = r.y; y < r.y + r.height; ++y) {
            const uint8_t* m = pair_diff.ptr<uint8_t>(y);
            const uint8_t* f = residual.ptr<uint8_t>(y);
            for (int x = r.x; x < r.x + r.width; ++x) {
                motion_all.push_back(m[x]);
                if (m[x] > detect.thresh) {
                    motion_active.push_back(m[x]);
                    foreground_active.push_back(f[x]);
                }
            }
        }
        if (motion_active.empty()) continue;
        const size_t active_count = motion_active.size();
        // Reject a disappearing old shaft even if background interpolation
        // leaves a weaker residual at its previous location.
        if (np_median_u8(foreground_active) < 0.65 * np_median_u8(motion_active)) continue;
        cand.motion_strength = np_percentile_u8(motion_all, 85);
        cand.motion_fraction = static_cast<double>(active_count) / static_cast<double>(r.area());
        if (cand.motion_strength >= std::max(20.0, 1.50 * detect.thresh)) out.push_back(cand);
    }
    return out;
}

// motion_tracker.py: angle_difference (L450)
double angle_difference(double a, double b) {
    return std::fabs(py_mod(a - b + 90.0, 180.0) - 90.0);
}

// motion_tracker.py: _signed_direction (L455)
double signed_direction(double a, double b) {
    return py_mod(a - b + 180.0, 360.0) - 180.0;
}

// motion_tracker.py: _mean_direction (L465): np.radians of a float64 array,
// then arctan2 of the means of its sines and cosines.
double mean_direction(const std::vector<double>& angles) {
    std::vector<double> sines, cosines;
    for (double a : angles) {
        const double r = np_radians(a);
        sines.push_back(std::sin(r));
        cosines.push_back(std::cos(r));
    }
    const double n = static_cast<double>(angles.size());
    return np_degrees(std::atan2(np_sum(sines) / n, np_sum(cosines) / n));
}

// motion_tracker.py: is_duplicate_frame (L433)
bool is_duplicate_frame(const cv::Mat& previous, const cv::Mat& current, int level,
                        int tolerance) {
    if (previous.empty() || current.empty() || previous.size() != current.size()) return false;
    int count = 0;
    for (int y = 0; y < current.rows; ++y) {
        const uint8_t* a = previous.ptr<uint8_t>(y);
        const uint8_t* b = current.ptr<uint8_t>(y);
        for (int x = 0; x < current.cols; ++x) {
            const int d = a[x] > b[x] ? a[x] - b[x] : b[x] - a[x];
            if (d > level && ++count > tolerance) return false;
        }
    }
    return true;
}

// motion_tracker.py: content_bounds (L452)
cv::Vec4i content_bounds(const cv::Mat& gray, int level) {
    std::vector<int> rows, cols;
    std::vector<uint64_t> col_sums(static_cast<size_t>(gray.cols), 0);
    for (int y = 0; y < gray.rows; ++y) {
        const uint8_t* row = gray.ptr<uint8_t>(y);
        uint64_t sum = 0;
        for (int x = 0; x < gray.cols; ++x) {
            sum += row[x];
            col_sums[x] += row[x];
        }
        if (static_cast<double>(sum) / gray.cols > level) rows.push_back(y);
    }
    for (int x = 0; x < gray.cols; ++x)
        if (static_cast<double>(col_sums[x]) / gray.rows > level) cols.push_back(x);
    if (rows.size() < 8 || cols.size() < 8) return {0, 0, gray.cols, gray.rows};
    return {cols.front(), rows.front(), cols.back() + 1, rows.back() + 1};
}

}  // namespace archerry
