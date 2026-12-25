#include "hc.h"
#include <math.h>
#include <string.h>

static double depth_fraction(double position, const double *depths) {
    if (!(position >= 0 && position <= 1)) return -1;
    if (!depths) return position;
    if (depths[0] != 0 || !(depths[9] > 0 && depths[9] <= .09)) return -1;
    for (int i=1; i<10; ++i)
        if (!(depths[i] >= depths[i-1]) || !isfinite(depths[i])) return -1;
    double x = position*9.;
    int zone = (int)x;
    if (zone == 9) return 1.;
    double d = depths[zone]+(depths[zone+1]-depths[zone])*(x-zone);
    return d/depths[9];
}

double hc_press_fraction(double position, const double depths[10]) {
    const double fraction = depth_fraction(position, depths);
    return fraction < 0 ? -1 : fraction * sqrt(fraction);
}

static int press_event(hc_press_state *s, uint64_t now, double position, double depth,
                    const uint8_t zones[10], double end_force, double yield_force,
                    int break_on_yield, uint32_t interval_ms) {
    if (!s || !zones || now < s->last_update_ms || !interval_ms ||
        !(position >= 0 && position <= 1) || !isfinite(end_force) || end_force < 0 ||
        !isfinite(yield_force) || yield_force < 0) return -1;
    for (int i = 0; i < 10; ++i) if (zones[i] < 1 || zones[i] > 8) return -1;
    s->last_update_ms = now;
    if (position == 0) {
        s->broken = 0;
        /* Latch even a one-tick release before the rate limiter. A new
           identical press cannot coalesce across this edge. */
        if (s->active) s->pending_off = 1;
    }
    if (break_on_yield && yield_force > 0 && !s->broken && !s->pending_off &&
        end_force * depth * sqrt(depth) > yield_force) {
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

int hc_press_update(hc_press_state *s, uint64_t now, double position,
                    const uint8_t zones[10], double end_force, double yield_force,
                    int break_on_yield, uint32_t interval_ms) {
    return press_event(s,now,position,position,zones,end_force,yield_force,break_on_yield,interval_ms);
}

int hc_press_predict(hc_press_state *s, uint64_t now, double position,
                     const double depths[10], const uint8_t zones[10],
                     double end_force, double yield_force, int breaks, uint32_t interval) {
    if (breaks!=0 && breaks!=1) return -1;
    double depth = depth_fraction(position,depths);
    if (depth<0) return -1;
    return press_event(s,now,position,depth,zones,end_force,yield_force,breaks,interval);
}

int hc_press_dispatch(hc_press_host *host, hc_director *director, uint64_t now,
                      double position, const double depths[10], const uint8_t zones[10],
                      double end_force, double yield_force, int breaks, uint32_t interval,
                      hc_press_submit submit, void *context) {
    return hc_press_dispatch_tuned(host,director,now,position,depths,zones,end_force,
                                   yield_force,breaks,interval,.45f,submit,context);
}

int hc_press_dispatch_tuned(hc_press_host *host, hc_director *director, uint64_t now,
                            double position, const double depths[10], const uint8_t zones[10],
                            double end_force, double yield_force, int breaks, uint32_t interval,
                            float click_level, hc_press_submit submit, void *context) {
    if (!host || !director || !submit || (breaks!=0 && breaks!=1)
        || !(click_level>0 && click_level<=1)) return -1;
    hc_press_state next=host->state;
    int flags=hc_press_predict(&next,now,position,depths,zones,end_force,yield_force,breaks,interval);
    if (flags<0) return -1;
    if (flags & (HC_PRESS_CURVE | HC_PRESS_OFF)) {
        ++host->attempts;
        if (submit(context,now,(flags&HC_PRESS_OFF)?NULL:next.current)!=1) {
            ++host->rejected;
            next.active=host->state.active;
            if (flags&HC_PRESS_OFF) next.pending_off=1;
            memcpy(next.current,host->state.current,10);
            host->state=next;
            return HC_PRESS_BUSY;
        }
        ++host->accepted;
    }
    host->state=next;
    if (flags & HC_PRESS_CRACK) {
        hc_fire(director,HC_FRACTURE,145.f,.022f,.6f,0,.085f,225.f);
        ++host->fractures;
    }
    if (flags & HC_PRESS_CLICK) {
        hc_fire_yield_click(director,click_level);
        ++host->clicks;
    }
    return flags;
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
    for (int i = 0; i < HC_STATES; ++i) d->states[i].random = seed ^ (0x9e3779b9u * (i+1u));
    d->stateGain = 1;
    hc_state_duck(d, 6, 150);
}
int hc_state_duck(hc_director *d, float db, float ms) {
    if (!d || !(db >= 0 && db <= 30 && ms >= 0 && ms <= 1000)) return 0;
    d->duckGain = powf(10, -db/20);
    d->duckFrames = (uint32_t)lroundf(ms*3);
    return 1;
}
int hc_director_proximity_curve(hc_director *d, const float *rate, const float *strength) {
    if (!d || !rate != !strength) return 0;
    if (!rate) { d->proximityCurve = 0; return 1; }
    for (int i = 0; i < HC_CURVE_POINTS; ++i) {
        if (!(rate[i] >= .25f && rate[i] <= 12) || !(strength[i] >= 0 && strength[i] <= 1)) return 0;
        if (i && (rate[i] < rate[i-1] || strength[i] < strength[i-1])) return 0;
    }
    memcpy(d->proximityRate, rate, sizeof d->proximityRate);
    memcpy(d->proximityStrength, strength, sizeof d->proximityStrength);
    d->proximityCurve = 1;
    return 1;
}
static float curve_value(const float *table, float closeness) {
    float x = closeness * (HC_CURVE_POINTS-1);
    int i = (int)x;
    if (i >= HC_CURVE_POINTS-1) return table[HC_CURVE_POINTS-1];
    return table[i] + (table[i+1]-table[i])*(x-(float)i);
}
static int state_valid(uint32_t kind, float rate, float strength, float jitter, float pan) {
    if (kind >= HC_STATES || !(pan >= -1 && pan <= 1) ||
        !(strength >= 0 && strength <= 1) || !(jitter >= 0 && jitter <= .25f)) return 0;
    if ((kind == HC_HEARTBEAT && !(rate >= 30 && rate <= 220)) ||
        (kind == HC_BREATH && !(rate >= 4 && rate <= 60)) ||
        (kind == HC_PROXIMITY && !(rate >= 0 && rate <= 1))) return 0;
    return 1;
}
int hc_director_post_state(hc_director *d, uint32_t kind, float rate,
                           float strength, float jitter, float pan) {
    if (!d || !state_valid(kind,rate,strength,jitter,pan)) return 0;
    if (d->queued == HC_QUEUE_CAPACITY) { ++d->stateDrops; return 0; }
    hc_event *slot = d->queue + (d->readIndex+d->queued) % HC_QUEUE_CAPACITY;
    memset(slot, 0, sizeof *slot);
    slot->type = HC_EVENT_STATE;
    slot->state = (hc_state_event){kind,rate,strength,jitter,pan};
    if (++d->queued > d->queuePeak) d->queuePeak = d->queued;
    return 1;
}
static int contact_valid(uint32_t kind, float hz, float decay, float level,
                         float pan, float duration, float grains) {
    return (kind < HC_STATE || kind == HC_STICK_SLIP) &&
        hz >= 20 && hz <= 500 && decay >= .001f && decay <= 5 &&
        level >= 0 && level <= 1 && pan >= -1 && pan <= 1 &&
        duration >= .001f && duration <= 60 && grains >= 1 && grains <= 600;
}
int hc_director_post_contact(hc_director *d, uint32_t kind, float hz, float decay, float level,
                             float pan, float duration, float grains) {
    if (!d || !contact_valid(kind,hz,decay,level,pan,duration,grains)) return 0;
    if (d->queued == HC_QUEUE_CAPACITY) { ++d->contactDrops; return 0; }
    hc_event *slot = d->queue + (d->readIndex+d->queued) % HC_QUEUE_CAPACITY;
    memset(slot, 0, sizeof *slot);
    slot->type = HC_EVENT_CONTACT;
    slot->contact = (hc_contact_event){kind,hz,decay,level,pan,duration,grains};
    if (++d->queued > d->queuePeak) d->queuePeak = d->queued;
    return 1;
}
static void receive_events(hc_director *d) {
    while (d->queued) {
        const hc_event *entry = d->queue + d->readIndex;
        d->readIndex = (d->readIndex+1) % HC_QUEUE_CAPACITY;
        --d->queued;
        if (entry->type == HC_EVENT_CONTACT) {
            const hc_contact_event c = entry->contact;
            hc_fire(d, c.kind, c.frequency, c.decay, c.level, c.pan, c.duration, c.grains);
            continue;
        }
        hc_state_event event = entry->state;
        hc_state_voice *v = d->states+event.kind;
        if (event.strength == 0) {
            if (v->active && !v->releaseFrames) v->releaseFrames = HC_RELEASE_FRAMES;
            continue;
        }
        if (!v->active) { v->ticks = v->period = 0; v->filtered = v->envelope = 0; }
        v->params = event;
        v->releaseFrames = 0;
        v->active = 1;
    }
}
static float transient(float seconds, float span, float frequency) {
    if (seconds < 0 || seconds >= span) return 0;
    float u = 1-seconds/span;
    return u*u*sinf(6.28318530718f*seconds*frequency);
}
static float state_sample(hc_director *d, hc_state_voice *v, float primary_hz, double gap_fraction) {
    hc_state_event e = v->params;
    /* Deliver on the first drive frame at or after the rounded reference
       tick. Retain the fractional remainder to avoid long-run phase drift. */
    if (v->ticks + 0.5 > v->period) {
        v->ticks -= v->period;
        if (e.kind == HC_HEARTBEAT) {
            d->heartbeatTick = (uint64_t)llround((double)d->clockTicks-v->ticks);
            ++d->heartbeatCount;
            v->period = (2880000.0/e.rate)*(1 + e.jitter*(2*uniform(&v->random)-1));
        } else if (e.kind == HC_BREATH) v->period = 2880000.0/e.rate;
        else if (d->proximityCurve) v->period = 48000.0/curve_value(d->proximityRate, e.rate);
        else v->period = 48000.0/(0.5 + 5.5*e.rate);
    }
    float t = fmaxf(0,(float)(v->ticks/48000.0));
    float value = 0;
    if (e.kind == HC_HEARTBEAT) {
        value = transient(t,.055f,primary_hz) + .62f*transient(t-(float)(gap_fraction*v->period/48000.0),.045f,55);
    } else if (e.kind == HC_BREATH) {
        float phase = (float)(v->ticks/v->period);
        float swell = phase < .4f ? phase/.4f : (1-phase)/.6f;
        v->filtered += .26f*((2*uniform(&v->random)-1)-v->filtered);
        value = v->filtered*swell*swell;
    } else {
        value = (d->proximityCurve ? curve_value(d->proximityStrength, e.rate) : e.rate) * transient(t, .070f, 84);
    }
    v->ticks += 16;
    if (v->releaseFrames) {
        --v->releaseFrames;
        v->envelope = e.strength * (float)v->releaseFrames / (float)HC_RELEASE_FRAMES;
        if (!v->releaseFrames) v->active = 0;
    } else v->envelope = e.strength;
    return value*v->envelope;
}
int hc_gain(hc_director *d, uint32_t bus, float level) {
    if (!d || bus >= HC_BUSES || !(level >= 0 && level <= 2)) return 0;
    d->bus[bus] = level;
    return 1;
}
static uint32_t contact_bus(uint32_t kind) {
    return kind == HC_STICK_SLIP ? HC_SLIDE : kind;
}
int hc_fire(hc_director *d, uint32_t kind, float hz, float decay, float level,
            float pan, float duration, float grains) {
    if (!d || !contact_valid(kind,hz,decay,level,pan,duration,grains)) return 0;
    if (kind == HC_IMPACT && level > 0 && d->bus[HC_IMPACT] > 0) d->duckLeft = d->duckFrames;
    int slot = 0, active = 0;
    float minimum = 1e9f;
    for (int i = 0; i < HC_VOICES; ++i) {
        const hc_voice *v = &d->voices[i];
        float score = -1;
        if (v->age < v->frames) {
            ++active;
            /* A gain can change while a voice is playing. Rank the signal
               reaching the actuator at admission, including muted buses. */
            score = v->level * d->bus[contact_bus(v->kind)] * (v->frames - v->age) / v->frames;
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
        if (v->kind == HC_STICK_SLIP) {
            /* Build strain over four grains, then release it as a short burst.
               Derive phase from absolute voice age so block splits cannot
               restart a burst. A minimum 20-sample cycle separates releases. */
            float period = fmaxf(20.f, 4.f * (float)HC_RATE / v->grains);
            float age = fmodf((float)v->age, period);
            if (age < 1.f) impulse = 1.f;
            else if (age < fminf(16.f, .25f * period))
                impulse = .45f * expf(-age * .2f) * (2.f * uniform(&v->random) - 1.f);
        } else if (v->kind == HC_ROLL) {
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
    (void)hc_render_pulses(d, stereo, scope, frames, 48, .21);
}
int hc_fire_yield_click(hc_director *d, float strength) {
    if (!(strength > 0 && strength <= 1)) return 0;
    return hc_fire(d, HC_DETENT, 175.f, .006f, strength, 0, .03f, 1);
}
static int pulses_valid(float primary_hz, double gap_fraction) {
    return primary_hz >= 40 && primary_hz <= 60 && gap_fraction >= .15 && gap_fraction <= .35;
}
int hc_render_pulses(hc_director *d, int8_t *stereo, float *scope, uint32_t frames,
                     float primary_hz, double gap_fraction) {
    if (!d || !stereo || !pulses_valid(primary_hz,gap_fraction)) return 0;
    receive_events(d);
    while (frames--) {
        float left = 0, right = 0;
        for (int i = 0; i < HC_VOICES; ++i) {
            hc_voice *v = &d->voices[i];
            if (v->age >= v->frames) continue;
            uint32_t bus = contact_bus(v->kind);
            float s = sample(v) * d->bus[bus];
            left += s * sqrtf(.5f*(1-v->pan));
            right += s * sqrtf(.5f*(1+v->pan));
        }
        d->stateGain = d->bus[HC_STATE] * (d->duckLeft ? d->duckGain : 1);
        if (d->duckLeft) --d->duckLeft;
        for (int i=0; i<HC_STATES; ++i) {
            hc_state_voice *v = d->states+i;
            if (!v->active) continue;
            float s = state_sample(d,v,primary_hz,gap_fraction) * d->stateGain;
            left += s * sqrtf(.5f*(1-v->params.pan));
            right += s * sqrtf(.5f*(1+v->params.pan));
        }
        d->clockTicks += 16;
        if (scope) { *scope++ = tanhf(left); *scope++ = tanhf(right); }
        *stereo++ = quantize(d, left);
        *stereo++ = quantize(d, right);
    }
    return 1;
}

int hc_timeline_init(hc_timeline *line, const hc_timed_event *events, uint32_t count,
                     uint32_t total_frames, float primary_hz, double gap_fraction) {
    if (!line || (!events && count) || !total_frames || !pulses_valid(primary_hz,gap_fraction)) return 0;
    for (uint32_t i = 0; i < count; ++i) {
        if (events[i].frame >= total_frames || (i && events[i].frame < events[i-1].frame)) return 0;
        const hc_event *event = &events[i].event;
        if (event->type == HC_EVENT_STATE) {
            const hc_state_event *s = &event->state;
            if (!state_valid(s->kind,s->rate,s->strength,s->jitter,s->pan)) return 0;
        } else if (event->type == HC_EVENT_CONTACT) {
            const hc_contact_event *c = &event->contact;
            if (!contact_valid(c->kind,c->frequency,c->decay,c->level,c->pan,c->duration,c->grains)) return 0;
        } else return 0;
    }
    *line = (hc_timeline){events,count,total_frames,0,0,0,primary_hz,gap_fraction};
    return 1;
}

int hc_timeline_render(hc_timeline *line, hc_director *d, int8_t *stereo, float *scope, uint32_t frames) {
    if (!line || !d || !stereo || d->queued || !frames || line->cursor > line->totalFrames ||
        frames > line->totalFrames - line->cursor || line->next > line->count ||
        (line->count && !line->events) || !pulses_valid(line->primaryHz,line->gapFraction)) return 0;
    const uint32_t end = line->cursor + frames;
    while (line->cursor < end) {
        while (line->next < line->count && line->events[line->next].frame == line->cursor) {
            /* Drain in order without consuming a sample, even if the next
               entry is a state release at the end of a contact burst. */
            if (d->queued == HC_QUEUE_CAPACITY) {
                receive_events(d);
                ++line->flushes;
            }
            const hc_event *event = &line->events[line->next].event;
            if (event->type == HC_EVENT_STATE) {
                const hc_state_event *s = &event->state;
                if (!hc_director_post_state(d,s->kind,s->rate,s->strength,s->jitter,s->pan)) return 0;
            } else {
                const hc_contact_event *c = &event->contact;
                if (!hc_director_post_contact(d,c->kind,c->frequency,c->decay,c->level,c->pan,c->duration,c->grains))
                    return 0;
            }
            ++line->next;
        }
        uint32_t stop = end;
        if (line->next < line->count && line->events[line->next].frame < stop)
            stop = line->events[line->next].frame;
        if (stop <= line->cursor) return 0;
        const uint32_t span = stop - line->cursor;
        if (!hc_render_pulses(d,stereo,scope,span,line->primaryHz,line->gapFraction)) return 0;
        stereo += (size_t)span * 2;
        if (scope) scope += (size_t)span * 2;
        line->cursor = stop;
    }
    return 1;
}
