// motion_tracker.py: Observation, Tracklet, TrajectoryAcquirer (L579-L807)
#pragma once

#include <opencv2/core.hpp>

#include <cstdint>
#include <optional>
#include <vector>

#include "detection.hpp"
#include "params.hpp"

namespace archerry {

// cv2.transform on float32 points, as Python warps its point lists: the
// matrix is applied in single precision.
std::vector<cv::Point2f> transform_points(const std::vector<cv::Point2f>& points,
                                          const cv::Mat& matrix);

// motion_tracker.py: Observation (L579)
struct Observation : Candidate {
    int frame = 0;
    Observation(int frame_, const Candidate& cand) : Candidate(cand), frame(frame_) {}
    Observation transformed(const cv::Mat& matrix) const;
};

// motion_tracker.py: Tracklet (L617)
struct Tracklet {
    std::vector<Observation> observations;
    double score = 0.0;
    // Python tells hypotheses apart by object identity (LandingWatch.observe
    // asks which ones survived or were extended). `id` stands for that
    // object; `parent` is the id of the hypothesis this one extends, 0 for
    // one spawned from a single blob. Both survive transformed(), as Python
    // only compares objects after the frame's transform.
    uint64_t id = 0;
    uint64_t parent = 0;
    Point2d velocity() const;
    Tracklet transformed(const cv::Mat& matrix) const;
};

// motion_tracker.py: TrajectoryAcquirer (L639)
class TrajectoryAcquirer {
public:
    explicit TrajectoryAcquirer(int max_hypotheses = 32) : max_hypotheses_(max_hypotheses) {}
    void clear() { hypotheses.clear(); }
    void transform(const cv::Mat& matrix);
    std::optional<std::vector<Observation>> update(const std::vector<Candidate>& candidates,
                                                   int frame, double min_speed,
                                                   cv::Size frame_shape,
                                                   int min_observations = ACQUIRE_CONFIRM_FRAMES);

    std::vector<Tracklet> hypotheses;

    static bool still_occupied(const std::vector<Candidate>& observed, const Observation& last,
                               double moved);
    static std::optional<double> transition(const Tracklet& tracklet, const Candidate& cand,
                                            int frame, double min_speed, double max_speed,
                                            double diag, const std::vector<Candidate>& observed);
    static bool confirmed(const Tracklet& tracklet, double min_speed,
                          int min_observations = ACQUIRE_CONFIRM_FRAMES);

private:
    int max_hypotheses_;
    uint64_t next_id_ = 1;
};

}  // namespace archerry
