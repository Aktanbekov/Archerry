#include "trajectory_finder.hpp"

#include <algorithm>
#include <array>
#include <climits>
#include <cmath>
#include <map>
#include <set>
#include <unordered_map>
#include <utility>

#include <opencv2/core.hpp>

#include "pyutil.hpp"

namespace archerry {

namespace {

constexpr double CONTRAST_REF = 70.0;

// np.median of a float64 (or integer) array.
double np_median_d(std::vector<double> v) {
    std::sort(v.begin(), v.end());
    const size_t n = v.size();
    return n % 2 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2.0;
}

// Python float // float (CPython's float_floor_div).
double py_floordiv(double vx, double wx) {
    double mod = std::fmod(vx, wx);
    double div = (vx - mod) / wx;
    if (mod != 0.0) {
        if ((wx < 0) != (mod < 0)) div -= 1.0;
    }
    if (div != 0.0) {
        double floordiv = std::floor(div);
        if (div - floordiv > 0.5) floordiv += 1.0;
        return floordiv;
    }
    return std::copysign(0.0, vx / wx);
}

// For every row, the camera motion chained from its scene's first picture
// row, as Segment.__init__ chains it: rows that are duplicates, the first
// frame or hard cuts are not part of any segment.
bool in_segment(const CandidateFrame& f) { return !f.duplicate && !f.first && !f.hard_cut; }

cv::Matx33d row_matrix(const CandidateFrame& f) {
    return {f.matrix[0], f.matrix[1], f.matrix[2], f.matrix[3], f.matrix[4], f.matrix[5], 0.0, 0.0, 1.0};
}

std::vector<cv::Matx33d> scene_chains(const CandidateTable& table) {
    std::vector<cv::Matx33d> chains(table.frames.size(), cv::Matx33d::eye());
    int scene = -1;
    cv::Matx33d chain = cv::Matx33d::eye();
    for (size_t r = 0; r < table.frames.size(); ++r) {
        const CandidateFrame& f = table.frames[r];
        if (!in_segment(f)) continue;
        if (f.scene != scene) {
            scene = f.scene;
            chain = cv::Matx33d::eye();
        } else if (f.has_matrix) {
            chain = row_matrix(f) * chain;
        }
        chains[r] = chain;
    }
    return chains;
}

using Link = std::pair<int, int>;  // (frame position in segment, point index)

// trajectory_finder.py: Segment
struct Segment {
    std::vector<size_t> rows;
    std::vector<int> frame;
    std::vector<std::vector<cv::Point2d>> points;  // positions in the reference
    std::vector<std::vector<size_t>> index;        // rows of the table's blobs
    std::vector<int> count;                        // blobs per frame, ghosts left out
    std::vector<std::vector<char>> recurrent;
    std::vector<std::vector<char>> seedable;
    int scene = 0;

    Segment(const CandidateTable& table, std::vector<size_t> rows_, const std::vector<cv::Matx33d>& chains,
            const FinderParams& params)
        : rows(std::move(rows_)) {
        scene = table.frames[rows.front()].scene;
        for (size_t r : rows) {
            const CandidateFrame& f = table.frames[r];
            frame.push_back(f.frame);
            // xy @ to_ref.T, xy being (cx, cy, 1)
            const cv::Matx33d to_ref = chains[r].inv();
            std::vector<cv::Point2d> pts;
            std::vector<size_t> idx;
            for (int b = f.blob_start; b < f.blob_start + f.blob_count; ++b) {
                const CandidateBlob& blob = table.blobs[b];
                if (blob.ghost) continue;
                const double x = blob.cx, y = blob.cy;
                pts.push_back({(x * to_ref(0, 0) + y * to_ref(0, 1)) + to_ref(0, 2),
                               (x * to_ref(1, 0) + y * to_ref(1, 1)) + to_ref(1, 2)});
                idx.push_back(static_cast<size_t>(b));
            }
            count.push_back(static_cast<int>(idx.size()));
            points.push_back(std::move(pts));
            index.push_back(std::move(idx));
        }
        find_recurrence(params);
        for (size_t k = 0; k < points.size(); ++k) {
            std::vector<char> seeds(points[k].size());
            std::vector<size_t> strong;
            for (size_t i = 0; i < points[k].size(); ++i) {
                const CandidateBlob& blob = table.blobs[index[k][i]];
                seeds[i] = !recurrent[k][i] && blob.peak >= params.seed_peak && blob.area >= params.seed_area;
                if (seeds[i]) strong.push_back(i);
            }
            // Only the seed_max strongest seed: np.argsort(-peak,
            // kind="stable"), so equal peaks keep blob order.
            if (strong.size() > static_cast<size_t>(params.seed_max)) {
                std::stable_sort(strong.begin(), strong.end(), [&](size_t a, size_t b) {
                    return table.blobs[index[k][a]].peak > table.blobs[index[k][b]].peak;
                });
                for (size_t j = params.seed_max; j < strong.size(); ++j) seeds[strong[j]] = 0;
            }
            seedable.push_back(std::move(seeds));
        }
    }

