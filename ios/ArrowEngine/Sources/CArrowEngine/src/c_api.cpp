#include "arrow_engine.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include <opencv2/core.hpp>
#include <opencv2/core/utility.hpp>

#include "engine.hpp"
#include "frame_convert.hpp"
#include "pipeline.hpp"
#include "port_version.hpp"
#include "selftest.hpp"

struct AEEngine {
    archerry::Engine engine;
    AEConfig config;
    cv::Mat lut;   // video range -> full range, or empty
    cv::Mat last;  // the last frame pushed, upright
    std::vector<archerry::FinderFlight> flights;  // ae_find_flights

    AEEngine(const archerry::EngineConfig& c, const AEConfig& raw) : engine(c), config(raw) {}
};

struct AEPipeline {
    AEEngine engine;
    std::unique_ptr<archerry::Pipeline> pipeline;
    void (*callback)(AEEngine *, int, void *) = nullptr;
    void *context = nullptr;

    AEPipeline(const archerry::EngineConfig& c, const AEConfig& raw) : engine(c, raw) {}
};

namespace {
bool valid(const AEConfig *config) {
    return config != nullptr && config->fps > 0.0 && config->rotation % 90 == 0 && config->acquire >= 0 &&
           config->acquire <= 1 && config->pass >= 0 && config->pass <= 2 && (config->acquire == 1 || config->pass == 0);
}

archerry::EngineConfig engine_config(const AEConfig *config) {
    archerry::EngineConfig c;
    c.fps = config->fps;
    c.stabilise = config->stabilise != 0;
    c.acquire = config->acquire == 1 ? archerry::Acquire::Trajectory : archerry::Acquire::Beam;
    c.pass = config->pass == 1 ? archerry::Pass::Candidates
             : config->pass == 2 ? archerry::Pass::Live
                                 : archerry::Pass::Track;
    return c;
}
}  // namespace

