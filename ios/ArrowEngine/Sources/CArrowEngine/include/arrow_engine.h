// The arrow tracker, as a C interface for Swift.
//
// The engine is a C++ port of tracker/motion_tracker.py's detection and
// tracking on the same OpenCV version, so a clip gives the phone the shots
// the desktop player finds. Frames go in one at a time, in order, as 8-bit
// luma; shots come out as they complete, and a report in the format of
// `motion_tracker.py --report` describes the whole clip.
//
// An engine is not thread-safe: use one from one thread (or serial queue)
// at a time. A pipeline (ae_pipeline_create) spreads one engine's work over
// several threads of its own, for the same result.
#ifndef ARROW_ENGINE_H
#define ARROW_ENGINE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct AEEngine AEEngine;
typedef struct AEPipeline AEPipeline;

typedef struct {
    /// Frames per second as analysed: a 60 fps camera analysed every other
    /// frame is 30. Every timing constant in the tracker derives from it.
    double fps;
    /// 1 estimates camera motion between frames (handheld, the default);
    /// 0 assumes a fixed camera.
    int stabilise;
    /// 1 when frames are video range (16-235), as camera and decoder buffers
    /// usually are. ae_push_ycbcr converts them exactly as the Python
    /// tracker's decoder does; ae_push, given luma alone, approximates it.
    int video_range;
    /// Clockwise rotation, in degrees (0, 90, 180 or 270), that turns the
    /// pushed buffers upright. The tracker analyses upright frames, and
    /// every coordinate it reports is upright.
    int rotation;
    /// How flights are found (motion_tracker.py --acquire): 0, the beam,
    /// frame by frame; 1, the trajectory finder, whose whole flights seed
    /// the landing search (the Python tracker's default for video files).
    int acquire;
    /// With acquire 1, what the engine does with its frames:
    /// 0 tracks them, seeding from the flights ae_give_flights gave it (an
    ///   upload's second pass);
    /// 1 only gathers their candidates, for ae_find_flights (an upload's
    ///   first pass);
    /// 2 does both in one pass, the tracking a few seconds behind the
    ///   newest frame while the finder decides (live).
    int pass;
} AEConfig;

typedef struct {
    int shot;                 // 1-based
    int start_frame;          // frames are 1-based analysed-frame indices
    int last_visible_frame;
    int impact_frame;
    int confirmed_frame;
    double landing_x;         // upright pixels
    double landing_y;
    int persistent;           // 1: landing seen to stay; 0: estimated from the flight
    int weak_acquisition;
    int visible_points;
    int path_count;           // points available from ae_shot_path
    double peak_speed;        // pixels per analysed frame
    int scene;
} AEShot;

typedef struct {
    int frames;               // frames pushed
    int duplicates;           // pushed frames identical to the previous one
    int skipped;              // frames passed over with ae_skip
    double total_ms;          // time spent on frames, on whichever thread
    double stabiliser_ms;     // of which camera-motion estimation
    double max_ms;            // slowest single frame
    double prepare_ms;        // of total: preparing frames (blur, features), several at once in a pipeline
    double motion_ms;         // of total: camera motion between frames, in order
    double track_ms;          // of total: tracking, in order
    double max_track_ms;      // slowest single frame's tracking
    int width;                // upright frame size
    int height;
    double candidates_ms;     // of track_ms: gathering candidates (pass 1 or 2)
    double finder_ms;         // of track_ms: the live finder (pass 2)
    int most_delayed;         // pass 2: most frames waiting for the finder
    int candidates_full;      // 1: the candidate table reached its limit (ae_candidates_full)
} AEStats;

AEEngine *ae_create(const AEConfig *config);
void ae_destroy(AEEngine *engine);

/// Analyse the next frame. `luma` is width x height bytes, rows
/// `bytes_per_row` apart, before rotation; it is copied, so the buffer can
/// be released when this returns. Returns the number of completed shots so
/// far, or -1 on error.
int ae_push(AEEngine *engine, const uint8_t *luma, int width, int height, size_t bytes_per_row);

/// Analyse the next frame from a biplanar 4:2:0 buffer (420v: a Y plane and
/// an interleaved Cb/Cr plane at half resolution). The frame is converted to
/// exactly the gray the Python tracker computes from the same video, chroma
/// included, so a clip gives the same result here as in the player. Requires
/// `video_range`. Returns the number of shots so far, or -1 on error.
int ae_push_ycbcr(AEEngine *engine, const uint8_t *luma, size_t luma_bytes_per_row,
                  const uint8_t *chroma, size_t chroma_bytes_per_row, int width, int height);

/// Advance the clock over `frames` frames that were not analysed.
void ae_skip(AEEngine *engine, int frames);

/// End of the clip. A flight still being followed becomes a shot if it is
/// credible. Returns the number of shots.
int ae_finish(AEEngine *engine);

int ae_shot_count(const AEEngine *engine);
/// Fills `out` for shot `index` (0-based). Returns 0, or -1 if out of range.
int ae_shot(const AEEngine *engine, int index, AEShot *out);
/// Copies up to `capacity` points of the shot's measured flight path:
/// `frames[i]` is the analysed frame and (`xy[2i]`, `xy[2i+1]`) the upright
/// position. Returns the number copied.
int ae_shot_path(const AEEngine *engine, int index, int *frames, double *xy, int capacity);

/// The `motion_tracker.py --report` JSON for the clip so far. Writes at most
/// `capacity` bytes including the terminating NUL and returns the full
/// length without it, so a call with capacity 0 sizes the buffer.
size_t ae_report_json(const AEEngine *engine, const char *source, char *buffer, size_t capacity);

