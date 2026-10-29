// A minimal JSON writer for the report and the per-frame trace. Floats are
// written as the shortest text that reads back to the same double, as
// Python's json module does, so the report scores identically.
#pragma once

#include <charconv>
#include <cmath>
#include <cstdio>
#include <string>

namespace archerry {

class JsonWriter {
public:
    std::string str() const { return out_; }

    JsonWriter& begin_object() { separate(); out_ += '{'; first_ = true; return *this; }
    JsonWriter& end_object() { out_ += '}'; first_ = false; return *this; }
    JsonWriter& begin_array() { separate(); out_ += '['; first_ = true; return *this; }
    JsonWriter& end_array() { out_ += ']'; first_ = false; return *this; }

    JsonWriter& key(const char* name) {
        separate();
        append_string(name);
        out_ += ':';
        after_key_ = true;
        return *this;
    }
    JsonWriter& value(double v) {
        separate();
        append_double(v);
        return *this;
    }
    JsonWriter& value(int v) {
        separate();
        out_ += std::to_string(v);
        return *this;
    }
    JsonWriter& value(bool v) {
        separate();
        out_ += v ? "true" : "false";
        return *this;
    }
    JsonWriter& value(const std::string& v) {
        separate();
        append_string(v);
        return *this;
    }
    JsonWriter& value(const char* v) { return value(std::string(v)); }
    JsonWriter& null() {
        separate();
        out_ += "null";
        return *this;
    }

private:
    void separate() {
        if (after_key_) {
            after_key_ = false;
            return;
        }
        if (!first_) out_ += ',';
        first_ = false;
    }
    void append_string(const std::string& s) {
        out_ += '"';
        for (char c : s) {
            if (c == '"' || c == '\\') {
                out_ += '\\';
                out_ += c;
            } else if (static_cast<unsigned char>(c) < 0x20) {
                char buf[8];
                std::snprintf(buf, sizeof buf, "\\u%04x", c);
                out_ += buf;
            } else {
                out_ += c;
            }
        }
        out_ += '"';
    }
    void append_double(double v) {
        if (!std::isfinite(v)) {
            out_ += "null";
            return;
        }
        char buf[32];
        auto result = std::to_chars(buf, buf + sizeof buf, v);
        std::string text(buf, result.ptr);
        if (text.find_first_of(".eE") == std::string::npos) text += ".0";
        out_ += text;
    }

    std::string out_;
    bool first_ = true;
    bool after_key_ = false;
};

}  // namespace archerry
