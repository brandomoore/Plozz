#ifndef PLOZZ_ASS_BLEND_H
#define PLOZZ_ASS_BLEND_H

#include <stddef.h>
#include <stdint.h>

struct ass_track;
int64_t plozz_ass_static_until(const struct ass_track *track, int64_t now);

struct ass_renderer;
struct ass_image;
uint64_t plozz_ass_scroll_mask(const struct ass_renderer *renderer, const struct ass_image *src,
                               struct ass_image *unclipped, int *row);

void plozz_ass_blend_bitmap(uint8_t *output, size_t output_stride,
                           const uint8_t *mask, size_t mask_stride,
                           size_t width, size_t height, uint32_t color);

#endif
