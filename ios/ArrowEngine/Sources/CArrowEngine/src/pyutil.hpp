// Python and numpy semantics the tracker depends on, reproduced so the port
// takes the same branches as tracker/motion_tracker.py:
//   - round() is half-to-even, not half-away-from-zero;
//   - float % is a floor modulo with the sign of the divisor;
//   - np.median averages the two middle values of an even count;
//   - np.percentile interpolates linearly, the way numpy's _lerp does;
//   - np.polyfit is a column-scaled, weighted least-squares fit;
//   - .astype(np.uint8) truncates where cv::saturate_cast would round.
// The engine is built with -ffp-contract=off so a*b+c is never fused into one
// rounding, as numpy's separate ufunc calls never are.
#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

namespace archerry {

constexpr double kPi = 3.141592653589793238462643383279502884;

// Python round(x): nearest integer, ties to even. Needs the default
// FE_TONEAREST rounding mode, which nothing here changes.
inline double py_round(double x) { return std::nearbyint(x); }
inline int py_round_int(double x) { return static_cast<int>(std::nearbyint(x)); }

// Python round(x, ndigits) on a float: the decimal closest to the exact
// binary value, ties to even, read back as the nearest double.
double py_round_n(double x, int ndigits);

// Python float % float.
inline double py_mod(double a, double b) {
    double mod = std::fmod(a, b);
    if (mod != 0.0) {
        if ((b < 0) != (mod < 0)) mod += b;
    } else {
        mod = std::copysign(0.0, b);
    }
    return mod;
}

// numpy float32 % (npy_divmodf).
inline float np_mod_f(float a, float b) {
    float mod = std::fmod(a, b);
    if (mod != 0.0f) {
        if ((b < 0) != (mod < 0)) mod += b;
    } else {
        mod = std::copysign(0.0f, b);
    }
    return mod;
}

inline double np_degrees(double x) { return x * (180.0 / kPi); }
inline double np_radians(double x) { return x * (kPi / 180.0); }
inline float np_degrees_f(float x) { return x * (180.0f / static_cast<float>(kPi)); }
inline float np_radians_f(float x) { return x * (static_cast<float>(kPi) / 180.0f); }

// numpy's pairwise summation of a contiguous array (np.sum, np.mean), in
// the array's own precision.
double np_sum(const std::vector<double>& a);
float np_sum_f(const std::vector<float>& a);

// np.median of uint8 values, as float64. Reorders `values`.
double np_median_u8(std::vector<uint8_t>& values);
// np.median of float32 values: the middle pair is averaged in float32.
float np_median_f(std::vector<float>& values);
// np.percentile(values, q) with the default linear method. Reorders `values`.
double np_percentile_u8(std::vector<uint8_t>& values, double q);
double np_percentile_f(std::vector<float>& values, double q);

// np.polyfit(x, y, degree, w=weights) and the polyval/polyder used with it.
std::vector<double> np_polyfit(const std::vector<double>& x,
                               const std::vector<double>& y, int degree,
                               const std::vector<double>& weights);
inline double np_polyval(const std::vector<double>& coeffs, double x) {
    double y = 0.0;
    for (double c : coeffs) y = y * x + c;
    return y;
}
std::vector<double> np_polyder(const std::vector<double>& coeffs);
// np.linspace(start, stop, num)
std::vector<double> np_linspace(double start, double stop, int num);
// np.unwrap on float32 angles (period 2*pi).
std::vector<float> np_unwrap_f(const std::vector<float>& p);

// np.clip(value, 0, 255).astype(np.uint8) for a float32 image value.
inline uint8_t trunc_u8(float v) {
    if (!(v > 0.0f)) return 0;  // also NaN, as numpy's cast gives 0 here
    if (v >= 255.0f) return 255;
    return static_cast<uint8_t>(static_cast<int>(v));
}

// float32 Euclidean norm of a 2-vector, as np.linalg.norm / np.hypot on
// float32 arrays compute it.
inline float norm_f(float x, float y) { return std::sqrt(x * x + y * y); }

}  // namespace archerry
