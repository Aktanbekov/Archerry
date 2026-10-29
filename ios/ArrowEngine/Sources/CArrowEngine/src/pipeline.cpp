#include "pipeline.hpp"

#include <algorithm>
#include <cstring>
#include <exception>

#if defined(__APPLE__)
#include <pthread.h>
#include <sys/qos.h>
#endif

#include "frame_convert.hpp"

namespace archerry {

namespace {
// The user is waiting for these threads: on a phone, ask for the fast cores.
void raise_priority() {
#if defined(__APPLE__)
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
#endif
}

Pipeline::Options checked(Pipeline::Options options) {
    options.workers = std::max(1, options.workers);
    options.capacity = std::max(1, options.capacity);
    return options;
}
}  // namespace

Pipeline::Pipeline(Engine& engine, int rotation, cv::Mat lut, Options options)
    : engine_(engine),
      rotation_(rotation),
      lut_(std::move(lut)),
      options_(checked(options)),
      // Prepared frames carry pyramids (about 15 MB at 1080p), so only a
      // few are prepared ahead of the motion stage, and only a few measured
      // ahead of the tracker.
      window_(options_.workers + 2),
      motion_(engine.config().stabilise) {
    for (int i = 0; i < options_.workers; ++i) threads_.emplace_back([this] { work(); });
    threads_.emplace_back([this] { move(); });
    threads_.emplace_back([this] { track(); });
}

Pipeline::~Pipeline() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stopping_ = true;
    }
    changed_.notify_all();
    for (std::thread& thread : threads_) thread.join();
}

void Pipeline::set_on_shots(std::function<void()> on_shots) {
    std::lock_guard<std::mutex> lock(mutex_);
    on_shots_ = std::move(on_shots);
}

int Pipeline::queued() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return static_cast<int>(next_seq_ - next_track_);
}

int Pipeline::most_queued() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return most_queued_;
}

void Pipeline::fail() {
    failed_ = true;
    changed_.notify_all();
}

bool Pipeline::push(const uint8_t* luma, size_t luma_bytes_per_row, const uint8_t* chroma,
                    size_t chroma_bytes_per_row, int width, int height, int skipped_before, bool wait) {
    if (luma == nullptr || width <= 0 || height <= 0) return false;
    std::unique_lock<std::mutex> lock(mutex_);
    if (closing_ || failed_) return false;
    if (free_.empty() && static_cast<int>(slots_.size()) < options_.capacity) {
        slots_.push_back(std::make_unique<Slot>());
        free_.push_back(slots_.back().get());
    }
    if (free_.empty()) {
        if (!wait) return false;
        changed_.wait(lock, [&] { return failed_ || !free_.empty(); });
        if (failed_) return false;
    }
    Slot* slot = free_.back();
    free_.pop_back();
    lock.unlock();

    slot->width = width;
    slot->height = height;
    slot->skipped_before = std::max(0, skipped_before);
    slot->luma.resize(static_cast<size_t>(width) * height);
    for (int row = 0; row < height; ++row)
        std::memcpy(slot->luma.data() + static_cast<size_t>(row) * width, luma + row * luma_bytes_per_row, width);
    slot->has_chroma = chroma != nullptr;
    if (chroma != nullptr) {
        // Interleaved Cb/Cr, one pair per two pixels, one row per two rows.
        const size_t row_bytes = 2 * static_cast<size_t>((width + 1) / 2);
        const int rows = (height + 1) / 2;
        slot->chroma.resize(row_bytes * rows);
        for (int row = 0; row < rows; ++row)
            std::memcpy(slot->chroma.data() + row * row_bytes, chroma + row * chroma_bytes_per_row, row_bytes);
    }

    lock.lock();
    slot->seq = next_seq_++;
    pending_.push_back(slot);
    most_queued_ = std::max(most_queued_, static_cast<int>(next_seq_ - next_track_));
    changed_.notify_all();
    return true;
}

bool Pipeline::finish() {
    std::unique_lock<std::mutex> lock(mutex_);
    closing_ = true;
    changed_.wait(lock, [&] { return failed_ || next_track_ == next_seq_; });
    const bool ok = !failed_;
    stopping_ = true;
    changed_.notify_all();
    lock.unlock();
    for (std::thread& thread : threads_) thread.join();
    threads_.clear();
    engine_.finish();
    return ok;
}

