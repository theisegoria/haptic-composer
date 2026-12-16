/* Offline comparison for StickSlip.json and Sample.hapticrules.
   The input is interleaved signed actuator drive. This opens no devices. */
#include "hc.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { frames = 2700, second = 1500 };

static int compare(const int8_t *drive, unsigned block) {
    hc_director director;
    hc_init(&director, 789);
    if (!hc_gain(&director, HC_SLIDE, .75f)) return 0;
    /* Both surfaces have stiffness and loss 0.5 with 2 mm grains.
       A 0.5 kg mass moves at 0.4 m/s. The two pan offsets cancel. */
    const double impulse = 0.5 * 0.4 * 4;
    const float level = (float)pow(impulse / (1 + impulse), 0.6);
    unsigned cursor = 0;
    int8_t actual[2 * 127];
    for (int i = 0; i < 2; ++i) {
        const unsigned end = i == 0 ? second : frames;
        const unsigned kind = i == 0 ? HC_SLIDE : HC_STICK_SLIP;
        if (!hc_director_post_contact(&director, kind, 175, .025f, level, 0, .4f, 200)) return 0;
        while (cursor < end) {
            const unsigned n = block < end - cursor ? block : end - cursor;
            hc_render(&director, actual, n);
            for (unsigned j = 0; j < n * 2; ++j) {
                if (actual[j] != drive[2 * cursor + j]) {
                    fprintf(stderr,"Mismatch at frame %u, channel %u, block size %u.\n",
                            cursor + j/2, j%2, block);
                    return 0;
                }
            }
            cursor += n;
        }
    }
    return !director.stolen && !director.contactDrops;
}

int main(int argc, char **argv) {
    if (argc != 2) { fputs("Supply the rendered StickSlip.s8 file.\n",stderr); return 2; }
    FILE *file = fopen(argv[1],"rb");
    if (!file) { perror(argv[1]); return 1; }
    int8_t drive[frames*2];
    const int valid = fread(drive,1,sizeof drive,file) == sizeof drive && fgetc(file) == EOF && !ferror(file);
    fclose(file);
    if (!valid) { fputs("Expected 5,400 bytes of signed drive.\n",stderr); return 1; }
    if (!memcmp(drive,drive+second*2,1200*2)) {
        fputs("The ordinary and stick-slip slides produced identical drive.\n",stderr);
        return 1;
    }
    const unsigned blocks[] = {1,31,32,127};
    for (size_t i = 0; i < sizeof blocks/sizeof blocks[0]; ++i) {
        if (!compare(drive,blocks[i])) return 1;
    }
    puts("2,700 stereo frames matched at four block sizes.");
    return 0;
}
