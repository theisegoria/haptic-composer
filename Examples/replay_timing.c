/* Portable C99 host. All tests are offline. Optionally pass the raw stereo
   actuator drive from States.hapticrules with ReleaseBurst.json, followed
   by the copy rendered with a 500 ms contact delay budget. */
#include "hc.h"
#include <stdio.h>
#include <string.h>

enum { frames = 60 * HC_RATE, stop = frames - HC_RATE / 2, burst = stop - HC_RELEASE_FRAMES };
static hc_timed_event events[4096 + 6];
static int8_t reference[2 * frames], drive[2 * frames];
static float trace[2 * frames], scope[2 * frames];

#define CHECK(expr) do { if (!(expr)) { fprintf(stderr,"Check failed at line %d: %s\n",__LINE__,#expr); return 0; } } while (0)

static void states(hc_timed_event *out, unsigned frame) {
    const float rates[] = {90,18,.35f}, levels[] = {.6f,.22f,1};
    for (unsigned i = 0; i < HC_STATES; ++i) {
        out[i].frame = frame;
        out[i].event.type = HC_EVENT_STATE;
        out[i].event.state = (hc_state_event){i,rates[i],frame ? 0 : levels[i],0,0};
    }
}

static void contacts(unsigned count, unsigned release) {
    const unsigned kinds[] = { HC_IMPACT,HC_SLIDE,HC_ROLL,HC_FRACTURE,HC_DETENT,HC_STICK_SLIP };
    states(events,0);
    for (unsigned i = 0; i < count; ++i) {
        hc_timed_event *entry = &events[3+i];
        entry->event.type = HC_EVENT_CONTACT;
        if (count-i <= 64) {
            /* Silent contacts extend the render past the expected stop.
               Any subsequent nonzero drive would reveal a lost release. */
            entry->frame = release;
            entry->event.contact = (hc_contact_event){HC_DETENT,175,.006f,0,0,.5f,1};
        } else {
            unsigned index = i % 64;
            entry->frame = (i/64)*2730 + (index > 32 ? index-32 : 0);
            entry->event.contact = (hc_contact_event){kinds[i%6],65.f+i%256,.032f,
                .1f+.04f*(i%12),.1f*((int)(i%21)-10),.12f,150.f};
        }
    }
    states(events+3+count,release);
}

/* Independent of hc_timeline and the queued contact path. Fire contacts
   directly and advance one frame at a time. */
static int direct(void) {
    hc_director d;
    hc_init(&d,789);
    CHECK(hc_gain(&d,HC_STATE,.7f));
    unsigned index = 0;
    for (unsigned frame = 0; frame < frames; ++frame) {
        while (index < 4102 && events[index].frame == frame) {
            const hc_event *entry = &events[index++].event;
            if (entry->type == HC_EVENT_CONTACT) {
                hc_contact_event c = entry->contact;
                CHECK(hc_fire(&d,c.kind,c.frequency,c.decay,c.level,c.pan,c.duration,c.grains));
            } else {
                hc_state_event s = entry->state;
                CHECK(hc_director_post_state(&d,s.kind,s.rate,s.strength,s.jitter,s.pan));
                hc_render(&d,reference+2*frame,0);
            }
        }
        hc_render_scope(&d,reference+2*frame,trace+2*frame,1);
    }
    CHECK(index == 4102 && d.stolen == 3072);
    for (unsigned i = stop*2; i < frames*2; ++i) CHECK(reference[i] == 0);
    return 1;
}

static int compare(unsigned block, unsigned count, unsigned length, int planned) {
    hc_director d;
    hc_timeline line;
    hc_init(&d,789);
    CHECK(hc_gain(&d,HC_STATE,.7f));
    CHECK(hc_timeline_init(&line,events,count,length,48,.21));
    memset(drive,0x55,sizeof drive);
    memset(scope,0x55,sizeof scope);
    while (line.cursor < length) {
        unsigned n = length-line.cursor;
        if (n > block) n = block;
        CHECK(hc_timeline_render(&line,&d,drive+2*line.cursor,scope+2*line.cursor,n));
    }
    CHECK(line.next == count && line.cursor == length && d.clockTicks == 16 * length);
    CHECK(!d.queued && !d.stateDrops && !d.contactDrops);
    CHECK(d.queuePeak == (planned ? HC_VOICES + HC_STATES : HC_QUEUE_CAPACITY));
    for (unsigned i = 0; i < HC_STATES; ++i) CHECK(!d.states[i].active);
    CHECK(!memcmp(reference,drive,length*2));
    if (planned) {
        CHECK(!line.flushes && !d.stolen);
        CHECK(!memcmp(trace,scope,(4*HC_RATE-HC_RELEASE_FRAMES+HC_RATE/2)*2*sizeof(float)));
        for (unsigned i = 8*HC_RATE; i < length*2; ++i) CHECK(drive[i] == 0);
    } else if (length == frames) {
        CHECK(!memcmp(trace,scope,length*2*sizeof(float)));
        CHECK(line.flushes == 65 && d.stolen == 3072);
    } else CHECK(line.flushes == 1 && d.stolen == 16);
    return 1;
}