// Converts and prepares frames, several at once, in the order they came.
void Pipeline::work() {
    raise_priority();
    std::unique_lock<std::mutex> lock(mutex_);
    for (;;) {
        changed_.wait(lock, [&] {
            return stopping_ || (!failed_ && !pending_.empty() && pending_.front()->seq < next_motion_ + window_);
        });
        if (stopping_) return;
        Slot* slot = pending_.front();
        pending_.pop_front();
        const long seq = slot->seq;
        Item item;
        item.skipped_before = slot->skipped_before;
        lock.unlock();

        cv::Mat upright;
        int first_blur = 0;
        bool ok = true;
        try {
            upright = upright_gray(slot->luma.data(), static_cast<size_t>(slot->width),
                                   slot->has_chroma ? slot->chroma.data() : nullptr,
                                   2 * static_cast<size_t>((slot->width + 1) / 2), slot->width, slot->height,
                                   rotation_, lut_);
            // main() scales its blur to the first frame.
            if (seq == 0) first_blur = Engine::blur_size(upright);
        } catch (const std::exception&) {
            ok = false;
        }

        lock.lock();
        free_.push_back(slot);
        changed_.notify_all();
        if (!ok) {
            fail();
            continue;
        }
        if (seq == 0) blur_ = first_blur;
        changed_.wait(lock, [&] { return stopping_ || failed_ || blur_ > 0; });
        if (stopping_) return;
        if (failed_) continue;
        const int blur = blur_;
        lock.unlock();

        try {
            // A pass that replays recorded motion needs no stabiliser
            // features.
            item.frame = Engine::prepare(upright, blur,
                                         engine_.config().stabilise && !engine_.recorded_motion());
            // Only the first frame's unblurred picture is used (to set up
            // the engine); the rest need not wait in memory.
            if (seq > 0) item.frame.source.release();
        } catch (const std::exception&) {
            ok = false;
        }

        lock.lock();
        if (!ok) {
            fail();
            continue;
        }
        prepared_.emplace(seq, std::move(item));
        changed_.notify_all();
    }
}

// The camera motion between consecutive frames, in order.
void Pipeline::move() {
    raise_priority();
    std::unique_lock<std::mutex> lock(mutex_);
    for (;;) {
        changed_.wait(lock, [&] {
            return stopping_ ||
                   (!failed_ && next_motion_ < next_track_ + window_ && prepared_.count(next_motion_) > 0);
        });
        if (stopping_) return;
        auto node = prepared_.extract(next_motion_);
        lock.unlock();

        Item item = std::move(node.mapped());
        bool ok = true;
        try {
            // Set on the engine before the first frame was pushed.
            if (next_motion_ == 0 && engine_.recorded_motion()) motion_.replay(engine_.recorded_motion());
            motion_.skip(item.skipped_before);
            item.motion = motion_.next(item.frame);
        } catch (const std::exception&) {
            ok = false;
        }
        // The motion stage keeps this frame's features for as long as it
        // needs them; the tracker never uses them.
        item.frame.features = StabiliserFeatures{};

        lock.lock();
        if (!ok) {
            fail();
            continue;
        }
        moved_.push_back(std::move(item));
        next_motion_ += 1;
        changed_.notify_all();
    }
}

// Tracking, in order.
void Pipeline::track() {
    raise_priority();
    std::unique_lock<std::mutex> lock(mutex_);
    for (;;) {
        changed_.wait(lock, [&] { return stopping_ || (!failed_ && !moved_.empty()); });
        if (stopping_) return;
        Item item = std::move(moved_.front());
        moved_.pop_front();
        const std::function<void()> on_shots = on_shots_;
        lock.unlock();

        bool ok = true;
        bool completed = false;
        try {
            engine_.skip(item.skipped_before);
            const size_t before = engine_.shots().size();
            engine_.push(item.frame, item.motion);
            completed = engine_.shots().size() > before;
        } catch (const std::exception&) {
            ok = false;
        }
        item = Item{};
        if (ok && completed && on_shots) on_shots();

        lock.lock();
        if (!ok) {
            fail();
            continue;
        }
        next_track_ += 1;
        changed_.notify_all();
    }
}

}  // namespace archerry
