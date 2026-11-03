// motion_tracker.py: main() per-frame body (L2803-L3243) and the end-of-file
// handling (L2809-L2818, L3358-L3385), without the player.
//
// The per-frame body is split in three, so that a phone can spread it over
// several cores and keep up with a camera:
//   Engine::prepare  what depends on the frame alone (blur, the stabiliser's
//                    features and pyramid): any thread, many frames at once;
//   MotionStage      what depends on the frame and the one before it (the
//                    duplicate check, camera motion, the aligned difference):
//                    in order, but on no tracking state;
//   Engine::push     the tracking itself, in order.
// Engine::push(gray_frame) runs all three in turn. Split or not, every frame
// gets exactly the same computation.
#pragma once

#include <opencv2/core.hpp>

#include <atomic>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "acquirer.hpp"
#include "candidates.hpp"
#include "landing_watch.hpp"
#include "params.hpp"
#include "shot_result.hpp"
#include "stabiliser.hpp"
#include "track.hpp"
#include "trajectory_finder.hpp"

namespace archerry {

// How flights are found (motion_tracker.py --acquire). `Beam` grows them
// frame by frame (TrajectoryAcquirer, with LandingWatch beside it).
// `Trajectory` takes them from the trajectory finder, which has looked at
// the whole clip's candidates (or, live, at the frames up to a few seconds
// ahead): each flight seeds a Track for the landing search.
enum class Acquire { Beam, Trajectory };

// What an engine does with the frames it is given.
//   Track       tracks them (with Acquire::Trajectory, from flights given by
//               set_flights beforehand): the second pass over an upload;
//   Candidates  only builds the candidate table (tracker/candidates.py), for
//               find_flights: the first pass over an upload;
//   Live        both, in one pass: the live finder commits flights a few
//               seconds behind the newest frame, and frames wait in a delay
//               line until every flight that could seed at them is known.
enum class Pass { Track, Candidates, Live };

struct EngineConfig {
    double fps = 30.0;     // the analysed frame rate (after any stride)
    bool stabilise = true;
    Acquire acquire = Acquire::Beam;
    Pass pass = Pass::Track;
};

// The most blobs the candidate table (Pass::Candidates, Pass::Live) takes,
// at about 80 bytes each. Steady footage gathers about 26 a frame (session1:
// 160k in 3.4 minutes), so this is over an hour of it; a hand-held walk
// through brush (IMG_0066) gathers about 700 a frame and fills it in about
// three minutes. Once full, the table takes nothing more: an upload's first
// pass stops with candidates_full() and find_flights() throws, and a live
// pass finds no new flights for the rest of the recording.
constexpr size_t kCandidateLimit = 4000000;



struct EngineStats {
    int frames = 0;
    int duplicates = 0;
    int skipped = 0;
    // Time spent on frames, wherever it was spent.
    double total_ms = 0.0;
    double stabiliser_ms = 0.0;  // of which camera-motion estimation
    double max_ms = 0.0;         // the slowest frame
    double prepare_ms = 0.0;     // of total: Engine::prepare
    double motion_ms = 0.0;      // of total: MotionStage
    double track_ms = 0.0;       // of total: Engine::push
    double max_track_ms = 0.0;
    double candidates_ms = 0.0;  // of track_ms: the candidate stage
    double finder_ms = 0.0;      // of track_ms: the trajectory finder
    int most_delayed = 0;        // Live: most frames waiting for the finder
};

// One frame, made ready for tracking: the work that depends on this frame
// alone.
struct FrameInput {
    cv::Mat source;  // upright, unblurred: cv2.cvtColor(frame, COLOR_BGR2GRAY)
    cv::Mat gray;    // blurred, as main() blurs every frame before using it
    StabiliserFeatures features;  // empty if not computed yet
    double ms = 0.0;
    double stabiliser_ms = 0.0;
};

// How a frame relates to the last frame analysed before it.
struct FrameMotion {
    enum class Kind { First, Duplicate, Moved };
    Kind kind = Kind::First;
    cv::Mat matrix;     // camera motion from the previous frame; empty if none
    cv::Mat aligned;    // the previous frame, warped onto this one
    cv::Mat pair_diff;  // |aligned - gray|
    double ms = 0.0;
    double stabiliser_ms = 0.0;
};

// What a first pass over a clip measured of each frame's motion (its
// candidate table keeps it), for a second pass over the same frames to
// reuse rather than measure again.
struct RecordedMotion {
    FrameMotion::Kind kind = FrameMotion::Kind::First;
    cv::Mat matrix;  // empty where none was estimated
};
using MotionRecord = std::vector<RecordedMotion>;

// One entry per row of the table, in frame order.
std::shared_ptr<const MotionRecord> record_motion(const CandidateTable& table);

// Gives each frame, in order, its FrameMotion. It keeps only the last frame
// that was not a duplicate (main()'s prev_gray), so it can run ahead of the
// tracker on its own thread.
class MotionStage {
public:
    explicit MotionStage(bool stabilise) : stabilise_(stabilise) {}
    // Features missing from `frame` are computed here, unless replaying.
    FrameMotion next(const FrameInput& frame);
    // Frames never analysed (Engine::skip): only the count moves on.
    void skip(int frames) { frame_ += frames; }
    // From now on, take each frame's kind and camera matrix from a first
    // pass over the same frames instead of measuring them. The stabiliser,
    // the most expensive step, is skipped; the aligned frame and the pair
    // difference are built from the same matrix, so they are the pixels a
    // measuring pass gives. A frame that does not fit the record (one
    // the record calls a duplicate that is not, say) throws.
    void replay(std::shared_ptr<const MotionRecord> record) { replay_ = std::move(record); }

private:
    FrameMotion replayed(const FrameInput& frame);

