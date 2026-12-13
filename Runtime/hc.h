#ifndef HAPTIC_COMPOSER_H
#define HAPTIC_COMPOSER_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

enum { HC_RATE = 3000, HC_REPORT_FRAMES = 32, HC_PREFILL_FRAMES = 64, HC_VOICES = 16 };
enum { HC_IMPACT, HC_SLIDE, HC_ROLL, HC_FRACTURE, HC_DETENT, HC_BUSES };

/* All storage belongs to the caller. Drive a director from one thread. */
typedef struct {
    uint32_t kind, age, frames;
    float frequency, decay, level, pan, grains, resonator, prior;
    uint32_t random;
} hc_voice;
typedef struct {
    hc_voice voices[HC_VOICES];
    float bus[HC_BUSES];
    uint32_t random, stolen, peakVoices;
} hc_director;

void hc_init(hc_director *d, uint32_t seed);
int hc_gain(hc_director *d, uint32_t bus, float level);
/* Fire at the current sample. Return 0 for invalid input, 1 for admission, 2 for a steal. */
int hc_fire(hc_director *d, uint32_t kind, float frequencyHz, float decaySeconds,
            float level, float pan, float durationSeconds, float grainsPerSecond);
/* Interleaved left/right signed 8-bit samples. Writes exactly 2 * frames bytes. */
void hc_render(hc_director *d, int8_t *stereo, uint32_t frames);
/* Optional oscilloscope tap, two floats per frame after limiting, before dither. */
void hc_render_scope(hc_director *d, int8_t *stereo, float *scope, uint32_t frames);
#ifdef __cplusplus
}
#endif
#endif
