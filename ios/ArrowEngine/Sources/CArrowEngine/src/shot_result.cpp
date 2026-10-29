#include "shot_result.hpp"

#include <algorithm>

#include "pyutil.hpp"

namespace archerry {

// motion_tracker.py: ShotResult.__init__ (L1905)
ShotResult::ShotResult(int shot_id_, const Track& track, int end_frame_, cv::Size frame_shape,
                       const std::optional<Point2d>& landing_in, int scene_, const std::string& found_by_)
    : shot_id(shot_id_), scene(scene_), found_by(found_by_) {
    start_frame = track.start_frame;
    last_visible_frame = track.last_frame;
    impact_frame = std::min(end_frame_, last_visible_frame + 1);
    confirmed_frame = end_frame_;
    end_frame = impact_frame;
    // The measured path, in the coordinate system the landing is reported in.
    for (const Point2d& p : track.history) path_px.push_back({py_round_n(p.x, 1), py_round_n(p.y, 1)});
    path_frames = track.frame_history;
    visible_points = static_cast<int>(track.history.size());
    peak_speed = track.peak_speed;
    acquisition = track.acquisition;
    weak_acquisition = track.weak_acquisition;
    const int h = frame_shape.height, w = frame_shape.width;
    float lx, ly;
    if (landing_in) {
        lx = static_cast<float>(landing_in->x);
        ly = static_cast<float>(landing_in->y);
        persistent = true;
    } else {
        // (Python's `persistent and track.stationary_hits` branch cannot be
        // reached from main(): persistent there means a landing was given.)
        const float tip_x = static_cast<float>(track.tip_history.back().x);
        const float tip_y = static_cast<float>(track.tip_history.back().y);
        const Point2d v = track.measured_velocity();
        const float lead = track.last_was_recovery ? 0.0f : 0.5f;
        lx = tip_x + lead * static_cast<float>(v.x);
        ly = tip_y + lead * static_cast<float>(v.y);
        persistent = false;
    }
    landing = {std::clamp(static_cast<double>(lx), 0.0, static_cast<double>(w - 1)),
               std::clamp(static_cast<double>(ly), 0.0, static_cast<double>(h - 1))};
    // Confirmation can happen several camera movements after impact; the
    // report refers to the impact frame.
    double rx = lx, ry = ly;
    if (track.impact_search && track.impact_start_frame && *track.impact_start_frame == impact_frame &&
        track.impact_camera_transform) {
        const cv::Matx33d inv = track.impact_camera_transform->inv();
        const cv::Vec3d p = inv * cv::Vec3d(rx, ry, 1.0);
        rx = p[0];
        ry = p[1];
    }
    report_landing = {std::clamp(rx, 0.0, static_cast<double>(w - 1)),
                      std::clamp(ry, 0.0, static_cast<double>(h - 1))};
}

void ShotResult::apply_affine(const cv::Mat& matrix) {
    const std::vector<cv::Point2f> out = transform_points(
        {{static_cast<float>(landing.x), static_cast<float>(landing.y)}}, matrix);
    landing = {out[0].x, out[0].y};
}

void ShotResult::write(JsonWriter& json, cv::Size frame_shape, double fps) const {
    auto seconds = [&](int frame) { return py_round_n(std::max(0, frame - 1) / fps, 4); };
    const double w = frame_shape.width, h = frame_shape.height;
    json.begin_object();
    json.key("shot").value(shot_id);
    json.key("start_frame").value(start_frame);
    json.key("end_frame").value(end_frame);
    json.key("last_visible_frame").value(last_visible_frame);
    json.key("impact_frame").value(impact_frame);
    json.key("confirmed_frame").value(confirmed_frame);
    json.key("start_seconds").value(seconds(start_frame));
    json.key("end_seconds").value(seconds(end_frame));
    json.key("last_visible_seconds").value(seconds(last_visible_frame));
    json.key("impact_seconds").value(seconds(impact_frame));
    json.key("confirmed_seconds").value(seconds(confirmed_frame));
    const double sx = py_round_n(report_landing.x, 2), sy = py_round_n(report_landing.y, 2);
    json.key("landing_px").begin_array().value(sx).value(sy).end_array();
    json.key("landing_source_px").begin_array().value(sx).value(sy).end_array();
    json.key("landing_working_px").begin_array().value(sx).value(sy).end_array();
    json.key("landing_normalized")
        .begin_array()
        .value(py_round_n(report_landing.x / w, 6))
        .value(py_round_n(report_landing.y / h, 6))
        .end_array();
    json.key("confidence").value(persistent ? "persistent" : "estimated");
    json.key("found_by").value(found_by);
    json.key("weak_acquisition").value(weak_acquisition);
    json.key("visible_points").value(visible_points);
    json.key("peak_speed_px_per_frame").value(py_round_n(peak_speed, 2));
    json.key("acquisition").begin_object();
    if (acquisition) {
        json.key("candidates").value(acquisition->candidates);
        json.key("high_signal").value(acquisition->high_signal);
        json.key("adaptive_threshold").value(acquisition->adaptive_threshold);
        json.key("residual_fraction").value(py_round_n(acquisition->residual_fraction, 5));
        json.key("changed_fraction").value(py_round_n(acquisition->changed_fraction, 5));
        json.key("cluttered").value(acquisition->cluttered);
        json.key("camera_shift_px").value(py_round_n(acquisition->camera_shift_px, 5));
        json.key("observations").value(acquisition->observations);
        if (acquisition->finder_score) json.key("finder_score").value(py_round_n(*acquisition->finder_score, 5));
        if (acquisition->heard) json.key("heard").value(*acquisition->heard);
    }
    json.end_object();
    json.key("path_frames").begin_array();
    for (int f : path_frames) json.value(f);
    json.end_array();
    json.key("path_px").begin_array();
    for (const Point2d& p : path_px) json.begin_array().value(p.x).value(p.y).end_array();
    json.end_array();
    json.key("scene").value(scene);
    json.end_object();
}

}  // namespace archerry