    bool stabilise_;
    cv::Mat prev_gray_;
    StabiliserFeatures prev_features_;
    std::shared_ptr<const MotionRecord> replay_;
    size_t frame_ = 0;  // frames given to next() or skip()
};

class Engine {
public:
    explicit Engine(const EngineConfig& config);

    // The blur main() applies to every frame of a clip, which it scales to
    // the clip's first frame.
    static int blur_size(const cv::Mat& first_frame);
    // The per-frame work that depends on the frame alone. Thread-safe.
    // `gray_frame` is upright and unblurred; with `features`, the
    // stabiliser's features are computed here rather than in MotionStage.
    static FrameInput prepare(const cv::Mat& gray_frame, int blur, bool features);

    // One upright, unblurred 8-bit gray frame: what cv2.cvtColor(frame,
    // COLOR_BGR2GRAY) gives the Python tracker.
    void push(const cv::Mat& gray_frame);
    // The same, from a frame already prepared and a MotionStage that is
    // given every frame, in order.
    void push(const FrameInput& frame, const FrameMotion& motion);
    // Advance the clock over frames that were never analysed (a live
    // tracker that fell behind). They count like duplicate frames.
    void skip(int frames);
    // End of the clip: a live credible flight becomes an estimated shot.
    void finish();

    // A second pass over the frames a first pass recorded (record_motion):
    // the camera motion is taken from it, not measured again. Set before the
    // first frame.
    void set_recorded_motion(std::shared_ptr<const MotionRecord> record);
    const std::shared_ptr<const MotionRecord>& recorded_motion() const { return recorded_motion_; }

    // With Acquire::Trajectory: the finder's flights, in seed-frame order.
    // add_flight appends one (live, as the finder commits them); every
    // flight seeding at a frame must be given before that frame is pushed.
    void set_flights(std::vector<FinderFlight> flights);
    void add_flight(FinderFlight flight);

    // Pass::Candidates and Pass::Live: the candidate table so far. A
    // Candidates engine may also be given one (CandidateTable::load).
    CandidateTable& candidates() { return table_; }
    const CandidateTable& candidates() const { return table_; }
    // Pass::Candidates, once finished: the trajectory finder over the whole
    // table, as motion_tracker.py's finder_flights runs it. `sounds` are
    // release times in seconds. The flights are kept for flights_json.
    std::vector<FinderFlight> find_flights(const std::vector<double>& sounds);
    // Pass::Live: a release heard, in seconds from the first frame. Any
    // thread.
    void add_sound(double seconds);
    // The candidate table reached its limit (kCandidateLimit, or one set
    // before the first frame). Any thread.
    bool candidates_full() const { return candidates_full_.load(std::memory_order_relaxed); }
    void set_candidate_limit(size_t blobs) { candidate_limit_ = blobs; }
    // The finder's chosen flights (Candidates: find_flights'; Live: those
    // committed): frames, points and scores, as JSON.
    std::string flights_json() const;

