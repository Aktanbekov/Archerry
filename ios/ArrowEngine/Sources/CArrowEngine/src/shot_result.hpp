// motion_tracker.py: ShotResult (L1894)
#pragma once

#include <optional>
#include <string>
#include <vector>

#include "json.hpp"
#include "track.hpp"

namespace archerry {

class ShotResult {
public:
    ShotResult(int shot_id, const Track& track, int end_frame, cv::Size frame_shape,
               const std::optional<Point2d>& landing, int scene,
               const std::string& found_by = "flight");

    // motion_tracker.py: ShotResult.apply_affine (L1966). Keeps the landing
    // on the world while the camera moves; main() asks where recent shots
    // landed (after_landing, already_reported). The report keeps
    // report_landing.
    void apply_affine(const cv::Mat& matrix);

    // motion_tracker.py: ShotResult.as_dict (L1687), at scale 1.
    void write(JsonWriter& json, cv::Size frame_shape, double fps) const;

    int shot_id;
    int start_frame;
    int last_visible_frame;
    int impact_frame;
    int confirmed_frame;
    int end_frame;
    Point2d landing;         // current-frame coordinates (drawing)
    Point2d report_landing;  // impact-frame coordinates (report)
    bool persistent = false;
    int scene;
    int visible_points;
    std::vector<Point2d> path_px;  // rounded to 0.1 px, as reported
    std::vector<int> path_frames;
    double peak_speed;
    bool weak_acquisition;
    std::optional<Acquisition> acquisition;
    // "flight" (the beam's track), "landing" (LandingWatch) or "trajectory"
    // (the trajectory finder).
    std::string found_by;
};

}  // namespace archerry