extern "C" {

AEEngine *ae_create(const AEConfig *config) {
    if (!valid(config)) return nullptr;
    auto *engine = new AEEngine(engine_config(config), *config);
    if (config->video_range) engine->lut = archerry::video_range_lut();
    return engine;
}

void ae_destroy(AEEngine *engine) { delete engine; }

int ae_push(AEEngine *engine, const uint8_t *luma, int width, int height, size_t bytes_per_row) {
    if (engine == nullptr || luma == nullptr || width <= 0 || height <= 0) return -1;
    try {
        // The conversion copies the frame, so the caller's buffer is free
        // when this returns.
        engine->last = archerry::upright_gray(luma, bytes_per_row, nullptr, 0, width, height,
                                              engine->config.rotation, engine->lut);
        engine->engine.push(engine->last);
        return static_cast<int>(engine->engine.shots().size());
    } catch (const std::exception &) {
        return -1;
    }
}

int ae_push_ycbcr(AEEngine *engine, const uint8_t *luma, size_t luma_bytes_per_row,
                  const uint8_t *chroma, size_t chroma_bytes_per_row, int width, int height) {
    if (engine == nullptr || luma == nullptr || chroma == nullptr || width <= 0 || height <= 0) return -1;
    if (!engine->config.video_range) return -1;
    try {
        engine->last = archerry::upright_gray(luma, luma_bytes_per_row, chroma, chroma_bytes_per_row, width,
                                              height, engine->config.rotation, engine->lut);
        engine->engine.push(engine->last);
        return static_cast<int>(engine->engine.shots().size());
    } catch (const std::exception &) {
        return -1;
    }
}

void ae_skip(AEEngine *engine, int frames) {
    if (engine) engine->engine.skip(frames);
}

int ae_finish(AEEngine *engine) {
    if (engine == nullptr) return -1;
    engine->engine.finish();
    return static_cast<int>(engine->engine.shots().size());
}

int ae_shot_count(const AEEngine *engine) {
    return engine ? static_cast<int>(engine->engine.shots().size()) : 0;
}

int ae_shot(const AEEngine *engine, int index, AEShot *out) {
    if (engine == nullptr || out == nullptr) return -1;
    const auto &shots = engine->engine.shots();
    if (index < 0 || index >= static_cast<int>(shots.size())) return -1;
    const archerry::ShotResult &s = shots[index];
    out->shot = s.shot_id;
    out->start_frame = s.start_frame;
    out->last_visible_frame = s.last_visible_frame;
    out->impact_frame = s.impact_frame;
    out->confirmed_frame = s.confirmed_frame;
    out->landing_x = s.report_landing.x;
    out->landing_y = s.report_landing.y;
    out->persistent = s.persistent ? 1 : 0;
    out->weak_acquisition = s.weak_acquisition ? 1 : 0;
    out->visible_points = s.visible_points;
    out->path_count = static_cast<int>(s.path_px.size());
    out->peak_speed = s.peak_speed;
    out->scene = s.scene;
    return 0;
}

int ae_shot_path(const AEEngine *engine, int index, int *frames, double *xy, int capacity) {
    if (engine == nullptr) return 0;
    const auto &shots = engine->engine.shots();
    if (index < 0 || index >= static_cast<int>(shots.size())) return 0;
    const archerry::ShotResult &s = shots[index];
    const int n = std::min(capacity, static_cast<int>(s.path_px.size()));
    for (int i = 0; i < n; ++i) {
        if (frames) frames[i] = s.path_frames[i];
        if (xy) {
            xy[2 * i] = s.path_px[i].x;
            xy[2 * i + 1] = s.path_px[i].y;
        }
    }
    return n;
}

size_t ae_report_json(const AEEngine *engine, const char *source, char *buffer, size_t capacity) {
    if (engine == nullptr) return 0;
    const std::string json = engine->engine.report_json(source ? source : "");
    if (buffer && capacity > 0) {
        const size_t n = std::min(capacity - 1, json.size());
        std::memcpy(buffer, json.data(), n);
        buffer[n] = '\0';
    }
    return json.size();
}

void ae_stats(const AEEngine *engine, AEStats *out) {
    if (engine == nullptr || out == nullptr) return;
    const archerry::EngineStats &s = engine->engine.stats();
    out->frames = s.frames;
    out->duplicates = s.duplicates;
    out->skipped = s.skipped;
    out->total_ms = s.total_ms;
    out->stabiliser_ms = s.stabiliser_ms;
    out->max_ms = s.max_ms;
    out->prepare_ms = s.prepare_ms;
    out->motion_ms = s.motion_ms;
    out->track_ms = s.track_ms;
    out->max_track_ms = s.max_track_ms;
    out->width = engine->engine.frame_size().width;
    out->height = engine->engine.frame_size().height;
    out->candidates_ms = s.candidates_ms;
    out->finder_ms = s.finder_ms;
    out->most_delayed = s.most_delayed;
    out->candidates_full = engine->engine.candidates_full() ? 1 : 0;
}

int ae_find_flights(AEEngine *engine, const double *sounds, int count) {
    if (engine == nullptr || engine->config.pass != 1) return -1;
    if (engine->engine.candidates_full()) return -2;
    try {
        std::vector<double> heard;
        if (sounds != nullptr) heard.assign(sounds, sounds + std::max(0, count));
        engine->flights = engine->engine.find_flights(heard);
        return static_cast<int>(engine->flights.size());
    } catch (const std::exception &) {
        return -1;
    }
}

int ae_candidates_full(const AEEngine *engine) {
    return engine != nullptr && engine->engine.candidates_full() ? 1 : 0;
}

void ae_set_candidate_limit(AEEngine *engine, size_t blobs) {
    if (engine) engine->engine.set_candidate_limit(blobs);
}

int ae_give_flights(const AEEngine *from, AEEngine *to) {
    if (from == nullptr || to == nullptr || to->config.acquire != 1 || to->config.pass != 0) return -1;
    if (to->engine.frame_index() != 0 || from->config.stabilise != to->config.stabilise) return -1;
    try {
        to->engine.set_flights(from->flights);
        // The second pass reuses the first's camera motion.
        to->engine.set_recorded_motion(archerry::record_motion(from->engine.candidates()));
    } catch (const std::exception &) {
        return -1;
    }
    return static_cast<int>(from->flights.size());
}

size_t ae_flights_json(const AEEngine *engine, char *buffer, size_t capacity) {
    if (engine == nullptr) return 0;
    const std::string json = engine->engine.flights_json();
    if (buffer && capacity > 0) {
        const size_t n = std::min(capacity - 1, json.size());
        std::memcpy(buffer, json.data(), n);
        buffer[n] = '\0';
    }
    return json.size();
}

int ae_save_candidates(const AEEngine *engine, const char *path) {
    if (engine == nullptr || path == nullptr) return -1;
    return engine->engine.candidates().save(path) ? 0 : -1;
}

int ae_load_candidates(AEEngine *engine, const char *path) {
    if (engine == nullptr || path == nullptr || engine->config.pass != 1 || engine->engine.frame_index() != 0)
        return -1;
    return engine->engine.candidates().load(path) ? 0 : -1;
}

void ae_add_sound(AEEngine *engine, double seconds) {
    if (engine) engine->engine.add_sound(seconds);
}

int ae_last_frame(const AEEngine *engine, uint8_t *buffer, size_t capacity, int *width, int *height) {
    if (engine == nullptr || engine->last.empty() || buffer == nullptr) return -1;
    const cv::Mat &f = engine->last;
    if (capacity < static_cast<size_t>(f.cols) * f.rows) return -1;
    for (int y = 0; y < f.rows; ++y) std::memcpy(buffer + static_cast<size_t>(y) * f.cols, f.ptr<uint8_t>(y), f.cols);
    if (width) *width = f.cols;
    if (height) *height = f.rows;
    return 0;
}

void ae_set_trace(AEEngine *engine, void (*callback)(const char *line, void *context), void *context) {
    if (engine == nullptr) return;
    if (callback == nullptr) {
        engine->engine.set_trace(nullptr);
        return;
    }
    engine->engine.set_trace([callback, context](const std::string &line) { callback(line.c_str(), context); });
}

AEPipeline *ae_pipeline_create(const AEConfig *config, int workers, int capacity) {
    if (!valid(config)) return nullptr;
    try {
        auto *pipeline = new AEPipeline(engine_config(config), *config);
        if (config->video_range) pipeline->engine.lut = archerry::video_range_lut();
        archerry::Pipeline::Options options;
        options.workers = workers;
        options.capacity = capacity;
        pipeline->pipeline = std::make_unique<archerry::Pipeline>(pipeline->engine.engine, config->rotation,
                                                                  pipeline->engine.lut, options);
        return pipeline;
    } catch (const std::exception &) {
        return nullptr;
    }
}

void ae_pipeline_destroy(AEPipeline *pipeline) {
    if (pipeline == nullptr) return;
    // Stop the threads before the engine they use goes.
    pipeline->pipeline.reset();
    delete pipeline;
}

void ae_pipeline_set_callback(AEPipeline *pipeline, void (*callback)(AEEngine *engine, int shot_count, void *context),
                              void *context) {
    if (pipeline == nullptr) return;
    pipeline->callback = callback;
    pipeline->context = context;
    if (callback == nullptr) {
        pipeline->pipeline->set_on_shots(nullptr);
        return;
    }
    pipeline->pipeline->set_on_shots([pipeline] {
        pipeline->callback(&pipeline->engine, static_cast<int>(pipeline->engine.engine.shots().size()),
                           pipeline->context);
    });
}

int ae_pipeline_push(AEPipeline *pipeline, const uint8_t *luma, int width, int height, size_t bytes_per_row,
                     int skipped_before, int wait) {
    if (pipeline == nullptr || luma == nullptr || width <= 0 || height <= 0) return -1;
    return pipeline->pipeline->push(luma, bytes_per_row, nullptr, 0, width, height, skipped_before, wait != 0) ? 1 : 0;
}

int ae_pipeline_push_ycbcr(AEPipeline *pipeline, const uint8_t *luma, size_t luma_bytes_per_row,
                           const uint8_t *chroma, size_t chroma_bytes_per_row, int width, int height,
                           int skipped_before, int wait) {
    if (pipeline == nullptr || luma == nullptr || chroma == nullptr || width <= 0 || height <= 0) return -1;
    if (!pipeline->engine.config.video_range) return -1;
    return pipeline->pipeline->push(luma, luma_bytes_per_row, chroma, chroma_bytes_per_row, width, height,
                                    skipped_before, wait != 0)
               ? 1
               : 0;
}

int ae_pipeline_finish(AEPipeline *pipeline) {
    if (pipeline == nullptr) return -1;
    if (!pipeline->pipeline->finish()) return -1;
    return static_cast<int>(pipeline->engine.engine.shots().size());
}

AEEngine *ae_pipeline_engine(AEPipeline *pipeline) { return pipeline ? &pipeline->engine : nullptr; }

int ae_pipeline_queued(const AEPipeline *pipeline, int *most) {
    if (pipeline == nullptr) return 0;
    if (most) *most = pipeline->pipeline->most_queued();
    return pipeline->pipeline->queued();
}

int ae_set_opencv_threads(int threads) {
    const int previous = cv::getNumThreads();
    cv::setNumThreads(threads);
    return previous;
}

const char *ae_opencv_version(void) { return CV_VERSION; }

const char *ae_port_of(void) { return archerry::kPortOfPython; }

int ae_selftest(char *buffer, size_t capacity) {
    std::string summary;
    const int failures = archerry::run_selftest(summary);
    if (buffer && capacity > 0) {
        const size_t n = std::min(capacity - 1, summary.size());
        std::memcpy(buffer, summary.data(), n);
        buffer[n] = '\0';
    }
    return failures;
}

}  // extern "C"
