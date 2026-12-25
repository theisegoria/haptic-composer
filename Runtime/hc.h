#ifndef HAPTIC_COMPOSER_H
#define HAPTIC_COMPOSER_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

enum { HC_RATE = 3000, HC_REPORT_FRAMES = 32, HC_PREFILL_FRAMES = 64, HC_VOICES = 16 };
enum { HC_IMPACT, HC_SLIDE, HC_ROLL, HC_FRACTURE, HC_DETENT, HC_STATE, HC_BUSES };
/* A slide excitation variant for hc_fire and hc_director_post_contact.
   Set its level with HC_SLIDE. No new bus or director storage is required. */
enum { HC_STICK_SLIP = 0x100 | HC_SLIDE };
enum { HC_HEARTBEAT, HC_BREATH, HC_PROXIMITY, HC_STATES, HC_QUEUE_CAPACITY = 32 };
enum { HC_CURVE_POINTS = 5, HC_RELEASE_FRAMES = 15 };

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
    uint32_t kind;
    float frequency, decay, level, pan, duration, grains;
} hc_contact_event;
/* One queue entry. The type selects which member is meaningful. */
enum { HC_EVENT_STATE, HC_EVENT_CONTACT };
typedef struct {
    uint32_t type;
    hc_state_event state;
    hc_contact_event contact;
} hc_event;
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
    hc_event queue[HC_QUEUE_CAPACITY];
    uint32_t readIndex, queued, stateDrops, duckFrames, duckLeft;
    uint64_t clockTicks, heartbeatTick, heartbeatCount;
    float duckGain, stateGain;
    float proximityRate[HC_CURVE_POINTS], proximityStrength[HC_CURVE_POINTS];
    uint32_t proximityCurve, contactDrops, queuePeak;
} hc_director;

void hc_init(hc_director *d, uint32_t seed);
int hc_gain(hc_director *d, uint32_t bus, float level);
/* State and contact updates share one FIFO of HC_QUEUE_CAPACITY entries. The
   next render call applies them in post order before its first frame. A full
   queue rejects the update and counts it in stateDrops or contactDrops.
   queuePeak holds the largest occupancy seen. The queue is single-threaded.

   Heart rate or breathing rate per minute. For proximity, rate means closeness
   in 0...1. Post a zero strength to release. */
int hc_director_post_state(hc_director *d, uint32_t kind, float rate,
                           float strength, float jitter, float pan);
int hc_state_duck(hc_director *d, float decibels, float milliseconds);
/* Optional proximity curves sampled at closeness 0, 0.25, 0.5, 0.75 and 1 and
   interpolated linearly. Pulse rates are 0.25–12 per second and strengths are
   0–1. Neither table may decrease. Pass two NULL tables to restore the fixed
   mapping of 0.5 + 5.5 c pulses per second at strength c. The tables are
   copied. A new rate applies from the next pulse. Returns 0 for invalid
   input without changing the director. */
int hc_director_proximity_curve(hc_director *d, const float rate_hz[HC_CURVE_POINTS],
                                const float strength[HC_CURVE_POINTS]);
/* Queue a contact with the arguments of hc_fire. Returns 1 when queued and 0
   for invalid input or a full queue. Invalid input is never counted as a
   drop. Admission, stealing and impact ducking happen when the next render
   call drains the queue, exactly as if hc_fire ran at that point. */
int hc_director_post_contact(hc_director *d, uint32_t kind, float frequencyHz, float decaySeconds,
                             float level, float pan, float durationSeconds, float grainsPerSecond);
/* Fire at the current sample, ahead of anything still queued. Return 0 for
   invalid input, 1 for admission, 2 for a steal. The lowest current
   level * bus gain * fraction of frames remaining is replaced first. */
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

/* Sample-accurate playback for a host with an arbitrary callback size. The
   caller owns the sorted, immutable array until playback finishes. Frame
   numbers start at zero. Equal-frame entries keep their array order. Init
   validates the entire clip before changing the cursor. No heap allocation.
   Use one initialized director with an empty FIFO for the entire timeline.
   Do not post or render externally during playback. */
typedef struct {
    uint32_t frame;
    hc_event event;
} hc_timed_event;
typedef struct {
    const hc_timed_event *events;
    uint32_t count, totalFrames, cursor, next, flushes;
    float primaryHz;
    double gapFraction;
} hc_timeline;
int hc_timeline_init(hc_timeline *line, const hc_timed_event *events, uint32_t count,
                     uint32_t total_frames, float primary_hz, double gap_fraction);
/* Request 1...totalFrames-cursor frames, with the same outputs as
   hc_render_pulses. The last block may be short. flushes counts full FIFO
   drains within a single frame, independent of the 16-voice steal policy.
   Returns 1 on success or 0 for invalid input or a nonempty external FIFO. */
int hc_timeline_render(hc_timeline *line, hc_director *d, int8_t *stereo, float *scope, uint32_t frames);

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
/* Predict the same press flags as the integrated host with an accepting sink.
   This supports custom travel without a director, output callback or device.
   Pass NULL for linear travel. The caller decides what to do with each flag. */
int hc_press_predict(hc_press_state *state, uint64_t now_ms, double position,
                     const double depths_m[10], const uint8_t strengths[10],
                     double end_force_n, double yield_n, int break_on_yield,
                     uint32_t interval_ms);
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
/* Same scheduling, fracture and retry semantics. The click level applies only
   to HC_PRESS_CLICK. Use 0.45 for the original response. A level outside
   (0,1] returns -1 before mutating the host or submitting any report. */
int hc_press_dispatch_tuned(hc_press_host *host, hc_director *director, uint64_t now_ms,
                            double position, const double depths_m[10], const uint8_t strengths[10],
                            double end_force_n, double yield_n, int break_on_yield,
                            uint32_t interval_ms, float click_level, hc_press_submit submit, void *context);
#ifdef __cplusplus
}
#endif
#endif
