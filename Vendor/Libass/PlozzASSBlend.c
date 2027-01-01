#include "include/PlozzASSBlend.h"
#include "libass/ass_types.h"
#include <string.h>
#if defined(__aarch64__)
#include <arm_neon.h>
#endif

// Use libass's parsed events and integer timestamps, including joined packets.
int64_t plozz_ass_static_until(const ASS_Track *track, int64_t now) {
    int64_t boundary = INT64_MAX;
    for (int i = 0; i < track->n_events; ++i) {
        const ASS_Event *event = &track->events[i];
        if (event->Start > now) {
            if (event->Start < boundary) boundary = event->Start;
            continue;
        }
        int64_t end;
        if (__builtin_add_overflow(event->Start, event->Duration, &end)) return now;
        if (end <= now) continue;
        if (end < boundary) boundary = end;
        if ((event->Effect && *event->Effect) || !event->Text) return now;
        const char *tag = event->Text;
        while ((tag = strchr(tag, '\\'))) {
            ++tag;
            tag += strspn(tag, " \t");
            if (*tag == 'k' || *tag == 'K' || *tag == 't' ||
                !strncmp(tag, "move", 4) || !strncmp(tag, "fad", 3)) return now;
        }
    }
    return boundary;
}

static inline unsigned divide255(unsigned value) {
    value += 128;
    return (value + (value >> 8)) >> 8;
}

#if defined(__aarch64__)
// (sum + ((sum + 128) >> 8) + 128) >> 8, identical to the scalar tail.
static inline uint8x8_t rounded255(uint16x8_t sum) {
    return vraddhn_u16(sum, vrshrq_n_u16(sum, 8));
}

static inline uint8x16_t over(uint8x16_t dst, uint8x16_t inverse, uint8x16_t alpha, uint8_t src) {
    uint8x16_t color = vdupq_n_u8(src);
    uint16x8_t lo = vmull_u8(vget_low_u8(dst), vget_low_u8(inverse));
    uint16x8_t hi = vmull_high_u8(dst, inverse);
    return vcombine_u8(rounded255(vmlal_u8(lo, vget_low_u8(alpha), vget_low_u8(color))),
                       rounded255(vmlal_high_u8(hi, alpha, color)));
}
#endif

// libass supplies top-down coverage masks and inverted RGBA opacity.
// Compose directly into premultiplied RGBA instead of allocating a CGImage and
// graphics-state clip for every glyph/shadow layer.
void plozz_ass_blend_bitmap(uint8_t *output, size_t output_stride,
                           const uint8_t *mask, size_t mask_stride,
                           size_t width, size_t height, uint32_t color) {
    const unsigned red = color >> 24;
    const unsigned green = (color >> 16) & 255;
    const unsigned blue = (color >> 8) & 255;
    const unsigned opacity = 255 - (color & 255);
    if (!opacity) return;
    for (size_t y = 0; y < height; y++) {
        uint8_t *pixel = output + y * output_stride;
        const uint8_t *coverage = mask + y * mask_stride;
        size_t x = 0;
#if defined(__aarch64__)
        for (; width - x >= 16; x += 16) {
            uint8x16_t a = vld1q_u8(coverage + x);
            // Transparent padding and blur margins do not need a destination read or write.
            if (!vmaxvq_u8(a)) continue;
            if (opacity != 255) {
                a = vcombine_u8(rounded255(vmull_u8(vget_low_u8(a), vdup_n_u8(opacity))),
                                rounded255(vmull_high_u8(a, vdupq_n_u8(opacity))));
            }
            uint8x16_t inv = vmvnq_u8(a);
            uint8x16x4_t dst = vld4q_u8(pixel + 4*x);
            dst.val[0] = over(dst.val[0], inv, a, red);
            dst.val[1] = over(dst.val[1], inv, a, green);
            dst.val[2] = over(dst.val[2], inv, a, blue);
            dst.val[3] = over(dst.val[3], inv, a, 255);
            vst4q_u8(pixel + 4*x, dst);
        }
#endif
        for (; x < width; x++) {
            const unsigned alpha = divide255(coverage[x] * opacity);
            const unsigned inverse = 255 - alpha;
            pixel[4*x] = divide255(red * alpha + pixel[4*x] * inverse);
            pixel[4*x+1] = divide255(green * alpha + pixel[4*x+1] * inverse);
            pixel[4*x+2] = divide255(blue * alpha + pixel[4*x+2] * inverse);
            pixel[4*x+3] = alpha + divide255(pixel[4*x+3] * inverse);
        }
    }
}