    std::string report_json(const std::string& source) const;
    const std::vector<ShotResult>& shots() const { return completed_; }
    const EngineStats& stats() const { return stats_; }
    const EngineConfig& config() const { return config_; }
    cv::Size frame_size() const { return frame_size_; }
    int frame_index() const { return frame_idx_; }
    bool tracking() const { return track_ != nullptr; }

    void set_trace(std::function<void(const std::string&)> trace) { trace_ = std::move(trace); }

private:
    void initialise(const cv::Mat& gray_frame);
    // Engine::push for one frame that is to be tracked now.
    void track_frame(const FrameInput& frame, const FrameMotion& motion);
    void process(const cv::Mat& gray, const FrameMotion& motion);
    // Pass::Live: track the delayed frames up to `through`.
    void release(int through);
    // main()'s after_landing (L3495): a path that begins in the shaking a
    // recent landing left.
    bool after_landing(const std::vector<Point2d>& points, int first_frame) const;
    // A track that ends without a landing (a cut, the next flight, the end
    // of the clip): reported if a finder flight or a credible beam flight,
    // and not shaking after a landing.
    void emit_unlanded(const Track& track, int end_frame, cv::Size shape);
    void seed_flight(const FinderFlight& flight, const cv::Mat& aligned, const Acquisition& acquisition);
    cv::Vec4i valid_bounds_for(const cv::Mat& gray) const;
    void trace_frame(const cv::Mat& matrix, int adaptive, double changed_fraction, bool hard_cut,
                     bool disturbed, const std::vector<Candidate>& raw_candidates,
                     int high_signal_count, bool cluttered, double residual_fraction,
                     const std::optional<Candidate>& best);

    EngineConfig config_;
    bool initialised_ = false;
    bool finished_ = false;
    cv::Size frame_size_;
    Params params_;
    double min_flight_speed_ = 0.0;
    int required_flight_ = 3;
    int border_ = 0;
    cv::Vec4i valid_bounds_;

    // Used by push(gray_frame) only.
    MotionStage motion_;
    std::shared_ptr<const MotionRecord> recorded_motion_;
    int blur_ = 0;

    // The candidate stage and live finder (Pass::Candidates, Pass::Live).
    CandidateTable table_;
    std::unique_ptr<CandidateStage> candidate_stage_;
    std::unique_ptr<LiveFinder> live_finder_;
    std::vector<FoundFlight> found_;
    size_t candidate_limit_ = kCandidateLimit;
    std::atomic<bool> candidates_full_{false};
    mutable std::mutex sounds_mutex_;
    std::vector<double> sounds_;
    int ingested_ = 0;  // frames given to the candidate stage
    struct Delayed {
        int frame = 0;
        int skipped = 0;  // a run of skipped frames, instead of a frame
        FrameMotion::Kind kind = FrameMotion::Kind::First;
        cv::Mat gray;
        cv::Mat matrix;
    };
    std::deque<Delayed> delayed_;
    cv::Mat delayed_previous_;  // the last released non-duplicate frame

    TrajectoryAcquirer acquirer_;
    std::unique_ptr<LandingWatch> landing_watch_;
    int impact_wait_ = 8;
    std::deque<FinderFlight> pending_flights_;
    // (frame, camera matrix) of recent non-duplicate frames, so a finder
    // flight's earlier points can be brought into its seeding frame.
    std::deque<std::pair<int, cv::Mat>> recent_matrices_;  // maxlen 120
    cv::Mat background_;  // CV_32F
    std::unique_ptr<Track> track_;
    std::vector<ShotResult> completed_;
    int scene_ = 0;
    int cooldown_ = 0;
    int duplicates_ = 0;
    int acquisition_ready_frame_ = 0;
    int frame_idx_ = 0;

    EngineStats stats_;
    std::function<void(const std::string&)> trace_;
};

}  // namespace archerry
