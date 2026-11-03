// tracker/trajectory_finder.py: arrows found as whole flights over a window
// of frames, in a CandidateTable.
//
// A flight is points on distinct frames, at most max_gap picture frames
// apart, on one straight line in the picture (allowing a slight curve),
// moving steadily along it in one direction, where the step per frame may
// shrink or grow smoothly as s(t) = (a + b t)/(1 + c t). Every hypothesis is
// grown at once; nothing is locked, so a false flight cannot hide a real
// one. Blobs that recur at one place may join a flight but cannot seed one,
// and they count against it. Sound is a hint, as in SoundHint: a strong
// flight always counts, a medium one only when a release was heard near its
// start or the clip never showed that its microphone hears releases.
#pragma once

#include <cstddef>
#include <cstdint>
#include <utility>
#include <vector>

#include "candidates.hpp"

namespace archerry {

// One flight from the trajectory finder, as finder_flights() hands it to
// main(): its points, each frame's blob rebuilt as cached_candidate()
// rebuilds it; the first `seed` points seed a Track at `seed_frame`, the
// rest are fed to it as measurements.
struct FinderFlight {
    std::vector<std::pair<int, Candidate>> points;
    int seed_frame = 0;
    int seed = 0;
    double score = 0.0;  // rounded to 3 decimals, as the finder reports it
    bool heard = false;
};

// trajectory_finder.py: PARAMS
struct FinderParams {
    int max_gap = 2;
    double min_speed = 6.0;
    double max_speed = 700.0;
    double perp_px = 5.0;
    double perp_share = 0.03;
    double step_ratio_min = 0.25;
    double step_ratio_max = 3.0;
    double recur_px = 6.0;
    int recur_frames = 3;
    int recur_window = 45;
    double seed_peak = 40.0;
    double seed_area = 16.0;
    double seed_min_speed = 10.0;
    // At most this many of a frame's seedable blobs seed, the strongest by
    // peak (ties in blob order): seeding's work goes with its cube.
    int seed_max = 40;
    double streak_length = 60.0;
    double streak_thinness = 6.0;
    double strong = 14.0;
    double medium = 4.5;
    double sound_before = 1.2;
    double sound_after = 0.3;
    double merge_s = 0.5;
    double settle_s = 1.0;
    double settle_share = 0.09;
    double settle_length_share = 0.12;
    // A flight does not grow into a frame whose blob count, and the next
    // picture frame's, reach shake_ratio times the median of its own
    // frames' (and at least shake_floor): the backstop shaking after an
    // impact.
    int shake_floor = 50;
    double shake_ratio = 4.0;
};

// trajectory_finder.py: describe()
struct FlightFeatures {
    int points = 0;
    int span_frames = 0;
    double length_px = 0.0;
    double peak_speed = 0.0;
    double perp_rms = 0.0;
    double model_rms = 0.0;
    double mean_peak = 0.0;
    double recurrent_share = 0.0;
    bool streak = false;
};

struct FoundFlight {
    std::vector<int> frames;
    std::vector<size_t> blobs;  // rows of the table's blobs, one per point
    FlightFeatures features;
    double score = 0.0;
    bool heard = false;
    int scene = 0;
};

// trajectory_finder.py: all_flights. Every grown flight, scored, before any
// is chosen. `chains`, if given, holds for each table row the chained camera
// motion from its scene's first picture row (see SceneChains); otherwise it
// is computed here. Only rows in [first_row, end_row) are used.
std::vector<FoundFlight> all_flights(const CandidateTable& table, const FinderParams& params,
                                     size_t first_row = 0, size_t end_row = SIZE_MAX,
                                     const std::vector<cv::Matx33d>* chains = nullptr);

// trajectory_finder.py: shots_from. The flights chosen, in time order.
// `hears`, if given, says a strong flight was heard before (the live
// finder's earlier windows) and is set when one is heard now.
std::vector<FoundFlight> shots_from(std::vector<FoundFlight> flights, const CandidateTable& table,
                                    const FinderParams& params, const std::vector<double>& sounds,
                                    bool* hears = nullptr);

// trajectory_finder.py: find
std::vector<FoundFlight> find_flights(const CandidateTable& table, const FinderParams& params,
                                      const std::vector<double>& sounds);

// motion_tracker.py: finder_flights (L2992). One chosen flight as main()
// seeds it.
FinderFlight seeding(const CandidateTable& table, const FoundFlight& flight);
// The chosen flights in seed-frame order.
std::vector<FinderFlight> seedings(const CandidateTable& table, const std::vector<FoundFlight>& flights);

// The finder while recording. Every `every` frames it runs the batch finder
// over the last `window` rows of the table, positions in each scene's own
// reference as the batch has them, and commits the flights whose seed frame
// is `lag` frames behind the newest row. A committed flight is never
// withdrawn, and one starting within merge_s of a committed flight is not
// committed. Sounds heard so far stand in for the clip's.
class LiveFinder {
public:
    LiveFinder(FinderParams params = {}, int lag = 90, int window = 300, int every = 10);

    // After rows were appended to `table`.
    void update(const CandidateTable& table, const std::vector<double>& sounds);
    // The end of the recording: decide everything left. Then the sound rule
    // is applied as the batch applies it, to the whole recording: once a
    // strong flight was heard anywhere, a medium flight nobody heard is
    // withdrawn, though it was committed before the first heard one.
    void finish(const CandidateTable& table, const std::vector<double>& sounds);
    // The first frames of the flights finish() withdrew.
    const std::vector<int>& withdrawn() const { return withdrawn_; }
    // Flights committed since the last call, in seed-frame order.
    std::vector<FinderFlight> take();
    // Every flight seeding at or before this frame has been committed.
    int decided_through() const { return decided_through_; }
    const std::vector<FoundFlight>& committed() const { return committed_; }

private:
    void extend_chains(const CandidateTable& table);
    void run(const CandidateTable& table, const std::vector<double>& sounds, int decide_through);

    FinderParams params_;
    int lag_, window_, every_;
    int decided_through_ = 0;
    size_t rows_seen_ = 0;
    bool hears_ = false;
    std::vector<cv::Matx33d> chains_;
    int chain_scene_ = -1;
    bool chain_started_ = false;
    cv::Matx33d chain_ = cv::Matx33d::eye();
    std::vector<FoundFlight> committed_;
    std::vector<FinderFlight> ready_;
    std::vector<int> withdrawn_;
};

}  // namespace archerry