void ae_stats(const AEEngine *engine, AEStats *out);

/// Copies the most recently pushed frame as the engine received it: upright,
/// full range, before blurring. Returns 0, or -1 if there is none or
/// `capacity` is smaller than width x height. For checking decoders against
/// the Python tracker's gray.
int ae_last_frame(const AEEngine *engine, uint8_t *buffer, size_t capacity, int *width, int *height);

/// Calls `callback` with one JSON line per analysed frame, the same fields
/// as `motion_tracker.py --trace`. Pass NULL to stop.
void ae_set_trace(AEEngine *engine, void (*callback)(const char *line, void *context), void *context);

/// A tracker that spreads its work over threads of its own, so it keeps up
/// with a camera: `workers` threads prepare frames, several at once, while
/// one thread measures camera motion and another tracks, both in frame
/// order. Its shots are exactly those an engine given the same frames finds.
/// Frames are copied into a queue of up to `capacity` frames waiting to be
/// prepared. Returns NULL if `config` is invalid.
AEPipeline *ae_pipeline_create(const AEConfig *config, int workers, int capacity);
/// Stops the threads, abandoning queued frames unless ae_pipeline_finish
/// was called, and frees the pipeline and its engine.
void ae_pipeline_destroy(AEPipeline *pipeline);
/// Called on the tracking thread each time a frame completes shots, with
/// the pipeline's engine and the number of shots. The engine may be read
/// with ae_shot and ae_shot_path inside the call. Set it before pushing.
void ae_pipeline_set_callback(AEPipeline *pipeline,
                              void (*callback)(AEEngine *engine, int shot_count, void *context),
                              void *context);
/// Copies the next frame into the queue, as ae_push and ae_push_ycbcr take
/// it. `skipped_before` frames were never pushed since the previous one (as
/// ae_skip). When the queue is full this waits for room if `wait` is
/// nonzero, and otherwise returns 0 without queueing the frame. Returns 1
/// when queued, 0 when not, -1 on error. Call from one thread at a time.
int ae_pipeline_push(AEPipeline *pipeline, const uint8_t *luma, int width, int height, size_t bytes_per_row,
                     int skipped_before, int wait);
int ae_pipeline_push_ycbcr(AEPipeline *pipeline, const uint8_t *luma, size_t luma_bytes_per_row,
                           const uint8_t *chroma, size_t chroma_bytes_per_row, int width, int height,
                           int skipped_before, int wait);
/// Waits for every queued frame to be tracked, stops the threads and
/// finishes the engine (ae_finish). Returns the number of shots, or -1 if
/// a frame could not be analysed.
int ae_pipeline_finish(AEPipeline *pipeline);
/// The pipeline's engine, for ae_shot, ae_report_json, ae_stats and the
/// rest once ae_pipeline_finish has returned (or inside the callback). Do
/// not push to it or destroy it.
AEEngine *ae_pipeline_engine(AEPipeline *pipeline);
/// Frames pushed and not yet tracked; `most`, if not NULL, gets the most
/// there have been at once.
int ae_pipeline_queued(const AEPipeline *pipeline, int *most);

/// Runs the trajectory finder over the candidates an engine with pass 1
/// gathered (call after ae_finish), or loaded with ae_load_candidates.
/// `sounds` are release times in seconds from the first frame (`count` of
/// them; NULL for none). Returns the number of flights found, -2 if the
/// candidate table filled up (ae_candidates_full), or -1.
int ae_find_flights(AEEngine *engine, const double *sounds, int count);
/// 1 once the candidate table (pass 1 or 2) holds as many blobs as the
/// engine allows, a few million: a clip with that much motion everywhere
/// (a hand-held walk through brush) would otherwise take more memory than
/// a phone has. From then on the table takes nothing more: pass 1 cannot
/// find flights (stop pushing, ae_find_flights returns -2), and pass 2
/// finds no new ones. May be called from any thread, also on a pipeline's
/// engine while frames are being pushed.
int ae_candidates_full(const AEEngine *engine);
/// Sets that limit, in blobs, before the first frame. For tests.
void ae_set_candidate_limit(AEEngine *engine, size_t blobs);
/// Gives the flights `from` found to `to`, an engine with acquire 1 and
/// pass 0 that has not been pushed a frame yet. Returns the number given,
/// or -1.
int ae_give_flights(const AEEngine *from, AEEngine *to);
/// The flights an engine found (ae_find_flights) or, live, committed: JSON
/// with each flight's frames, points, score and whether it was heard.
/// Sized and filled like ae_report_json.
size_t ae_flights_json(const AEEngine *engine, char *buffer, size_t capacity);
/// Writes the candidates an engine gathered to a file, or reads a file so
/// written into an engine with pass 1 that has not been pushed a frame.
/// Return 0, or -1.
int ae_save_candidates(const AEEngine *engine, const char *path);
int ae_load_candidates(AEEngine *engine, const char *path);
/// A release heard, in seconds from the first frame, for the live finder
/// (pass 2). May be called from any thread, also on a pipeline's engine.
void ae_add_sound(AEEngine *engine, double seconds);

/// How many threads OpenCV may split one operation over (cv::setNumThreads),
/// for every engine in the process; 0 or 1 runs each operation on the
/// calling thread. Results do not depend on it. Returns the previous count.
int ae_set_opencv_threads(int threads);

/// The OpenCV version compiled in, and the Python tracker blob this engine
/// mirrors.
const char *ae_opencv_version(void);
const char *ae_port_of(void);

/// Runs the engine's built-in checks. Returns the number of failures and
/// writes a summary into `buffer`.
int ae_selftest(char *buffer, size_t capacity);

#ifdef __cplusplus
}
#endif

#endif
