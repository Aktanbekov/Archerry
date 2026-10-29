// The tracker spread over several threads, so that a phone keeps up with
// its camera and the result is ready when recording stops.
//
// Frames are copied in and wait in a queue. Worker threads prepare them,
// several at once (Engine::prepare: gray, blur, the stabiliser's features);
// one thread then measures the camera motion between consecutive frames
// (MotionStage) and another tracks (Engine::push), both in order. Every
// frame gets exactly the computation Engine::push(gray_frame) gives it, so
// the shots are the same as from a single thread.
#pragma once

#include <opencv2/core.hpp>

#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

#include "engine.hpp"

namespace archerry {

class Pipeline {
public:
    struct Options {
        int workers = 2;
        // Frames that may wait for the tracker, copied. A backlog only
        // builds while tracking is slower than the frames arrive.
        int capacity = 32;
    };

    // Frames are `rotation` degrees clockwise from upright; `lut` maps luma
    // pushed without chroma (see upright_gray).
    Pipeline(Engine& engine, int rotation, cv::Mat lut, Options options);
    // Stops the threads. Frames still queued are abandoned unless finish()
    // was called.
    ~Pipeline();

    Pipeline(const Pipeline&) = delete;
    Pipeline& operator=(const Pipeline&) = delete;

    // Copies the next frame into the queue. `skipped_before` frames were
    // never pushed since the last one (Engine::skip). When every slot is
    // taken it waits for one if `wait`, or returns false without queueing
    // the frame. Call from one thread at a time.
    bool push(const uint8_t* luma, size_t luma_bytes_per_row, const uint8_t* chroma,
              size_t chroma_bytes_per_row, int width, int height, int skipped_before, bool wait);

    // Waits until every queued frame is tracked, stops the threads and
    // finishes the engine, which is then idle. False if a frame failed.
    bool finish();

    // Called on the tracking thread each time a frame completes shots. The
    // engine may be read from inside the call.
    void set_on_shots(std::function<void()> on_shots);

    // Frames pushed and not yet tracked, and the most there have been.
    int queued() const;
    int most_queued() const;

private:
    struct Slot {
        std::vector<uint8_t> luma, chroma;
        int width = 0, height = 0;
        bool has_chroma = false;
        int skipped_before = 0;
        long seq = 0;
    };
    struct Item {
        FrameInput frame;
        FrameMotion motion;
        int skipped_before = 0;
    };

    void work();
    void move();
    void track();
    void fail();

    Engine& engine_;
    const int rotation_;
    const cv::Mat lut_;
    const Options options_;
    const long window_;
    MotionStage motion_;
    std::function<void()> on_shots_;

    mutable std::mutex mutex_;
    std::condition_variable changed_;
    std::vector<std::unique_ptr<Slot>> slots_;
    std::vector<Slot*> free_;
    std::deque<Slot*> pending_;    // copied in, waiting for a worker
    std::map<long, Item> prepared_;  // waiting for the motion stage
    std::deque<Item> moved_;         // waiting for the tracker, in order
    long next_seq_ = 0;
    long next_motion_ = 0;
    long next_track_ = 0;
    int blur_ = 0;
    int most_queued_ = 0;
    bool closing_ = false;
    bool stopping_ = false;
    bool failed_ = false;
    std::vector<std::thread> threads_;
};

}  // namespace archerry