static int rejected_requests(void) {
    hc_timeline line;
    hc_director d;
    hc_init(&d,1);
    CHECK(hc_timeline_init(&line,NULL,0,1,48,.21));
    CHECK(!hc_timeline_init(&line,NULL,1,1,48,.21));
    CHECK(!hc_timeline_init(&line,events,1,1,39,.21));
    CHECK(!hc_timeline_init(&line,events,1,1,48,.45));
    hc_timed_event bad[] = {events[0],events[3]};
    bad[0].frame = 1;
    CHECK(!hc_timeline_init(&line,bad,2,1,48,.21));
    CHECK(!hc_timeline_init(&line,bad,2,2,48,.21));
    bad[0].frame = 0;
    bad[1].event.contact.pan = 2;
    CHECK(!hc_timeline_init(&line,bad,2,2,48,.21));
    bad[0].event.state.strength = -1;
    CHECK(!hc_timeline_init(&line,bad,1,2,48,.21));
    bad[0].event.type = 42;
    CHECK(!hc_timeline_init(&line,bad,1,2,48,.21));
    CHECK(line.totalFrames == 1 && line.events == NULL);
    int8_t out[] = {42,42};
    CHECK(!hc_timeline_render(&line,&d,out,NULL,0));
    CHECK(!hc_timeline_render(&line,&d,out,NULL,2));
    CHECK(!hc_timeline_render(&line,&d,NULL,NULL,1));
    CHECK(hc_director_post_state(&d,HC_BREATH,10,0,0,0));
    CHECK(!hc_timeline_render(&line,&d,out,NULL,1));
    CHECK(d.queued == 1 && !d.clockTicks && !line.cursor && out[0] == 42 && out[1] == 42);
    hc_render(&d,out,0);
    CHECK(hc_timeline_render(&line,&d,out,NULL,1));
    CHECK(out[0] == 0 && out[1] == 0 && !hc_timeline_render(&line,&d,out,NULL,1));
    return 1;
}

int main(int argc, char **argv) {
    if (argc > 3) return 2;
    contacts(4096,burst);
    if (!rejected_requests() || !direct()) return 1;
    const unsigned sizes[] = {1,31,32,127,480,4096};
    for (unsigned i = 0; i < sizeof sizes/sizeof sizes[0]; ++i)
        if (!compare(sizes[i],4102,frames,0)) return 1;
    puts("60 s, 4,102 updates, 65 extra drains and 3,072 voice steals. All drive and scope samples matched at six block sizes.");
    if (argc >= 2) {
        enum { length = 13485 };
        FILE *f = fopen(argv[1],"rb");
        if (!f) { perror(argv[1]); return 1; }
        int ok = fread(reference,1,length*2,f) == length*2 && fgetc(f) == EOF && !ferror(f);
        fclose(f);
        if (!ok) { fputs("Expected 26,970 signed actuator bytes.\n",stderr); return 1; }
        contacts(32,4*HC_RATE-HC_RELEASE_FRAMES);
        if (!compare(127,38,length,0)) return 1;
        memcpy(trace,scope,length*2*sizeof(float));
        puts("Matched all 13,485 stereo frames of ReleaseBurst.");
    }
    if (argc == 3) {
        /* Independent schedule. Sixteen contacts occupy every slot until
           the first 0.5 s lifetime expires. Releases stay after the first
           group on the original frame. */
        enum { release = 4*HC_RATE-HC_RELEASE_FRAMES, later = release + HC_RATE/2,
               length = later + HC_RATE/2, second = 2*HC_STATES+HC_VOICES };
        FILE *f = fopen(argv[2],"rb");
        if (!f) { perror(argv[2]); return 1; }
        int ok = fread(reference,1,length*2,f) == length*2 && fgetc(f) == EOF && !ferror(f);
        fclose(f);
        if (!ok || memcmp(reference,drive,2*release)) {
            fputs("Expected 29,970 planned bytes with all values before the release unchanged.\n",stderr);
            return 1;
        }
        unsigned differences = 0;
        for (unsigned i = 2*release; i < 8*HC_RATE; ++i)
            if (reference[i] != drive[i]) ++differences;
        printf("The fixed release contains %u changed quantized values.\n",differences);
        states(events+HC_STATES+HC_VOICES,release);
        for (unsigned i = 0; i < HC_VOICES; ++i) {
            events[second+i] = events[HC_STATES+i];
            events[second+i].frame = later;
        }
        for (unsigned i = 0; i < sizeof sizes/sizeof sizes[0]; ++i)
            if (!compare(sizes[i],38,length,1)) return 1;
        puts("Matched all 14,985 planned stereo frames at six block sizes. No drops, extra drains or voice steals.");
    }
    return 0;
}
