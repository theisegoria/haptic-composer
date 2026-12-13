#ifndef HAPTIC_COMPOSER_H
#define HAPTIC_COMPOSER_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

enum { HC_RATE = 3000, HC_REPORT_FRAMES = 32, HC_PREFILL_FRAMES = 64, HC_VOICES = 16 };
enum { HC_IMPACT, HC_SLIDE, HC_ROLL, HC_FRACTURE, HC_DETENT, HC_STATE, HC_BUSES };
enum { HC_HEARTBEAT, HC_BREATH, HC_PROXIMITY, HC_STATES, HC_QUEUE_CAPACITY = 32 };

/* All storage belongs to the caller. Drive a director from one thread. */
typedef struct {
    uint32_t kind, age, frames;
    float frequency, decay, level, pan, grains, resonator, prior;
    uint32_t random;
} hc_voice;
typedef struct {
    uint32_t kind;
    float rate, strength, jitter, pan;
} hc_state_event;
typedef struct {
    hc_state_event params;
    double ticks, period;
    float envelope, filtered;
    uint32_t random, active, releaseFrames;
} hc_state_voice;
typedef struct {
    hc_voice voices[HC_VOICES];
    float bus[HC_BUSES];
    uint32_t random, stolen, peakVoices;
    hc_state_voice states[HC_STATES];
    hc_state_event queue[HC_QUEUE_CAPACITY];
    uint32_t readIndex, queued, stateDrops, duckFrames, duckLeft;
    uint64_t clockTicks, heartbeatTick, heartbeatCount;
    float duckGain, stateGain;
} hc_director;

void hc_init(hc_director *d, uint32_t seed);
int hc_gain(hc_director *d, uint32_t bus, float level);
/* Heart rate or breathing rate per minute. For proximity, rate means closeness
   in 0...1. Post a zero strength to release. This queue is single-threaded. */
int hc_director_post_state(hc_director *d, uint32_t kind, float rate,
                           float strength, float jitter, float pan);
int hc_state_duck(hc_director *d, float decibels, float milliseconds);
/* Fire at the current sample. Return 0 for invalid input, 1 for admission, 2 for a steal. */
int hc_fire(hc_director *d, uint32_t kind, float frequencyHz, float decaySeconds,
            float level, float pan, float durationSeconds, float grainsPerSecond);
/* Interleaved left/right signed 8-bit samples. Writes exactly 2 * frames bytes. */
void hc_render(hc_director *d, int8_t *stereo, uint32_t frames);
/* Optional oscilloscope tap, two floats per frame after limiting, before dither. */
void hc_render_scope(hc_director *d, int8_t *stereo, float *scope, uint32_t frames);
/* Optional heartbeat tuning, constant across a clip. The primary carrier is
   40–60 Hz. The second pulse starts at 0.15–0.35 of the current beat period.
   Invalid parameters return 0 without consuming events or touching output. */
int hc_render_pulses(hc_director *d, int8_t *stereo, float *scope, uint32_t frames,
                     float primary_hz, double gap_fraction);
/* Host may call once for HC_PRESS_CLICK. Admits an isolated detent voice and
   never accesses a controller. The strength range is (0,1]. */
int hc_fire_yield_click(hc_director *d, float strength);

/* One zeroed state per contact. The host owns transport and contact event routing. */
enum { HC_PRESS_CURVE = 1, HC_PRESS_OFF = 2, HC_PRESS_CRACK = 4, HC_PRESS_CLICK = 8 };
typedef struct {
    uint64_t last_update_ms, last_report_ms;
    uint8_t current[10];
    uint8_t active, broken, reported, pending_off;
} hc_press_state;
/* Returns flags above, 0 for no change, or -1 for invalid input. */
int hc_press_update(hc_press_state *state, uint64_t now_ms, double position,
                    const uint8_t strengths[10], double end_force_n, double yield_n,
                    int break_on_yield, uint32_t interval_ms);
/* Table depths in metres must have ten nondecreasing entries, starting at
   zero and ending above zero. NULL selects the original linear mapping.
   Returns force as a fraction of the zone-nine force, or -1 on error. */
double hc_press_fraction(double position, const double depths_m[10]);

/* One zero-initialized host per trigger. The callback receives the desired
   ten strengths for HC_PRESS_CURVE or NULL for HC_PRESS_OFF. Return 1 only
   after accepting the report. A rejection consumes a rate-limit slot but
   does not commit the report. Keep polling to deliver a pending release. */
typedef int (*hc_press_submit)(void *context, uint64_t now_ms, const uint8_t *curve);
enum { HC_PRESS_BUSY = 16 };
typedef struct {
    hc_press_state state;
    uint64_t attempts, accepted, rejected, clicks, fractures;
} hc_press_host;
int hc_press_dispatch(hc_press_host *host, hc_director *director, uint64_t now_ms,
                      double position, const double depths_m[10], const uint8_t strengths[10],
                      double end_force_n, double yield_n, int break_on_yield,
                      uint32_t interval_ms, hc_press_submit submit, void *context);
#ifdef __cplusplus
}
#endif
#endif
