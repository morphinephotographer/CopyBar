#ifndef POST_JPEG_H
#define POST_JPEG_H
#include <stddef.h>
#include <stdint.h>
typedef struct post_cancel post_cancel;
post_cancel *post_cancel_create(void);
void post_cancel_set(post_cancel *token);
int post_cancelled(post_cancel *token);
void post_cancel_free(post_cancel *token);
int post_resize(const float *src, int sw, int sh, float *dst, int dw, int dh,
                double cx, double cy, double cw, double ch,
                int ox, int oy, int rw, int rh, const float *background,
                int encoded_light, post_cancel *token);
int post_sharpen(float *rgb, int w, int h, double radius, double amount, double threshold, post_cancel *token);
void post_quantize(const float *rgb, uint8_t *out, size_t pixels, int encoded_light, int dither, uint64_t seed);
int post_jpeg(const uint8_t *rgb, int w, int h, int quality, const uint8_t *icc, size_t icc_size,
              uint8_t **out, unsigned long *out_size, char *error, size_t error_size);
void post_free(void *ptr);
uint64_t post_peak_memory(void);
uint64_t post_current_memory(void);
void post_release_cached_memory(void);
int post_inflate(const uint8_t *src, size_t length, uint8_t *dst, unsigned long *dst_length);
int post_deflate(const uint8_t *src, size_t length, uint8_t *dst, unsigned long *dst_length);
#endif
