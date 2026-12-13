#include "hc.h"
#include <math.h>
#include <string.h>

int hc_press_update(hc_press_state *s, uint64_t now, double position,
                    const uint8_t zones[10], double end_force, double yield_force,
                    int break_on_yield, uint32_t interval_ms) {
    if (!s || !zones || now < s->last_update_ms || !interval_ms ||
        !(position >= 0 && position <= 1) || !isfinite(end_force) || end_force < 0 ||
        !isfinite(yield_force) || yield_force < 0) return -1;
    for (int i = 0; i < 10; ++i) if (zones[i] < 1 || zones[i] > 8) return -1;
    s->last_update_ms = now;
    if (position == 0) s->broken = 0;
    if (break_on_yield && yield_force > 0 && !s->broken &&
        end_force * position * sqrt(position) > yield_force) {
        s->broken = 1;
        s->pending_off = 1;
        return HC_PRESS_CRACK | HC_PRESS_CLICK;
    }
    if (s->reported && now - s->last_report_ms < interval_ms) return 0;
    if (s->pending_off || position == 0 || s->broken) {
        if (!s->active && !s->pending_off) return 0;
        s->active = s->pending_off = 0;
        s->last_report_ms = now;
        s->reported = 1;
        return HC_PRESS_OFF;
    }
    if (s->active && memcmp(s->current, zones, 10) == 0) return 0;
    memcpy(s->current, zones, 10);
    s->active = s->reported = 1;
    s->last_report_ms = now;
    return HC_PRESS_CURVE;
}

static float uniform(uint32_t *state) {
    *state = *state * 1664525u + 1013904223u;
    return (float)(*state >> 8) / 16777216.0f;
}
void hc_init(hc_director *d, uint32_t seed) {
    if (!d) return;
    memset(d, 0, sizeof(*d));
    d->random = seed;
    for (int i = 0; i < HC_BUSES; ++i) d->bus[i] = 1;
}
int hc_gain(hc_director *d, uint32_t bus, float level) {
    if (!d || bus >= HC_BUSES || !(level >= 0 && level <= 2)) return 0;
    d->bus[bus] = level;
    return 1;
}
int hc_fire(hc_director *d, uint32_t kind, float hz, float decay, float level,
            float pan, float duration, float grains) {
    if (!d || kind >= HC_BUSES || !(hz >= 20 && hz <= 500) ||
        !(decay >= .001f && decay <= 5) || !(level >= 0 && level <= 1) ||
        !(pan >= -1 && pan <= 1) || !(duration >= .001f && duration <= 60) ||
        !(grains >= 1 && grains <= 600)) return 0;
    int slot = 0, active = 0;
    float minimum = 1e9f;
    for (int i = 0; i < HC_VOICES; ++i) {
        const hc_voice *v = &d->voices[i];
        float score = -1;
        if (v->age < v->frames) {
            ++active;
            score = v->level * (v->frames - v->age) / v->frames;
        }
        if (score < minimum) { minimum = score; slot = i; }
    }
    if (active == HC_VOICES) ++d->stolen;
    else if ((uint32_t)active + 1 > d->peakVoices) d->peakVoices = (uint32_t)active + 1;
    hc_voice *v = &d->voices[slot];
    memset(v, 0, sizeof(*v));
    v->kind = kind;
    v->frequency = hz;
    v->decay = decay;
    v->level = level;
    v->pan = pan;
    v->grains = grains;
    v->frames = (uint32_t)lroundf(duration * (float)HC_RATE);
    uniform(&d->random);
    v->random = d->random;
    return active == HC_VOICES ? 2 : 1;
}
static float sample(hc_voice *v) {
    const float tau = 6.28318530718f;
    float t = (float)v->age / (float)HC_RATE;
    float phase = tau * t * v->frequency;
    float signal;
    if (v->kind == HC_IMPACT || v->kind == HC_DETENT) {
        signal = expf(-t / v->decay) * (sinf(phase) + .4f*sinf(phase*.5f)) / 1.4f;
    } else {
        /* Excite a damped resonator with stochastic surface grains or periodic contacts. */
        float impulse = 0;
        if (v->kind == HC_ROLL) {
            float period = (float)HC_RATE / v->grains;
            if (fmodf((float)v->age, period) < 1) impulse = .8f + .2f*uniform(&v->random);
        } else {
            float density = v->grains / (float)HC_RATE;
            if (v->kind == HC_FRACTURE) density *= expf(-t/(v->decay*2));
            if (v->age == 0 || uniform(&v->random) < density)
                impulse = .25f + .75f*uniform(&v->random);
        }
        float w = tau * v->frequency / (float)HC_RATE;
        float r = expf(-1 / ((float)HC_RATE * fminf(v->decay, .035f)));
        float next = impulse * sinf(w) + 2*r*cosf(w)*v->resonator - r*r*v->prior;
        v->prior = v->resonator;
        v->resonator = next;
        signal = next / (1 + .5f*fabsf(next));
    }
    float taper = fminf(1, (v->frames - v->age - 1) / 15.f);
    ++v->age;
    return signal * taper * v->level;
}
static int8_t quantize(hc_director *d, float value) {
    if (value == 0) return 0;
    float limited = tanhf(value);
    float a = uniform(&d->random);
    float dither = a - uniform(&d->random);
    return (int8_t)lroundf(fminf(127, fmaxf(-127, limited*127 + dither)));
}
void hc_render(hc_director *d, int8_t *stereo, uint32_t frames) {
    hc_render_scope(d, stereo, NULL, frames);
}
void hc_render_scope(hc_director *d, int8_t *stereo, float *scope, uint32_t frames) {
    if (!d || !stereo) return;
    while (frames--) {
        float left = 0, right = 0;
        for (int i = 0; i < HC_VOICES; ++i) {
            hc_voice *v = &d->voices[i];
            if (v->age >= v->frames) continue;
            float s = sample(v) * d->bus[v->kind];
            left += s * sqrtf(.5f*(1-v->pan));
            right += s * sqrtf(.5f*(1+v->pan));
        }
        if (scope) { *scope++ = tanhf(left); *scope++ = tanhf(right); }
        *stereo++ = quantize(d, left);
        *stereo++ = quantize(d, right);
    }
}
