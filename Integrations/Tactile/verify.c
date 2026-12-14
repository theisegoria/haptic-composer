/* Optional offline compatibility check. No device discovery, connection or playback. */
#include <CTactile/tactile.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int verify_pattern(const char *path, int expected_frames) {
    tactile_pattern *pattern = NULL;
    int status = tactile_pattern_load_file(path, &pattern);
    if (status != 0 || !pattern) {
        fprintf(stderr, "Pattern load failed (%d) for %s\n", status, path);
        return 1;
    }
    int count = tactile_pattern_render(pattern, NULL, NULL, 0);
    if (count < 1 || count > 1800000 || (expected_frames && count != expected_frames)) {
        fprintf(stderr, "Unexpected frame count %d for %s\n", count, path);
        tactile_pattern_free(pattern);
        return 1;
    }
    float *channels = calloc((size_t)count * 2, sizeof(float));
    if (!channels) { tactile_pattern_free(pattern); return 1; }
    int n = tactile_pattern_render(pattern, channels, channels + count, count);
    float left = 0, right = 0;
    int valid = n == count;
    for (int i = 0; i < count && valid; ++i) {
        float a = fabsf(channels[i]), b = fabsf(channels[i + count]);
        if (!(a <= 1 && b <= 1)) valid = 0;
        left = fmaxf(left, a);
        right = fmaxf(right, b);
    }
    free(channels);
    tactile_pattern_free(pattern);
    printf("%s | %d frames | peaks %.4f / %.4f\n", path, count, left, right);
    return !(valid && left > 0 && right > 0);
}

int main(int argc, char **argv) {
    int tuned = argc == 6 && strcmp(argv[5], "--tuned") == 0;
    if (argc != 5 && !tuned) return 2;
    if (verify_pattern(argv[1], tuned ? 12000 : 0) ||
        verify_pattern(argv[2], tuned ? 6603 : 0)) return 1;
    tactile_trigger_effect effect;
    int32_t side = -1;
    int status = tactile_trigger_from_document_file(argv[3], "dial", &effect, &side);
    if (status || side != TACTILE_TRIGGER_RIGHT) {
        fprintf(stderr, "Dial decode failed (%d, side %d)\n", status, (int)side);
        return 1;
    }
    side = -1;
    status = tactile_trigger_from_document_file(argv[4], "press", &effect, &side);
    if (status || side != TACTILE_TRIGGER_RIGHT) {
        fprintf(stderr, "Press decode failed (%d, side %d)\n", status, (int)side);
        return 1;
    }
    puts("Dial and material press decoded by CTactile. No controller used.");
    return 0;
}