    // Segment._recurrence: a blob with a blob within recur_px in at least
    // recur_frames other frames of the surrounding window is scenery.
    void find_recurrence(const FinderParams& params) {
        const double radius = params.recur_px;
        const int window = params.recur_window;
        struct Entry {
            int k;
            double x, y;
        };
        std::unordered_map<int64_t, std::vector<Entry>> cells;
        auto key = [](int64_t cx, int64_t cy) { return (cx << 32) ^ (cy & 0xffffffffLL); };
        auto cell = [&](double v) { return static_cast<int64_t>(py_floordiv(v, radius)); };
        for (size_t k = 0; k < points.size(); ++k)
            for (const cv::Point2d& p : points[k])
                cells[key(cell(p.x), cell(p.y))].push_back({static_cast<int>(k), p.x, p.y});
        recurrent.clear();
        for (size_t k = 0; k < points.size(); ++k) {
            std::vector<char> flags(points[k].size(), 0);
            for (size_t i = 0; i < points[k].size(); ++i) {
                const double x = points[k][i].x, y = points[k][i].y;
                const int64_t cx = cell(x), cy = cell(y);
                std::set<int> seen;
                for (int dx = -1; dx <= 1; ++dx)
                    for (int dy = -1; dy <= 1; ++dy) {
                        const auto found = cells.find(key(cx + dx, cy + dy));
                        if (found == cells.end()) continue;
                        for (const Entry& e : found->second) {
                            const double u = e.x - x, v = e.y - y;
                            if (e.k != static_cast<int>(k) && std::abs(e.k - static_cast<int>(k)) <= window &&
                                u * u + v * v <= radius * radius)
                                seen.insert(e.k);
                        }
                    }
                flags[i] = static_cast<int>(seen.size()) >= params.recur_frames;
            }
            recurrent.push_back(std::move(flags));
        }
    }

