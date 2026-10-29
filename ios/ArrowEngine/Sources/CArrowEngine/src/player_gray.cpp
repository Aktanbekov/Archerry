#include "player_gray.hpp"

#include <algorithm>
#include <array>
#include <cstdint>

namespace archerry {

namespace {

constexpr int kHeadroom = 512;      // YUVRGB_TABLE_HEADROOM
constexpr int kLumaHeadroom = 512;  // YUVRGB_TABLE_LUMA_HEADROOM

// libswscale/yuv2rgb.c: ff_yuv2rgb_c_init_tables for 24-bit output, with
// ff_yuv2rgb_coeffs for BT.601, video range, default contrast, saturation
// and brightness. Offsets index the shared luma table; a channel is
// y_table[offset(chroma) + Y].
struct Tables {
    std::array<uint8_t, 1024 + 2 * kLumaHeadroom> y_table{};
    std::array<int, 256> r_v{}, g_u{}, g_v{}, b_u{};

    Tables() {
        int64_t crv = 104597, cbu = 132201, cgu = -25675, cgv = -53279;
        int64_t cy = 1 << 16;
        int64_t oy = 0;
        cy = (cy * 255) / 219;  // video range
        oy = 16 << 16;
        const int64_t contrast = 1 << 16, saturation = 1 << 16;
        cy = (cy * contrast) >> 16;
        crv = (crv * contrast * saturation) >> 32;
        cbu = (cbu * contrast * saturation) >> 32;
        cgu = (cgu * contrast * saturation) >> 32;
        cgv = (cgv * contrast * saturation) >> 32;
        // Scale the chroma coefficients by cy (C integer division).
        crv = ((crv * (1 << 16)) + 0x8000) / std::max<int64_t>(cy, 1);
        cbu = ((cbu * (1 << 16)) + 0x8000) / std::max<int64_t>(cy, 1);
        cgu = ((cgu * (1 << 16)) + 0x8000) / std::max<int64_t>(cy, 1);
        cgv = ((cgv * (1 << 16)) + 0x8000) / std::max<int64_t>(cy, 1);
        const int yoffs = 326 + kLumaHeadroom;
        int64_t yb = -(384LL << 16) - kLumaHeadroom * cy - oy;
        for (size_t i = 0; i < y_table.size(); ++i) {
            y_table[i] = static_cast<uint8_t>(std::clamp<int64_t>((yb + 0x8000) >> 16, 0, 255));
            yb += cy;
        }
        // fill_table: y_table + yoffs - (inc >> 9) + ((c * inc) >> 16)
        auto fill = [&](std::array<int, 256>& table, int64_t inc) {
            for (int c = 0; c < 256; ++c)
                table[c] = static_cast<int>(yoffs - (inc >> 9) + ((c * inc) >> 16));
        };
        fill(r_v, crv);
        fill(g_u, cgu);
        fill(b_u, cbu);
        // fill_gv_table: -(inc >> 9) + ((c * inc) >> 16), added to g_u.
        for (int c = 0; c < 256; ++c) g_v[c] = static_cast<int>(-(cgv >> 9) + ((c * cgv) >> 16));
        (void)kHeadroom;
    }
};

const Tables& tables() {
    static const Tables t;
    return t;
}

inline uint8_t gray_of(const Tables& t, int y, int r_base, int g_base, int b_base) {
    const int r = t.y_table[r_base + y];
    const int g = t.y_table[g_base + y];
    const int b = t.y_table[b_base + y];
    return static_cast<uint8_t>((b * 3735 + g * 19235 + r * 9798 + 16384) >> 15);
}

}  // namespace

uint8_t player_gray(int y, int cb, int cr) {
    const Tables& t = tables();
    return gray_of(t, y, t.r_v[cr], t.g_u[cb] + t.g_v[cr], t.b_u[cb]);
}

void player_gray_from_ycbcr(const uint8_t* y, size_t y_stride, const uint8_t* cbcr, size_t cbcr_stride,
                            int width, int height, uint8_t* out, size_t out_stride) {
    const Tables& t = tables();
    for (int row = 0; row < height; ++row) {
        const uint8_t* yr = y + static_cast<size_t>(row) * y_stride;
        const uint8_t* cr = cbcr + static_cast<size_t>(row / 2) * cbcr_stride;
        uint8_t* o = out + static_cast<size_t>(row) * out_stride;
        for (int x = 0; x < width; x += 2) {
            const int cb = cr[x], crv = cr[x + 1];
            const int r_base = t.r_v[crv];
            const int g_base = t.g_u[cb] + t.g_v[crv];
            const int b_base = t.b_u[cb];
            o[x] = gray_of(t, yr[x], r_base, g_base, b_base);
            if (x + 1 < width) o[x + 1] = gray_of(t, yr[x + 1], r_base, g_base, b_base);
        }
    }
}

}  // namespace archerry
