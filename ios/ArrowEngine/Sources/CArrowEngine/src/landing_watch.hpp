// motion_tracker.py: LandingWatch (L2014), impact_tolerance (L2203),
// already_reported (L2217)
#pragma once

#include <opencv2/core.hpp>

#include <deque>
#include <functional>
#include <memory>
#include <optional>
#include <vector>

#include "acquirer.hpp"
#include "frame_patch.hpp"
#include "params.hpp"
#include "shot_result.hpp"
#include "track.hpp"

namespace archerry {

// Find arrows by where they land, alongside the flight acquirer.
//
// The acquirer locks a flight only once three blobs of ordinary size line
// up. An arrow passing close to the camera smears into a far larger streak,
// and a clip with repeated frames shows a whole flight in three or four
// images. Such an arrow is still unmistakable once it lands: a shaft appears
// where the path was heading and swings about its embedded tip.
//
// The watch runs a second acquisition beam that also admits large streaks.
// When one of its chains stops, it searches ahead of the chain for a landing,
// with the same wobble and persistence tests a locked track uses. A chain
// becomes a shot only when that landing is confirmed, and the watch never
// starts, stops or steers the main tracker.
class LandingWatch {
public:
    // main()'s after_landing: may veto a chain, given its points and first
    // frame.
    using Blocked = std::function<bool(const std::vector<Point2d>& points, int first_frame)>;
    struct Found {
        std::unique_ptr<Track> track;
        Point2d landing;
    };

    LandingWatch(const Params& params, double min_speed, int impact_wait, bool allow_frame_holds,
                 int max_recoveries);

    // Forget everything: a cut or a seek.
    void clear();
    void transform(const cv::Mat& matrix);
    void remember(int frame_idx, const cv::Mat& gray);
    // Extend the wide beam on an idle frame; search where chains stopped.
    void observe(const std::vector<Candidate>& candidates, int frame_idx, cv::Size frame_shape,
                 const Blocked& blocked);
    // True when any point lies in the window of a running search.
    bool owns(const std::vector<Point2d>& points) const;
    // Advance every landing search by one frame; return the confirmed ones.
    std::vector<Found> step(int frame_idx, const cv::Mat& gray, const cv::Mat& residual,
                            const cv::Mat& pair_diff, int adaptive, bool disturbed);

    TrajectoryAcquirer acquirer;
    std::vector<std::unique_ptr<Track>> searches;

private:
    bool start(const std::vector<Observation>& observations, int frame_idx);
    std::optional<FramePatch> reference(const std::vector<Observation>& observations,
                                        const Track& search) const;

    struct Remembered {
        int frame;
        cv::Mat gray;
        cv::Matx33d to_current;  // from that frame into the current one
    };
    Params params_;
    double min_speed_;
    int impact_wait_;
    bool allow_frame_holds_;
    int max_recoveries_;
    std::deque<Remembered> history_;  // maxlen LANDING_WATCH_HISTORY
};

// How far, in pixels, an impact may shake the target face.
int impact_tolerance(const Params& params);

// True when a reported shot already stands for this arrow.
bool already_reported(const std::vector<ShotResult>& completed, const Track& track,
                      const Point2d& landing, int scene, double fps, const Params& params);

}  // namespace archerry