    const cv::Point2d& at(const Link& link) const { return points[link.first][link.second]; }
};

// trajectory_finder.py: fit_line. Centre and unit direction of the points'
// principal axis, oriented from the first point to the last.
void fit_line(const std::vector<cv::Point2d>& xy, cv::Point2d& centre, cv::Point2d& direction) {
    // np.mean(axis=0) sums the rows in order.
    double sx = 0.0, sy = 0.0;
    for (const cv::Point2d& p : xy) {
        sx += p.x;
        sy += p.y;
    }
    const double n = static_cast<double>(xy.size());
    centre = {sx / n, sy / n};
    // The first right-singular vector of the centred points: the
    // eigenvector of their 2x2 scatter matrix with the larger eigenvalue.
    double sxx = 0.0, syy = 0.0, sxy = 0.0;
    for (const cv::Point2d& p : xy) {
        const double dx = p.x - centre.x, dy = p.y - centre.y;
        sxx += dx * dx;
        syy += dy * dy;
        sxy += dx * dy;
    }
    const double theta = 0.5 * std::atan2(2.0 * sxy, sxx - syy);
    direction = {std::cos(theta), std::sin(theta)};
    const cv::Point2d span = xy.back() - xy.front();
    if (span.x * direction.x + span.y * direction.y < 0) direction = -direction;
}

// trajectory_finder.py: projective_residual. RMS error of
// s(t) = (a + b t)/(1 + c t), fitted linearly.
double projective_residual(const std::vector<double>& times, const std::vector<double>& s) {
    const int n = static_cast<int>(times.size());
    if (n < 4) return 0.0;
    cv::Mat design(n, 3, CV_64F), rhs(n, 1, CV_64F);
    std::vector<double> t(n);
    for (int i = 0; i < n; ++i) {
        t[i] = times[i] - times[0];
        design.at<double>(i, 0) = 1.0;
        design.at<double>(i, 1) = t[i];
        design.at<double>(i, 2) = -t[i] * s[i];
        rhs.at<double>(i, 0) = s[i];
    }
    cv::Mat coef;
    cv::solve(design, rhs, coef, cv::DECOMP_SVD);
    const double a = coef.at<double>(0), b = coef.at<double>(1), c = coef.at<double>(2);
    std::vector<double> squares(n);
    for (int i = 0; i < n; ++i) {
        const double denominator = 1 + c * t[i];
        if (denominator <= 0.05) return INFINITY;
        const double e = (a + b * t[i]) / denominator - s[i];
        squares[i] = e * e;
    }
    return std::sqrt(np_sum(squares) / n);
}

// trajectory_finder.py: _candidates_along. The point of frame k that
// continues the path one step past s_last, or -1.
int candidates_along(const Segment& seg, int k, const cv::Point2d& centre, const cv::Point2d& direction,
                     double s_last, const double* v_last, double dt, const FinderParams& params,
                     const std::vector<double>* curve) {
    const std::vector<cv::Point2d>& pts = seg.points[k];
    if (pts.empty()) return -1;
    int best = -1;
    double best_cost = INFINITY;
    for (size_t i = 0; i < pts.size(); ++i) {
        const double rx = pts[i].x - centre.x, ry = pts[i].y - centre.y;
        const double s = rx * direction.x + ry * direction.y;
        double perp = rx * -direction.y + ry * direction.x;
        if (curve) perp = perp - np_polyval(*curve, s);
        const double step = (s - s_last) / dt;
        const double tol = params.perp_px + params.perp_share * std::fabs(s);
        bool ok = std::fabs(perp) <= tol && step >= params.min_speed && step <= params.max_speed;
        if (v_last) {
            const double ratio = step / std::max(*v_last, 1e-6);
            ok = ok && ratio >= params.step_ratio_min && ratio <= params.step_ratio_max;
        }
        if (!ok) continue;
        double cost = std::fabs(perp) / tol;
        if (v_last) cost = std::fabs(perp) / tol + std::fabs(step - *v_last) / std::max(*v_last, 6.0);
        // np.argmin: the first of equal minima.
        if (best < 0 || cost < best_cost) {
            best = static_cast<int>(i);
            best_cost = cost;
        }
    }
    return best;
}

// trajectory_finder.py: grow. Extend a chain forwards and backwards in
// time, one point per frame.
std::vector<Link> grow(const Segment& seg, std::vector<Link> chain, const FinderParams& params) {
    const int n = static_cast<int>(seg.frame.size());
    for (int direction_in_time : {1, -1}) {
        for (;;) {
            std::vector<Link> ordered = chain;
            if (direction_in_time == -1) std::reverse(ordered.begin(), ordered.end());
            std::vector<cv::Point2d> xy;
            std::vector<double> times;
            for (const Link& link : ordered) {
                xy.push_back(seg.at(link));
                times.push_back(seg.frame[link.first]);
            }
            cv::Point2d centre, axis;
            fit_line(xy, centre, axis);
            std::vector<double> s, perp;
            for (const cv::Point2d& p : xy) {
                const double dx = p.x - centre.x, dy = p.y - centre.y;
                s.push_back(dx * axis.x + dy * axis.y);
                perp.push_back(dx * -axis.y + dy * axis.x);
            }
            std::vector<double> curve;
            if (xy.size() >= 5) curve = np_polyfit(s, perp, 2, std::vector<double>(s.size(), 1.0));
            double v_last = 0.0;
            const bool has_v = s.size() >= 2;
            if (has_v) {
                const double dt_last = std::fabs(times[times.size() - 1] - times[times.size() - 2]);
                v_last = (s[s.size() - 1] - s[s.size() - 2]) / dt_last;
            }
            const int last_k = ordered.back().first;
            // The target shaking after an impact, not this flight: a frame
            // far busier than the flight's own (np.median of the counts),
            // and the next picture frame too, so a one-frame burst (dust
            // kicked up by the landing) still ends the flight.
            std::vector<double> counts;
            for (const Link& link : chain) counts.push_back(seg.count[link.first]);
            const double shaken = std::max(static_cast<double>(params.shake_floor),
                                           params.shake_ratio * np_median_d(counts));
            bool added = false;
            for (int gap = 1; gap <= params.max_gap; ++gap) {
                const int k = last_k + gap * direction_in_time;
                if (!(0 <= k && k < n)) break;
                // np.all(seg.count[k:k + 2] >= shaken)
                if (seg.count[k] >= shaken && (k + 1 >= n || seg.count[k + 1] >= shaken)) continue;
                const double dt = std::fabs(seg.frame[k] - times.back());
                const int pick = candidates_along(seg, k, centre, axis, s.back(), has_v ? &v_last : nullptr, dt,
                                                  params, curve.empty() ? nullptr : &curve);
                if (pick >= 0) {
                    if (direction_in_time == 1)
                        chain.push_back({k, pick});
                    else
                        chain.insert(chain.begin(), {k, pick});
                    added = true;
                    break;
                }
            }
            if (!added) break;
        }
    }
    return chain;
}

// trajectory_finder.py: seeds. Triplets of seedable points, one per frame,
// that line up, handed to `visit` in numpy's order as they are found (a busy
// segment has far too many to hold at once).
template <class Visit>
void seeds(const Segment& seg, const FinderParams& params, Visit&& visit) {
    const int n = static_cast<int>(seg.frame.size());
    const int gap = params.max_gap;
    std::vector<std::vector<int>> ids(n);
    for (int k = 0; k < n; ++k)
        for (size_t i = 0; i < seg.seedable[k].size(); ++i)
            if (seg.seedable[k][i]) ids[k].push_back(static_cast<int>(i));
    struct Pair {
        int i, j;  // into ids[a], ids[b]
        double dx, dy, dist, speed, ux, uy;
    };
    for (int a = 0; a < n; ++a) {
        if (ids[a].empty()) continue;
        for (int b = a + 1; b < std::min(n, a + gap + 1); ++b) {
            if (ids[b].empty()) continue;
            const double dt1 = seg.frame[b] - seg.frame[a];
            std::vector<Pair> pairs;
            for (size_t i = 0; i < ids[a].size(); ++i)
                for (size_t j = 0; j < ids[b].size(); ++j) {
                    const cv::Point2d& A = seg.points[a][ids[a][i]];
                    const cv::Point2d& B = seg.points[b][ids[b][j]];
                    Pair p;
                    p.i = static_cast<int>(i);
                    p.j = static_cast<int>(j);
                    p.dx = B.x - A.x;
                    p.dy = B.y - A.y;
                    p.dist = std::hypot(p.dx, p.dy);
                    p.speed = p.dist / dt1;
                    if (!(p.speed >= params.seed_min_speed && p.speed <= params.max_speed)) continue;
                    p.ux = p.dx / p.dist;
                    p.uy = p.dy / p.dist;
                    pairs.push_back(p);
                }
            if (pairs.empty()) continue;
            for (int c = b + 1; c < std::min(n, b + gap + 1); ++c) {
                if (ids[c].empty()) continue;
                const double dt2 = seg.frame[c] - seg.frame[b];
                for (const Pair& p : pairs) {
                    const cv::Point2d& B = seg.points[b][ids[b][p.j]];
                    for (size_t q = 0; q < ids[c].size(); ++q) {
                        const cv::Point2d& C = seg.points[c][ids[c][q]];
                        const double bx = C.x - B.x, by = C.y - B.y;
                        const double along = bx * p.ux + by * p.uy;
                        const double perp = std::fabs(bx * p.uy - by * p.ux);
                        const double ratio = (along / dt2) / p.speed;
                        const double tol = params.perp_px + params.perp_share * p.dist;
                        if (perp <= tol && ratio >= params.step_ratio_min && ratio <= params.step_ratio_max &&
                            along / dt2 >= params.seed_min_speed)
                            visit(std::array<Link, 3>{{{a, ids[a][p.i]}, {b, ids[b][p.j]}, {c, ids[c][q]}}});
                    }
                }
            }
        }
    }
}

// trajectory_finder.py: describe
FlightFeatures describe(const Segment& seg, const std::vector<Link>& chain, const CandidateTable& table) {
    std::vector<cv::Point2d> xy;
    std::vector<double> times;
    for (const Link& link : chain) {
        xy.push_back(seg.at(link));
        times.push_back(seg.frame[link.first]);
    }
    cv::Point2d centre, axis;
    fit_line(xy, centre, axis);
    std::vector<double> s, perp;
    for (const cv::Point2d& p : xy) {
        const double dx = p.x - centre.x, dy = p.y - centre.y;
        s.push_back(dx * axis.x + dy * axis.y);
        perp.push_back(dx * -axis.y + dy * axis.x);
    }
    if (xy.size() >= 5) {
        const std::vector<double> curve = np_polyfit(s, perp, 2, std::vector<double>(s.size(), 1.0));
        for (size_t i = 0; i < perp.size(); ++i) perp[i] = perp[i] - np_polyval(curve, s[i]);
    }
    FlightFeatures f;
    f.points = static_cast<int>(xy.size());
    f.span_frames = static_cast<int>(times.back() - times.front()) + 1;
    f.length_px = s.back() - s.front();
    if (s.size() >= 2) {
        double peak_speed = -INFINITY;
        for (size_t i = 1; i < s.size(); ++i)
            peak_speed = std::max(peak_speed, (s[i] - s[i - 1]) / std::max(times[i] - times[i - 1], 1.0));
        f.peak_speed = peak_speed;
    }
    std::vector<double> squares;
    for (double p : perp) squares.push_back(p * p);
    f.perp_rms = std::sqrt(np_sum(squares) / static_cast<double>(squares.size()));
    f.model_rms = projective_residual(times, s);
    std::vector<float> peaks;
    int recurrent = 0;
    for (const Link& link : chain) {
        peaks.push_back(table.blobs[seg.index[link.first][link.second]].peak);
        recurrent += seg.recurrent[link.first][link.second] ? 1 : 0;
    }
    // np.mean of float32 sums and divides in float32.
    f.mean_peak = np_sum_f(peaks) / static_cast<float>(peaks.size());
    f.recurrent_share = static_cast<double>(recurrent) / static_cast<double>(chain.size());
    return f;
}

// trajectory_finder.py: score. One number for how much a flight looks like
// an arrow; a faint chain needs more points to count.
double score(const FlightFeatures& f) {
    const double n = f.points;
    double value = n;
    value -= 2.0 * f.recurrent_share * n;
    value -= 0.25 * std::max(0.0, f.perp_rms - 2.0);
    value -= 0.10 * std::min(f.model_rms, 40.0);
    value += 0.5 * std::min(f.length_px / 150.0, 3.0);
    return value * std::pow(std::clamp(f.mean_peak / CONTRAST_REF, 0.3, 1.8), 1.5);
}

bool heard(double start_s, const std::vector<double>& sounds, const FinderParams& params) {
    for (double t : sounds)
        if (start_s - params.sound_before <= t && t <= start_s + params.sound_after) return true;
    return false;
}

double start_seconds(const FoundFlight& f, double fps) { return (f.frames.front() - 1) / fps; }



}  // namespace

std::vector<FoundFlight> all_flights(const CandidateTable& table, const FinderParams& params, size_t first_row,
                                     size_t end_row, const std::vector<cv::Matx33d>* chains) {
    std::vector<cv::Matx33d> own;
    if (chains == nullptr) {
        own = scene_chains(table);
        chains = &own;
    }
    end_row = std::min(end_row, table.frames.size());
    std::map<int, std::vector<size_t>> scenes;
    for (size_t r = first_row; r < end_row; ++r)
        if (in_segment(table.frames[r])) scenes[table.frames[r].scene].push_back(r);
    std::vector<FoundFlight> flights;
    for (auto& [scene, rows] : scenes) {
        if (rows.size() < 2) continue;
        const Segment seg(table, rows, *chains, params);
        std::set<Link> grown;
        auto add = [&](const std::vector<Link>& chain, const FlightFeatures& features) {
            FoundFlight flight;
            for (const Link& link : chain) {
                flight.frames.push_back(seg.frame[link.first]);
                flight.blobs.push_back(seg.index[link.first][link.second]);
            }
            flight.features = features;
            flight.score = score(features);
            flight.scene = seg.scene;
            flights.push_back(std::move(flight));
        };
        seeds(seg, params, [&](const std::array<Link, 3>& seed) {
            if (std::all_of(seed.begin(), seed.end(), [&](const Link& l) { return grown.count(l) > 0; })) return;
            const std::vector<Link> chain = grow(seg, std::vector<Link>(seed.begin(), seed.end()), params);
            grown.insert(chain.begin(), chain.end());
            add(chain, describe(seg, chain, table));
        });
        // trajectory_finder.py: streak_flights. Single frames holding one long
        // thin streak, as fast arrows leave, scored like any flight.
        for (size_t k = 0; k < seg.index.size(); ++k) {
            for (size_t i = 0; i < seg.index[k].size(); ++i) {
                if (seg.recurrent[k][i]) continue;
                const CandidateBlob& blob = table.blobs[seg.index[k][i]];
                const double length = blob.length, width = blob.width;
                if (!(length >= params.streak_length && length / std::max(width, 1.0) >= params.streak_thinness))
                    continue;
                const Link link{static_cast<int>(k), static_cast<int>(i)};
                if (grown.count(link)) continue;
                FlightFeatures f;
                f.points = 1;
                f.span_frames = 1;
                f.length_px = length;
                f.peak_speed = length;
                f.mean_peak = blob.peak;
                f.streak = true;
                add({link}, f);
            }
        }
    }
    return flights;
}

std::vector<FoundFlight> shots_from(std::vector<FoundFlight> flights, const CandidateTable& table,
                                    const FinderParams& params, const std::vector<double>& sounds, bool* hears_io) {
    const double fps = table.fps;
    std::stable_sort(flights.begin(), flights.end(),
                     [](const FoundFlight& a, const FoundFlight& b) { return -a.score < -b.score; });
    // SoundHint's rule: sound can only speak against a flight once some
    // strong flight was heard.
    bool hears = hears_io != nullptr && *hears_io;
    for (const FoundFlight& f : flights)
        if (f.score >= params.strong && heard(start_seconds(f, fps), sounds, params)) hears = true;
    if (hears_io != nullptr) *hears_io = hears;
    std::vector<FoundFlight> kept;
    for (FoundFlight& flight : flights) {
        const double start_s = start_seconds(flight, fps);
        if (flight.score < params.medium) continue;
        if (flight.score < params.strong && hears && !heard(start_s, sounds, params)) continue;
        bool merged = false;
        for (const FoundFlight& other : kept)
            if (std::fabs(start_s - start_seconds(other, fps)) <= params.merge_s) merged = true;
        if (merged) continue;
        flight.heard = heard(start_s, sounds, params);
        kept.push_back(std::move(flight));
    }
    std::stable_sort(kept.begin(), kept.end(),
                     [](const FoundFlight& a, const FoundFlight& b) { return a.frames.front() < b.frames.front(); });
    // A short flight starting within settle_s of an earlier flight's end and
    // near where it went in is the landing's shaking.
    const double diagonal = std::hypot(static_cast<double>(table.width), static_cast<double>(table.height));
    const double reach = params.settle_share * diagonal;
    std::vector<FoundFlight> settled;
    for (FoundFlight& flight : kept) {
        const int start = flight.frames.front();
        const bool is_short = flight.features.length_px <= params.settle_length_share * diagonal;
        bool shaking = false;
        if (is_short) {
            for (const FoundFlight& earlier : settled) {
                const double since = (start - earlier.frames.back()) / fps;
                if (!(0 <= since && since <= params.settle_s)) continue;
                const CandidateBlob& end = table.blobs[earlier.blobs.back()];
                for (size_t b : flight.blobs) {
                    const CandidateBlob& p = table.blobs[b];
                    if (std::hypot(static_cast<double>(p.cx) - end.cx, static_cast<double>(p.cy) - end.cy) <= reach)
                        shaking = true;
                }
            }
        }
        if (!shaking) settled.push_back(std::move(flight));
    }
    return settled;
}

std::vector<FoundFlight> find_flights(const CandidateTable& table, const FinderParams& params,
                                      const std::vector<double>& sounds) {
    return shots_from(all_flights(table, params), table, params, sounds);
}

FinderFlight seeding(const CandidateTable& table, const FoundFlight& flight) {
    FinderFlight out;
    for (size_t i = 0; i < flight.frames.size(); ++i)
        out.points.emplace_back(flight.frames[i], table.candidate(flight.blobs[i]));
    const int seed = std::min(2, static_cast<int>(out.points.size()) - 1);
    out.seed_frame = out.points[seed].first;
    out.seed = seed + 1;
    out.score = py_round_n(flight.score, 3);
    out.heard = flight.heard;
    return out;
}

std::vector<FinderFlight> seedings(const CandidateTable& table, const std::vector<FoundFlight>& flights) {
    std::vector<FinderFlight> out;
    for (const FoundFlight& f : flights) out.push_back(seeding(table, f));
    std::stable_sort(out.begin(), out.end(),
                     [](const FinderFlight& a, const FinderFlight& b) { return a.seed_frame < b.seed_frame; });
    return out;
}

LiveFinder::LiveFinder(FinderParams params, int lag, int window, int every)
    : params_(params), lag_(lag), window_(window), every_(every) {}

void LiveFinder::extend_chains(const CandidateTable& table) {
    // As scene_chains, a row at a time.
    for (size_t r = chains_.size(); r < table.frames.size(); ++r) {
        const CandidateFrame& f = table.frames[r];
        if (in_segment(f)) {
            if (f.scene != chain_scene_) {
                chain_scene_ = f.scene;
                chain_ = cv::Matx33d::eye();
            } else if (f.has_matrix) {
                chain_ = row_matrix(f) * chain_;
            }
            chains_.push_back(chain_);
        } else {
            chains_.push_back(cv::Matx33d::eye());
        }
    }
}

void LiveFinder::update(const CandidateTable& table, const std::vector<double>& sounds) {
    extend_chains(table);
    if (table.frames.empty() || table.frames.size() < rows_seen_ + static_cast<size_t>(every_)) return;
    rows_seen_ = table.frames.size();
    run(table, sounds, table.frames.back().frame - lag_);
}

void LiveFinder::finish(const CandidateTable& table, const std::vector<double>& sounds) {
    extend_chains(table);
    rows_seen_ = table.frames.size();
    run(table, sounds, INT_MAX);
    // hears_ has seen every flight of every window, as the batch's `hears`
    // sees every flight of the clip.
    if (!hears_) return;
    std::vector<FoundFlight> kept;
    for (FoundFlight& flight : committed_) {
        flight.heard = heard(start_seconds(flight, table.fps), sounds, params_);
        if (flight.score < params_.strong && !flight.heard)
            withdrawn_.push_back(flight.frames.front());
        else
            kept.push_back(std::move(flight));
    }
    committed_ = std::move(kept);
}

void LiveFinder::run(const CandidateTable& table, const std::vector<double>& sounds, int decide_through) {
    if (decide_through <= decided_through_) return;
    const size_t end_row = table.frames.size();
    const size_t first_row = end_row > static_cast<size_t>(window_) ? end_row - window_ : 0;
    const std::vector<FoundFlight> kept =
        shots_from(all_flights(table, params_, first_row, end_row, &chains_), table, params_, sounds, &hears_);
    std::vector<FinderFlight> fresh;
    for (const FoundFlight& flight : kept) {
        FinderFlight seeded = seeding(table, flight);
        // Seeding before what was decided last time is too late for the
        // tracker, which has passed that frame.
        if (seeded.seed_frame <= decided_through_ || seeded.seed_frame > decide_through) continue;
        const double start_s = start_seconds(flight, table.fps);
        bool conflict = false;
        for (const FoundFlight& c : committed_)
            if (c.blobs.front() == flight.blobs.front() ||
                std::fabs(start_seconds(c, table.fps) - start_s) <= params_.merge_s)
                conflict = true;
        if (conflict) continue;
        committed_.push_back(flight);
        fresh.push_back(std::move(seeded));
    }
    std::stable_sort(fresh.begin(), fresh.end(),
                     [](const FinderFlight& a, const FinderFlight& b) { return a.seed_frame < b.seed_frame; });
    ready_.insert(ready_.end(), std::make_move_iterator(fresh.begin()), std::make_move_iterator(fresh.end()));
    decided_through_ = decide_through;
}

std::vector<FinderFlight> LiveFinder::take() {
    std::vector<FinderFlight> out;
    out.swap(ready_);
    return out;
}

}  // namespace archerry
