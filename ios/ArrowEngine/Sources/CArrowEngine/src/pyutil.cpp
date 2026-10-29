#include "pyutil.hpp"

#include <cstdio>
#include <cstdlib>

#include <opencv2/core.hpp>

namespace archerry {

namespace {
// numpy's pairwise_sum: plain below 8 elements, eight accumulators up to a
// block of 128, halves above it.
template <typename T>
T pairwise_sum(const T* a, size_t n) {
    if (n < 8) {
        T res = 0;
        for (size_t i = 0; i < n; ++i) res += a[i];
        return res;
    }
    if (n <= 128) {
        T r[8];
        for (int j = 0; j < 8; ++j) r[j] = a[j];
        size_t i = 8;
        for (; i < n - (n % 8); i += 8)
            for (int j = 0; j < 8; ++j) r[j] += a[i + j];
        T res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]));
        for (; i < n; ++i) res += a[i];
        return res;
    }
    size_t n2 = n / 2;
    n2 -= n2 % 8;
    return pairwise_sum(a, n2) + pairwise_sum(a + n2, n - n2);
}
}  // namespace

double np_sum(const std::vector<double>& a) { return pairwise_sum(a.data(), a.size()); }
float np_sum_f(const std::vector<float>& a) { return pairwise_sum(a.data(), a.size()); }


double py_round_n(double x, int ndigits) {
    if (!std::isfinite(x)) return x;
    // printf rounds the exact binary value correctly, ties to even, which is
    // what CPython's round(x, n) does; strtod returns the nearest double.
    char buffer[64];
    std::snprintf(buffer, sizeof buffer, "%.*f", ndigits, x);
    return std::strtod(buffer, nullptr);
}

double np_median_u8(std::vector<uint8_t>& values) {
    const size_t n = values.size();
    if (n == 0) return std::nan("");
    std::sort(values.begin(), values.end());
    if (n % 2 == 1) return static_cast<double>(values[n / 2]);
    return (static_cast<double>(values[n / 2 - 1]) + static_cast<double>(values[n / 2])) / 2.0;
}

float np_median_f(std::vector<float>& values) {
    const size_t n = values.size();
    if (n == 0) return std::nanf("");
    std::sort(values.begin(), values.end());
    if (n % 2 == 1) return values[n / 2];
    float sum = values[n / 2 - 1] + values[n / 2];
    return sum / 2.0f;
}

namespace {
// numpy's _quantile + _lerp for the linear method. `d` is b - a computed in
// the input dtype; the interpolation itself is float64.
template <typename T>
double percentile_sorted(const std::vector<T>& sorted, double q) {
    const size_t n = sorted.size();
    if (n == 0) return std::nan("");
    const double quantile = q / 100.0;
    const double virtual_index = static_cast<double>(n - 1) * quantile;
    if (virtual_index >= static_cast<double>(n - 1)) return static_cast<double>(sorted[n - 1]);
    const double previous = std::floor(virtual_index);
    const size_t lo = static_cast<size_t>(previous);
    const size_t hi = lo + 1;
    const double t = virtual_index - previous;
    const T a = sorted[lo];
    const T b = sorted[hi];
    const T d = static_cast<T>(b - a);
    if (t >= 0.5) return static_cast<double>(b) - static_cast<double>(d) * (1.0 - t);
    return static_cast<double>(a) + static_cast<double>(d) * t;
}
}  // namespace

double np_percentile_u8(std::vector<uint8_t>& values, double q) {
    std::sort(values.begin(), values.end());
    return percentile_sorted(values, q);
}

double np_percentile_f(std::vector<float>& values, double q) {
    std::sort(values.begin(), values.end());
    return percentile_sorted(values, q);
}

std::vector<double> np_polyfit(const std::vector<double>& x,
                               const std::vector<double>& y, int degree,
                               const std::vector<double>& weights) {
    const int order = degree + 1;
    const int n = static_cast<int>(x.size());
    cv::Mat lhs(n, order, CV_64F);
    cv::Mat rhs(n, 1, CV_64F);
    for (int i = 0; i < n; ++i) {
        // np.vander: highest power first.
        for (int j = 0; j < order; ++j) {
            const int power = order - 1 - j;
            double v = 1.0;
            for (int k = 0; k < power; ++k) v *= x[i];
            lhs.at<double>(i, j) = v * weights[i];
        }
        rhs.at<double>(i, 0) = y[i] * weights[i];
    }
    std::vector<double> scale(order, 0.0);
    for (int j = 0; j < order; ++j) {
        double sum = 0.0;
        for (int i = 0; i < n; ++i) sum += lhs.at<double>(i, j) * lhs.at<double>(i, j);
        scale[j] = std::sqrt(sum);
        if (scale[j] == 0.0) scale[j] = 1.0;
        for (int i = 0; i < n; ++i) lhs.at<double>(i, j) /= scale[j];
    }
    cv::Mat c;
    cv::solve(lhs, rhs, c, cv::DECOMP_SVD);
    std::vector<double> out(order);
    for (int j = 0; j < order; ++j) out[j] = c.at<double>(j, 0) / scale[j];
    return out;
}

std::vector<double> np_polyder(const std::vector<double>& coeffs) {
    const int n = static_cast<int>(coeffs.size()) - 1;
    if (n <= 0) return {0.0};
    std::vector<double> out(n);
    for (int i = 0; i < n; ++i) out[i] = coeffs[i] * static_cast<double>(n - i);
    return out;
}

std::vector<double> np_linspace(double start, double stop, int num) {
    std::vector<double> out(num);
    if (num == 1) {
        out[0] = start;
        return out;
    }
    const double step = (stop - start) / static_cast<double>(num - 1);
    for (int i = 0; i < num; ++i) out[i] = static_cast<double>(i) * step + start;
    out[num - 1] = stop;
    return out;
}

std::vector<float> np_unwrap_f(const std::vector<float>& p) {
    std::vector<float> up(p);
    if (p.size() < 2) return up;
    const float period = static_cast<float>(2.0 * kPi);
    const float interval_high = static_cast<float>(kPi);
    const float interval_low = -interval_high;
    float cumulative = 0.0f;
    for (size_t i = 1; i < p.size(); ++i) {
        const float dd = p[i] - p[i - 1];
        float ddmod = np_mod_f(dd - interval_low, period) + interval_low;
        if (ddmod == interval_low && dd > 0) ddmod = interval_high;
        float correct = ddmod - dd;
        if (std::fabs(dd) < interval_high) correct = 0.0f;
        cumulative += correct;
        up[i] = p[i] + cumulative;
    }
    return up;
}

}  // namespace archerry
