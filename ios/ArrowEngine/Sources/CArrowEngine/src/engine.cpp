#include "engine.hpp"

#include <algorithm>
#include <chrono>
#include <climits>
#include <stdexcept>
#include <cmath>

#include <opencv2/imgproc.hpp>

#include "gates.hpp"
#include "landing_watch.hpp"
#include "json.hpp"
#include "port_version.hpp"
#include "pyutil.hpp"

namespace archerry {

namespace {
using Clock = std::chrono::steady_clock;
double elapsed_ms(Clock::time_point since) {
    return std::chrono::duration<double, std::milli>(Clock::now() - since).count();
}

// Fraction of a region above a level, as np.mean(region > level).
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

// main() setup (L2585-L2598): the defaults are scaled to the picture's
// content in the first frame.
double resolution_scale(const cv::Mat& first_frame) {
    const cv::Vec4i content = content_bounds(first_frame);
    return std::hypot(static_cast<double>(content[2] - content[0]),
                      static_cast<double>(content[3] - content[1])) / ref_diag();
}

int scaled_blur(double res) { return std::max(3, py_round_int(Params{}.blur * res) | 1); }
}  // namespace

std::shared_ptr<const MotionRecord> record_motion(const CandidateTable& table) {
    auto record = std::make_shared<MotionRecord>();
    record->reserve(table.frames.size());
    for (const CandidateFrame& row : table.frames) {
        RecordedMotion recorded;
        recorded.kind = row.first       ? FrameMotion::Kind::First
                        : row.duplicate ? FrameMotion::Kind::Duplicate
                                        : FrameMotion::Kind::Moved;
        if (row.has_matrix) recorded.matrix = cv::Mat(2, 3, CV_64F, const_cast<double*>(row.matrix)).clone();
        record->push_back(std::move(recorded));
    }
    return record;
}

// MotionStage::next with the kind and matrix a first pass recorded.
FrameMotion MotionStage::replayed(const FrameInput& frame) {
    if (frame_ > replay_->size()) throw std::runtime_error("more frames than the first pass had");
    const RecordedMotion& recorded = (*replay_)[frame_ - 1];
    FrameMotion motion;
    motion.kind = recorded.kind;
    // The duplicate test is cheap, and shows the frames are the first
    // pass's, frame for frame.
    const bool first = prev_gray_.empty();
    const bool duplicate = !first && is_duplicate_frame(prev_gray_, frame.gray);
    const FrameMotion::Kind seen = first       ? FrameMotion::Kind::First
                                   : duplicate ? FrameMotion::Kind::Duplicate
                                               : FrameMotion::Kind::Moved;
    if (seen != recorded.kind) throw std::runtime_error("the frames differ from the first pass's");
    if (recorded.kind == FrameMotion::Kind::Moved) {
        motion.matrix = recorded.matrix;
        motion.aligned = motion.matrix.empty() ? prev_gray_
                                               : Stabiliser::warp(prev_gray_, motion.matrix, frame.gray.size());
        cv::absdiff(motion.aligned, frame.gray, motion.pair_diff);
    }
    if (recorded.kind != FrameMotion::Kind::Duplicate) prev_gray_ = frame.gray;
    return motion;
}

// motion_tracker.py: main() per-frame (L2836-L2851), the steps that need
// the previous frame: is it a duplicate, how did the camera move, and the
// difference once the previous frame is aligned (L2852-L2873).
FrameMotion MotionStage::next(const FrameInput& frame) {
    const Clock::time_point start = Clock::now();
    frame_ += 1;
    if (replay_) {
        FrameMotion motion = replayed(frame);
        motion.ms = elapsed_ms(start);
        return motion;
    }
    FrameMotion motion;
    if (prev_gray_.empty()) {
        motion.kind = FrameMotion::Kind::First;
        prev_gray_ = frame.gray;
        prev_features_ = frame.features;
        motion.ms = elapsed_ms(start);
        return motion;
    }
    if (is_duplicate_frame(prev_gray_, frame.gray)) {
        motion.kind = FrameMotion::Kind::Duplicate;
        motion.ms = elapsed_ms(start);
        return motion;
    }
    motion.kind = FrameMotion::Kind::Moved;
    const cv::Size shape = frame.gray.size();
    StabiliserFeatures features = frame.features;
    if (stabilise_) {
        const Clock::time_point stabiliser = Clock::now();
        if (prev_features_.empty()) prev_features_ = Stabiliser::features(prev_gray_);
        if (features.empty()) features = Stabiliser::features(frame.gray);
        motion.matrix = Stabiliser::estimate(prev_features_, features, shape);
        motion.stabiliser_ms = elapsed_ms(stabiliser);
    }
    motion.aligned = motion.matrix.empty() ? prev_gray_ : Stabiliser::warp(prev_gray_, motion.matrix, shape);
    cv::absdiff(motion.aligned, frame.gray, motion.pair_diff);
    prev_gray_ = frame.gray;
    prev_features_ = std::move(features);
    motion.ms = elapsed_ms(start);
    return motion;
}

Engine::Engine(const EngineConfig& config) : config_(config), motion_(config.stabilise) {}

int Engine::blur_size(const cv::Mat& first_frame) {
    return std::max(1, scaled_blur(resolution_scale(first_frame)) | 1);
}

// motion_tracker.py: main() per-frame blur (L2834)
FrameInput Engine::prepare(const cv::Mat& gray_frame, int blur, bool features) {
    const Clock::time_point start = Clock::now();
    FrameInput frame;
    frame.source = gray_frame;
    cv::GaussianBlur(gray_frame, frame.gray, cv::Size(blur, blur), 0);
    if (features) {
        const Clock::time_point stabiliser = Clock::now();
        frame.features = Stabiliser::features(frame.gray);
        frame.stabiliser_ms = elapsed_ms(stabiliser);
    }
    frame.ms = elapsed_ms(start);
    return frame;
}

// motion_tracker.py: main() setup (L2585-L2613, L2693)
void Engine::initialise(const cv::Mat& gray_frame) {
    frame_size_ = gray_frame.size();
    const double res = resolution_scale(gray_frame);
    params_ = Params{};
    params_.min_area = std::max(3, static_cast<int>(params_.min_area * res * res));
    params_.max_area = std::max(16, static_cast<int>(params_.max_area * res * res));
    params_.search_px = std::max(10, static_cast<int>(params_.search_px * res));
    params_.blur = scaled_blur(res);
    min_flight_speed_ = std::max(2.0, 15.0 * res * 60.0 / config_.fps);
    required_flight_ = flight_frames_required(config_.fps);
    border_ = std::max(2, static_cast<int>(BORDER_PX * res));
    valid_bounds_ = valid_bounds_for(gray_frame);
    acquisition_ready_frame_ = std::max(5, py_round_int(0.15 * config_.fps));
    // A freshly embedded arrow keeps swinging for up to a second.
    impact_wait_ = std::max(8, py_round_int(1.2 * config_.fps));
    const bool fast = config_.fps >= 45.0;
    landing_watch_ = std::make_unique<LandingWatch>(params_, min_flight_speed_, impact_wait_, fast, fast ? 6 : 1);
    if (config_.pass != Pass::Track) {
        table_ = CandidateTable{};
        candidate_stage_ = std::make_unique<CandidateStage>(table_, params_, border_, valid_bounds_, config_.fps,
                                                            config_.stabilise, frame_size_);
    }
    if (config_.pass == Pass::Live) live_finder_ = std::make_unique<LiveFinder>();
    initialised_ = true;
}

void Engine::set_recorded_motion(std::shared_ptr<const MotionRecord> record) {
    recorded_motion_ = record;
    motion_.replay(std::move(record));
}

void Engine::set_flights(std::vector<FinderFlight> flights) {
    pending_flights_.assign(std::make_move_iterator(flights.begin()), std::make_move_iterator(flights.end()));
}

void Engine::add_flight(FinderFlight flight) { pending_flights_.push_back(std::move(flight)); }

// motion_tracker.py: main()'s after_landing (L3495)
bool Engine::after_landing(const std::vector<Point2d>& points, int first_frame) const {
    const int settle = std::max(1, py_round_int(LANDING_SETTLE_S * config_.fps));
    const double reach = 2.0 * params_.search_px;
    for (const ShotResult& shot : completed_) {
        if (shot.scene != scene_ || !shot.persistent) continue;
        const int since = first_frame - shot.impact_frame;
        if (!(0 <= since && since <= settle)) continue;
        for (const Point2d& p : points)
            if (std::hypot(p.x - shot.landing.x, p.y - shot.landing.y) <= reach) return true;
    }
    return false;
}

void Engine::emit_unlanded(const Track& track, int end_frame, cv::Size shape) {
    // The finder has judged its flights already; the flight-length rule is
    // for the beam's.
    if ((track.from_finder || credible_flight(&track, min_flight_speed_, required_flight_)) &&
        !after_landing(track.history, track.start_frame)) {
        completed_.emplace_back(static_cast<int>(completed_.size()) + 1, track, end_frame, shape, std::nullopt,
                                scene_, track.from_finder ? "trajectory" : "flight");
    }
}

// motion_tracker.py: main(), a finder flight reaching its seed frame (L4108)
void Engine::seed_flight(const FinderFlight& flight, const cv::Mat& aligned, const Acquisition& acquisition) {
    std::vector<Observation> observations;
    for (int i = 0; i < flight.seed && i < static_cast<int>(flight.points.size()); ++i) {
        const auto& [point_frame, cand] = flight.points[i];
        Observation observation(point_frame, cand);
        // The stabiliser's recent matrices bring the point into this frame.
        for (const auto& [matrix_frame, recent] : recent_matrices_)
            if (point_frame < matrix_frame && matrix_frame <= frame_idx_ && !recent.empty())
                observation = observation.transformed(recent);
        observations.push_back(std::move(observation));
    }
    const bool fast = config_.fps >= 45.0;
    track_ = std::make_unique<Track>(Track::from_observations(observations, fast, fast ? 6 : 1));
    track_->from_finder = true;
    for (size_t i = flight.seed; i < flight.points.size(); ++i)
        track_->finder_points.emplace(flight.points[i].first, flight.points[i].second);
    track_->remember_impact_background(aligned, params_);
    track_->acquisition = acquisition;
}

cv::Vec4i Engine::valid_bounds_for(const cv::Mat& gray) const {
    const cv::Vec4i b = content_bounds(gray);
    return {std::min(b[0] + border_, b[2] - 1), std::min(b[1] + border_, b[3] - 1),
            std::max(b[2] - border_, b[0] + border_ + 1), std::max(b[3] - border_, b[1] + border_ + 1)};
}

void Engine::skip(int frames) {
    if (frames <= 0) return;
    motion_.skip(frames);
    if (candidate_stage_) candidate_stage_->skip(ingested_ + 1, frames);
    ingested_ += frames;
    if (config_.pass == Pass::Live) {
        Delayed item;
        item.frame = ingested_;
        item.skipped = frames;
        delayed_.push_back(std::move(item));
        return;
    }
    frame_idx_ += frames;
    stats_.skipped += frames;
}

void Engine::push(const cv::Mat& gray_frame) {
    if (finished_) return;
    if (blur_ == 0) blur_ = blur_size(gray_frame);
    const FrameInput frame = prepare(gray_frame, blur_, false);
    push(frame, motion_.next(frame));
}

void Engine::push(const FrameInput& frame, const FrameMotion& motion) {
    if (finished_) return;
    if (!initialised_) initialise(frame.source);
    if (config_.pass == Pass::Track) {
        track_frame(frame, motion);
        return;
    }
    const Clock::time_point start = Clock::now();
    ingested_ += 1;
    if (!candidates_full()) {
        candidate_stage_->push(ingested_, frame.gray, motion);
        if (table_.blobs.size() > candidate_limit_) candidates_full_.store(true, std::memory_order_relaxed);
    }
    const double candidates_ms = elapsed_ms(start);
    stats_.candidates_ms += candidates_ms;
    if (config_.pass == Pass::Candidates) {
        frame_idx_ = ingested_;
        stats_.frames += 1;
        if (motion.kind == FrameMotion::Kind::Duplicate) {
            duplicates_ += 1;
            stats_.duplicates += 1;
        }
        stats_.total_ms += frame.ms + motion.ms + candidates_ms;
        stats_.prepare_ms += frame.ms;
        stats_.motion_ms += motion.ms;
        stats_.track_ms += candidates_ms;
        stats_.max_track_ms = std::max(stats_.max_track_ms, candidates_ms);
        stats_.stabiliser_ms += frame.stabiliser_ms + motion.stabiliser_ms;
        return;
    }
    // Live: the frame waits, with what it takes to rebuild its motion,
    // until the finder has committed every flight that could seed at it.
    Delayed item;
    item.frame = ingested_;
    item.kind = motion.kind;
    item.gray = frame.gray;
    item.matrix = motion.matrix;
    delayed_.push_back(std::move(item));
    stats_.most_delayed = std::max(stats_.most_delayed, static_cast<int>(delayed_.size()));
    if (candidates_full()) {
        // No more candidates, so no more flights: every frame goes on to the
        // tracker now, with the flights committed before the table filled.
        stats_.prepare_ms += frame.ms;
        stats_.motion_ms += motion.ms;
        stats_.stabiliser_ms += frame.stabiliser_ms + motion.stabiliser_ms;
        stats_.total_ms += frame.ms + motion.ms + candidates_ms;
        stats_.track_ms += candidates_ms;
        release(INT_MAX);
        return;
    }
    const Clock::time_point finder = Clock::now();
    std::vector<double> sounds;
    {
        std::lock_guard<std::mutex> lock(sounds_mutex_);
        sounds = sounds_;
    }
    live_finder_->update(table_, sounds);
    for (FinderFlight& flight : live_finder_->take()) add_flight(std::move(flight));
    const double finder_ms = elapsed_ms(finder);
    stats_.finder_ms += finder_ms;
    // Its share of the time is counted with the frame it arrived with.
    stats_.prepare_ms += frame.ms;
    stats_.motion_ms += motion.ms;
    stats_.stabiliser_ms += frame.stabiliser_ms + motion.stabiliser_ms;
    stats_.total_ms += frame.ms + motion.ms + candidates_ms + finder_ms;
    stats_.track_ms += candidates_ms + finder_ms;
    release(live_finder_->decided_through());
}

void Engine::release(int through) {
    while (!delayed_.empty() && delayed_.front().frame <= through) {
        Delayed item = std::move(delayed_.front());
        delayed_.pop_front();
        if (item.skipped > 0) {
            frame_idx_ += item.skipped;
            stats_.skipped += item.skipped;
            continue;
        }
        // What MotionStage gave this frame, rebuilt from the frame before.
        FrameInput frame;
        frame.gray = item.gray;
        FrameMotion motion;
        motion.kind = item.kind;
        motion.matrix = item.matrix;
        if (item.kind == FrameMotion::Kind::Moved) {
            motion.aligned = motion.matrix.empty() ? delayed_previous_
                                                   : Stabiliser::warp(delayed_previous_, motion.matrix, item.gray.size());
            cv::absdiff(motion.aligned, item.gray, motion.pair_diff);
        }
        if (item.kind != FrameMotion::Kind::Duplicate) delayed_previous_ = item.gray;
        track_frame(frame, motion);
    }
}

void Engine::track_frame(const FrameInput& frame, const FrameMotion& motion) {
    const Clock::time_point start = Clock::now();
    frame_idx_ += 1;
    stats_.frames += 1;

    switch (motion.kind) {
    case FrameMotion::Kind::First:
        frame.gray.convertTo(background_, CV_32F);
        landing_watch_->remember(frame_idx_, frame.gray);
        if (trace_) {
            JsonWriter j;
            j.begin_object().key("frame").value(frame_idx_).key("first").value(true).end_object();
            trace_(j.str());
        }
        break;
    case FrameMotion::Kind::Duplicate:
        // Advance the clock, not the tracker: nothing in this image is new.
        duplicates_ += 1;
        stats_.duplicates += 1;
        if (trace_) {
            JsonWriter j;
            j.begin_object().key("frame").value(frame_idx_).key("dup").value(true).end_object();
            trace_(j.str());
        }
        break;
    case FrameMotion::Kind::Moved:
        process(frame.gray, motion);
        break;
    }
    const double track_ms = elapsed_ms(start);
    // Live, a delayed frame's preparation was counted when it arrived.
    const double ms = frame.ms + motion.ms + track_ms;
    stats_.total_ms += ms;
    stats_.max_ms = std::max(stats_.max_ms, ms);
    stats_.prepare_ms += frame.ms;
    stats_.motion_ms += motion.ms;
    stats_.track_ms += track_ms;
    stats_.max_track_ms = std::max(stats_.max_track_ms, track_ms);
    stats_.stabiliser_ms += frame.stabiliser_ms + motion.stabiliser_ms;
}

std::vector<FinderFlight> Engine::find_flights(const std::vector<double>& sounds) {
    if (candidates_full()) throw std::runtime_error("the candidate table is full");
    found_ = archerry::find_flights(table_, FinderParams{}, sounds);
    return seedings(table_, found_);
}

void Engine::add_sound(double seconds) {
    std::lock_guard<std::mutex> lock(sounds_mutex_);
    sounds_.push_back(seconds);
}

std::string Engine::flights_json() const {
    const std::vector<FoundFlight>& flights = live_finder_ ? live_finder_->committed() : found_;
    JsonWriter j;
    j.begin_object();
    j.key("fps").value(py_round_n(table_.fps, 6));
    j.key("flights").begin_array();
    for (const FoundFlight& f : flights) {
        j.begin_object();
        j.key("frames").begin_array();
        for (int frame : f.frames) j.value(frame);
        j.end_array();
        j.key("points").begin_array();
        for (size_t b : f.blobs)
            j.begin_array().value(static_cast<double>(table_.blobs[b].cx)).value(static_cast<double>(table_.blobs[b].cy)).end_array();
        j.end_array();
        j.key("score").value(py_round_n(f.score, 3));
        j.key("heard").value(f.heard);
        j.key("scene").value(f.scene);
        j.end_object();
    }
    j.end_array();
    j.end_object();
    return j.str();
}

// motion_tracker.py: main() non-duplicate frame (L3672-L4290)
void Engine::process(const cv::Mat& gray, const FrameMotion& motion) {
    const cv::Size shape = gray.size();
    const cv::Mat& matrix = motion.matrix;
    const cv::Mat& aligned = motion.aligned;
    const cv::Mat& pair_diff = motion.pair_diff;
    recent_matrices_.emplace_back(frame_idx_, matrix);
    while (recent_matrices_.size() > 120) recent_matrices_.pop_front();
    if (!matrix.empty()) {
        background_ = Stabiliser::warp(background_, matrix, shape);
        acquirer_.transform(matrix);
        landing_watch_->transform(matrix);
        if (track_) track_->apply_affine(matrix);
        // Recent landings follow the world: after_landing and
        // already_reported ask where they are now. The report keeps the
        // coordinates fixed at confirmation.
        for (ShotResult& shot : completed_)
            if (shot.scene == scene_) shot.apply_affine(matrix);
    }

    cv::Mat bg_u8(shape, CV_8U);
    for (int y = 0; y < shape.height; ++y) {
        const float* b = background_.ptr<float>(y);
        uint8_t* o = bg_u8.ptr<uint8_t>(y);
        for (int x = 0; x < shape.width; ++x) o[x] = trunc_u8(b[x]);
    }
    cv::Mat full_residual;
    cv::absdiff(bg_u8, gray, full_residual);
    // Python unpacks these before a hard cut can recompute valid_bounds, and
    // keeps using the unpacked values for the rest of the frame.
    const cv::Vec4i frame_bounds = valid_bounds_;
    const int vx0 = frame_bounds[0], vy0 = frame_bounds[1], vx1 = frame_bounds[2], vy1 = frame_bounds[3];
    cv::Mat residual = cv::Mat::zeros(shape, CV_8U);
    if (vx1 > vx0 && vy1 > vy0) {
        const cv::Rect valid(vx0, vy0, vx1 - vx0, vy1 - vy0);
        full_residual(valid).copyTo(residual(valid));
    }

    const int adaptive = adaptive_diff_threshold(residual, valid_bounds_, params_.thresh);
    const int disturbance_level = std::max(22, adaptive);
    const double changed_fraction = fraction_above(pair_diff, valid_bounds_, disturbance_level);
    const bool alignment_failed = config_.stabilise && matrix.empty();
    const bool hard_cut = changed_fraction > 0.18 || (alignment_failed && changed_fraction > 0.055);
    const bool disturbed = changed_fraction > 0.025 || hard_cut;

    if (hard_cut) {
        // A trajectory cannot cross a shot cut or an unmodelled camera jump.
        // A finder flight was judged whole within its own scene; the cut
        // only ends its landing wait.
        if (track_ && track_->from_finder && !after_landing(track_->history, track_->start_frame))
            completed_.emplace_back(static_cast<int>(completed_.size()) + 1, *track_, frame_idx_, shape,
                                    std::nullopt, scene_, "trajectory");
        track_.reset();
        acquirer_.clear();
        landing_watch_->clear();
        gray.convertTo(background_, CV_32F);
        valid_bounds_ = valid_bounds_for(gray);
        scene_ += 1;
        acquisition_ready_frame_ = frame_idx_ + std::max(5, py_round_int(0.15 * config_.fps));
    }

    std::optional<Point2d> pred;
    Point2d fitted_velocity{0.0, 0.0};
    if (track_) {
        // Advance Kalman covariance/coasting, but search around the
        // independently fitted ballistic path.
        track_->predict();
        const Prediction p = track_->trajectory_prediction(frame_idx_);
        pred = p.pred;
        fitted_velocity = p.velocity;
    }
    std::optional<Box> search_roi;
    if (pred) {
        const double px = pred->x, py = pred->y;
        const double lx = track_->last_measurement.x, ly = track_->last_measurement.y;
        const double fitted_speed = std::hypot(fitted_velocity.x, fitted_velocity.y);
        const int r = std::max(static_cast<int>(0.38 * params_.search_px),
                               static_cast<int>(0.68 * fitted_speed * (track_->misses + 1) + 6));
        const int x0 = static_cast<int>(std::max(0.0, std::min(px, lx) - r));
        const int y0 = static_cast<int>(std::max(0.0, std::min(py, ly) - r));
        const int x1 = static_cast<int>(std::min(static_cast<double>(shape.width), std::max(px, lx) + r));
        const int y1 = static_cast<int>(std::min(static_cast<double>(shape.height), std::max(py, ly) + r));
        std::optional<Box> dynamic_roi;
        if (x1 > x0 && y1 > y0) dynamic_roi = Box{x0, y0, x1 - x0, y1 - y0};
        search_roi = intersect_rois(std::nullopt, dynamic_roi);
    }

    std::vector<Candidate> candidates;
    // LandingWatch's wide beam also takes streaks too large for the flight
    // acquirer; while a track is alive the two lists are one.
    std::vector<Candidate> wide_candidates;
    if (!disturbed) {
        DetectParams detect = detect_params(params_);
        detect.thresh = adaptive;
        if (track_) {
            // After a multi-frame lock, look for the faint shaft only inside
            // its predicted corridor.
            detect.thresh = std::max(8, py_round_int(0.62 * adaptive));
            detect.min_area = std::max(2, static_cast<int>(params_.min_area * TRACK_AREA_RELAX));
            detect.min_aspect = std::min(params_.min_aspect, TRACK_ASPECT_RELAX);
        }
        if (!track_) {
            DetectParams wide = detect;
            wide.max_area = LANDING_WATCH_AREA_FACTOR * detect.max_area;
            wide_candidates = find_candidates(residual, wide, search_roi);
        } else {
            wide_candidates = find_candidates(residual, detect, search_roi);
        }
        const double motion_level = std::max(10.0, 0.65 * adaptive);
        for (Candidate& candidate : wide_candidates) {
            const int bx = candidate.box.x, by = candidate.box.y, bw = candidate.box.w, bh = candidate.box.h;
            const int x0 = std::max(0, bx), y0 = std::max(0, by);
            const int x1 = std::min(pair_diff.cols, bx + bw), y1 = std::min(pair_diff.rows, by + bh);
            if (x1 <= x0 || y1 <= y0) continue;
            const cv::Rect patch(x0, y0, x1 - x0, y1 - y0);
            candidate.motion_strength = patch_percentile(pair_diff, patch, 85);
            uint64_t above = 0;
            for (int y = y0; y < y1; ++y) {
                const uint8_t* row = pair_diff.ptr<uint8_t>(y);
                for (int x = x0; x < x1; ++x)
                    if (row[x] > motion_level) ++above;
            }
            candidate.motion_fraction = static_cast<double>(above) / patch.area();
        }
        if (!track_) {
            // The flight acquirer sees exactly the list it always did.
            for (const Candidate& c : wide_candidates)
                if (c.area <= detect.max_area) candidates.push_back(c);
        } else {
            candidates = wide_candidates;
            const int pair_threshold = adaptive_diff_threshold(pair_diff, valid_bounds_, params_.thresh);
            const std::vector<Candidate> flight =
                find_flight_candidates(residual, pair_diff, params_, search_roi, pair_threshold);
            candidates.insert(candidates.end(), flight.begin(), flight.end());
        }
    }

    const std::vector<Candidate> raw_candidates = candidates;
    // How much of the picture is moving that is not an arrow.
    int high_signal_count = 0;
    for (const Candidate& c : raw_candidates)
        if (c.strength >= std::max(20.0, 1.50 * std::max(c.threshold, 1))) ++high_signal_count;
    const double residual_fraction = fraction_above(residual, frame_bounds, std::max(22, adaptive));
    const bool cluttered =
        high_signal_count > ACQUIRE_CLUTTER_CANDIDATES || residual_fraction > ACQUIRE_CLUTTER_RESIDUAL;
    // Reported, not acted on.
    const double camera_shift =
        matrix.empty() ? 0.0 : std::hypot(matrix.at<double>(0, 2), matrix.at<double>(1, 2));
    const std::vector<Candidate> ranked = rank_candidates(candidates, track_.get(), params_, pred);
    std::optional<Candidate> best;
    if (!track_ && !ranked.empty()) best = ranked.front();
    auto acquisition = [&](int observations) {
        Acquisition a;
        a.candidates = static_cast<int>(raw_candidates.size());
        a.high_signal = high_signal_count;
        a.adaptive_threshold = adaptive;
        a.residual_fraction = residual_fraction;
        a.changed_fraction = changed_fraction;
        a.cluttered = cluttered;
        a.camera_shift_px = py_round_n(camera_shift, 3);
        a.observations = observations;
        return a;
    };
    if (track_) {
        landing_watch_->acquirer.clear();
        // A finder flight supplies its own points and nothing else: the
        // finder already followed the flight as far as it goes.
        best.reset();
        if (track_->from_finder) {
            const auto point = track_->finder_points.find(frame_idx_);
            if (point != track_->finder_points.end()) best = point->second;
        } else {
            // Validate candidates in ranked order.
            for (const Candidate& candidate : ranked) {
                if (candidate_continues_flight(*track_, candidate, frame_idx_)) {
                    best = candidate;
                    break;
                }
            }
        }
        if (best) {
            track_->impact_search = false;
            track_->impact_start_frame.reset();
            track_->impact_residuals.clear();
            track_->correct(*best, frame_idx_);
            track_->remember_impact_background(aligned, params_);
        } else {
            // Collection begins on the first miss, but every later frame is
            // still checked against the fitted trajectory.
            track_->begin_impact_search(frame_idx_);
            track_->coast();
            auto [impact_diff, impact_threshold] =
                track_->impact_difference(gray, residual, adaptive, impact_tolerance(params_));
            if (!disturbed) track_->add_impact_residual(impact_diff);
            std::optional<Point2d> landing;
            if (!disturbed)
                landing = track_->observe_impact_wobble(pair_diff, impact_diff, impact_threshold, params_,
                                                        frame_idx_, &gray);
            if (!landing && track_->misses >= 5 && !disturbed) {
                landing = track_->stable_landing(
                    track_->persistent_impact(impact_threshold, params_, shape), frame_idx_, params_);
            }
            const bool expired = frame_idx_ - track_->last_frame >= impact_wait_;
            if (landing || expired) {
                if ((track_->from_finder ||
                     credible_flight(track_.get(), min_flight_speed_, required_flight_, landing.has_value())) &&
                    !after_landing(track_->history, track_->start_frame)) {
                    completed_.emplace_back(static_cast<int>(completed_.size()) + 1, *track_, frame_idx_,
                                            shape, landing, scene_,
                                            track_->from_finder ? "trajectory" : "flight");
                }
                track_.reset();
                acquirer_.clear();
                gray.convertTo(background_, CV_32F);
                cooldown_ = std::max(5, py_round_int(0.25 * config_.fps));
            }
        }
    } else if (!disturbed) {
        if (frame_idx_ < acquisition_ready_frame_) {
            acquirer_.clear();
            landing_watch_->acquirer.clear();
        } else if (cooldown_ > 0) {
            cooldown_ -= 1;
            acquirer_.clear();
            landing_watch_->acquirer.clear();
        } else if (config_.acquire == Acquire::Beam) {
            auto observations = acquirer_.update(
                candidates, frame_idx_, min_flight_speed_, shape,
                cluttered ? ACQUIRE_CLUTTER_CONFIRM_FRAMES : ACQUIRE_CONFIRM_FRAMES);
            // The wide beam watches the same frames. A chain the acquirer
            // has just locked is the main tracker's to follow.
            if (!observations) {
                landing_watch_->observe(wide_candidates, frame_idx_, shape,
                                        [this](const std::vector<Point2d>& points, int first_frame) {
                                            return after_landing(points, first_frame);
                                        });
            } else {
                landing_watch_->acquirer.clear();
                std::vector<Point2d> points;
                for (const Observation& o : *observations) points.push_back({o.cx, o.cy});
                if (after_landing(points, observations->front().frame)) observations.reset();
            }
            if (observations) {
                const bool fast = config_.fps >= 45.0;
                track_ = std::make_unique<Track>(
                    Track::from_observations(*observations, fast, fast ? 6 : 1));
                track_->remember_impact_background(aligned, params_);
                track_->acquisition = acquisition(static_cast<int>(observations->size()));
            }
        }
    }

    // A finder flight reaching its seed frame (L4108). One seeded on a
    // frame that was a cut is lost.
    while (!pending_flights_.empty() && pending_flights_.front().seed_frame < frame_idx_)
        pending_flights_.pop_front();
    if (!pending_flights_.empty() && !hard_cut && pending_flights_.front().seed_frame == frame_idx_) {
        const FinderFlight flight = std::move(pending_flights_.front());
        pending_flights_.pop_front();
        if (track_) {
            // A new flight ends the last one's wait for its landing: one
            // track can no longer hide the next.
            emit_unlanded(*track_, frame_idx_, shape);
            gray.convertTo(background_, CV_32F);
        }
        Acquisition a = acquisition(static_cast<int>(flight.points.size()));
        a.finder_score = flight.score;
        a.heard = flight.heard;
        seed_flight(flight, aligned, a);
    }

    for (LandingWatch::Found& found :
         landing_watch_->step(frame_idx_, gray, residual, pair_diff, adaptive, disturbed)) {
        if (!credible_flight(found.track.get(), min_flight_speed_, required_flight_, true)) continue;
        if (already_reported(completed_, *found.track, found.landing, scene_, config_.fps, params_)) continue;
        completed_.emplace_back(static_cast<int>(completed_.size()) + 1, *found.track, frame_idx_, shape,
                                found.landing, scene_, "landing");
        if (!track_) {
            acquirer_.clear();
            landing_watch_->acquirer.clear();
            gray.convertTo(background_, CV_32F);
            cooldown_ = std::max(5, py_round_int(0.25 * config_.fps));
        }
    }

    if (!track_ && !hard_cut) {
        bool forming_track = false;
        for (const Tracklet& h : acquirer_.hypotheses)
            if (h.observations.size() >= 2) forming_track = true;
        if (forming_track) {
            cv::Mat stable = cv::Mat::zeros(shape, CV_8U);
            if (vx1 > vx0 && vy1 > vy0) {
                const cv::Rect valid(vx0, vy0, vx1 - vx0, vy1 - vy0);
                cv::Mat region = residual(valid) < adaptive;  // 0 / 255
                region.copyTo(stable(valid));
            }
            cv::accumulateWeighted(gray, background_, 0.08, stable);
        } else {
            // Refresh all pixels while idle so repeated affine warps cannot
            // accumulate a ghost background.
            cv::accumulateWeighted(gray, background_, 0.25);
        }
    }

    if (trace_)
        trace_frame(matrix, adaptive, changed_fraction, hard_cut, disturbed, raw_candidates,
                    high_signal_count, cluttered, residual_fraction, best);
    landing_watch_->remember(frame_idx_, gray);
}

void Engine::trace_frame(const cv::Mat& matrix, int adaptive, double changed_fraction, bool hard_cut,
                         bool disturbed, const std::vector<Candidate>& raw_candidates,
                         int high_signal_count, bool cluttered, double residual_fraction,
                         const std::optional<Candidate>& best) {
    JsonWriter j;
    j.begin_object();
    j.key("frame").value(frame_idx_);
    j.key("matrix");
    if (matrix.empty()) {
        j.null();
    } else {
        j.begin_array();
        for (int r = 0; r < 2; ++r)
            for (int c = 0; c < 3; ++c) j.value(py_round_n(matrix.at<double>(r, c), 5));
        j.end_array();
    }
    j.key("adaptive").value(adaptive);
    j.key("changed").value(py_round_n(changed_fraction, 6));
    j.key("cut").value(hard_cut);
    j.key("disturbed").value(disturbed);
    j.key("candidates").value(static_cast<int>(raw_candidates.size()));
    j.key("high").value(high_signal_count);
    j.key("cluttered").value(cluttered);
    j.key("residual").value(py_round_n(residual_fraction, 6));
    std::vector<const Candidate*> strongest;
    for (const Candidate& c : raw_candidates) strongest.push_back(&c);
    std::stable_sort(strongest.begin(), strongest.end(), [](const Candidate* a, const Candidate* b) {
        if (a->strength != b->strength) return a->strength > b->strength;
        if (a->cx != b->cx) return a->cx < b->cx;
        return a->cy < b->cy;
    });
    if (strongest.size() > 6) strongest.resize(6);
    j.key("top").begin_array();
    for (const Candidate* c : strongest)
        j.begin_array()
            .value(py_round_n(c->cx, 2))
            .value(py_round_n(c->cy, 2))
            .value(py_round_n(c->area, 1))
            .value(py_round_n(c->strength, 2))
            .end_array();
    j.end_array();
    j.key("best");
    if (best)
        j.begin_array().value(py_round_n(best->cx, 2)).value(py_round_n(best->cy, 2)).end_array();
    else
        j.null();
    j.key("track");
    if (track_) {
        const Track& t = *track_;
        j.begin_object();
        j.key("misses").value(t.misses);
        j.key("last").begin_array().value(py_round_n(t.last_measurement.x, 3)).value(py_round_n(t.last_measurement.y, 3)).end_array();
        j.key("last_frame").value(t.last_frame);
        j.key("n").value(static_cast<int>(t.history.size()));
        j.key("peak").value(py_round_n(t.peak_speed, 3));
        j.key("impact").value(t.impact_search);
        j.key("wobble").value(static_cast<int>(t.impact_wobble_observations.size()));
        j.key("hits").value(static_cast<int>(t.landing_hits.size()));
        j.key("weak").value(t.weak_acquisition);
        j.end_object();
    } else {
        j.null();
    }
    j.key("beam").value(static_cast<int>(acquirer_.hypotheses.size()));
    j.key("landing_searches").value(static_cast<int>(landing_watch_->searches.size()));
    j.key("shots").value(static_cast<int>(completed_.size()));
    j.key("scene").value(scene_);
    j.end_object();
    trace_(j.str());
}

// motion_tracker.py: end of file (L3613-L3640)
void Engine::finish() {
    if (finished_) return;
    if (live_finder_) {
        if (!candidates_full()) {
            std::vector<double> sounds;
            {
                std::lock_guard<std::mutex> lock(sounds_mutex_);
                sounds = sounds_;
            }
            live_finder_->finish(table_, sounds);
            for (FinderFlight& flight : live_finder_->take()) add_flight(std::move(flight));
        }
        release(INT_MAX);
    }
    finished_ = true;
    if (track_) emit_unlanded(*track_, frame_idx_, frame_size_);
    track_.reset();
    if (live_finder_ && !live_finder_->withdrawn().empty()) {
        // The shots of flights the whole recording's sound ruled out, as an
        // upload's finder would never have chosen them; the rest are
        // numbered again from 1.
        const std::vector<int>& withdrawn = live_finder_->withdrawn();
        std::vector<ShotResult> kept;
        for (ShotResult& shot : completed_) {
            if (shot.found_by == "trajectory" &&
                std::find(withdrawn.begin(), withdrawn.end(), shot.start_frame) != withdrawn.end())
                continue;
            shot.shot_id = static_cast<int>(kept.size()) + 1;
            kept.push_back(std::move(shot));
        }
        completed_ = std::move(kept);
    }
}

// motion_tracker.py: the --report summary (L3371)
std::string Engine::report_json(const std::string& source) const {
    JsonWriter j;
    j.begin_object();
    j.key("source").value(source);
    j.key("fps").value(py_round_n(config_.fps, 6));
    j.key("source_size").begin_array().value(frame_size_.width).value(frame_size_.height).end_array();
    j.key("working_size").begin_array().value(frame_size_.width).value(frame_size_.height).end_array();
    j.key("scale").value(1.0);
    j.key("acquire").value(config_.acquire == Acquire::Trajectory ? "trajectory" : "beam");
    j.key("frames_read").value(frame_idx_);
    j.key("duplicate_frames").value(duplicates_);
    j.key("skipped_frames").value(stats_.skipped);
    j.key("scenes").value(scene_ + 1);
    j.key("engine").value("arrow-engine");
    j.key("port_of").value(kPortOfPython);
    j.key("shots").begin_array();
    for (const ShotResult& shot : completed_) shot.write(j, frame_size_, config_.fps);
    j.end_array();
    j.end_object();
    return j.str();
}

}  // namespace archerry
