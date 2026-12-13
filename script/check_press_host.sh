#!/bin/bash
# Build the portable host with a mock receiver. No controller or audio device.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
out="$(mktemp -d "$PWD/build/host-check.XXXXXXXX")"
cleanup() {
    if [[ "$out" == "$PWD"/build/host-check.???????? && ! -L "$out" ]]; then
        rm -f "$out/hc.o" "$out/press.c" "$out/press" "$out/imports.txt"
        rmdir "$out"
    fi
}
trap cleanup EXIT
cc -std=c99 -O2 -Wall -Wextra -Werror -c Runtime/hc.c -o "$out/hc.o"
nm -u "$out/hc.o" >"$out/imports.txt"
if grep -Ei '(alloc|free|mutex|lock|semaphore|pthread|dispatch_|fopen|_write|_open)' "$out/imports.txt"; then
    echo "Unexpected allocation, synchronization or I/O symbol in the haptic runtime" >&2
    exit 1
fi
cat >"$out/press.c" <<'C'
#include <assert.h>
#include <stdio.h>
#include "hc.h"
typedef struct { uint64_t last; unsigned calls,on,off; } transport;
static int receive(void *ctx, uint64_t now, const uint8_t *curve) {
    transport *link = ctx;
    if (link->calls) assert(now-link->last >= 50);
    ++link->calls;
    link->last = now;
    if ((link->calls % 7)==1) return 0;
    if (curve) {
        for (int i=0;i<10;i++) assert(curve[i]>=1 && curve[i]<=8);
        ++link->on;
    } else ++link->off;
    return 1;
}
int main(void) {
    const double travel[10]={0,2e-6,7e-6,16e-6,29e-6,49e-6,75e-6,106e-6,141e-6,180e-6};
    const uint8_t curve[10]={1,1,1,1,2,3,4,5,6,8};
    for (int breaks=0;breaks<2;breaks++) {
        hc_director director;
        hc_init(&director,789);
        hc_press_host host={0};
        transport link={0};
        for (uint64_t t=0;t<120000;t++) {
            const int tick=(int)(t%1200);
            const double position=tick<=500 ? tick/500. : tick<1000 ? (1000-tick)/500. : 0;
            int flags=hc_press_dispatch(&host,&director,t,position,travel,curve,100.,30.,breaks,50,receive,&link);
            assert(flags>=0);
            int8_t scratch[6];
            hc_render(&director,scratch,3);
        }
        assert(link.on==100 && link.off==100 && host.accepted==200 && host.rejected>0);
        assert(host.attempts==link.calls && host.accepted+host.rejected==host.attempts);
        assert(host.fractures==(breaks?100u:0u) && host.clicks==host.fractures);
        assert(!host.state.active && !host.state.pending_off && !host.state.broken);
        printf("%s: %u curves, %u releases, %llu busy, %llu yield clicks\n", breaks?"break":"hold",
               link.on,link.off,(unsigned long long)host.rejected,(unsigned long long)host.clicks);
    }
}
C
cc -std=c99 -O2 -Wall -Wextra -Werror -I Runtime "$out/press.c" "$out/hc.o" -lm -o "$out/press"
"$out/press"
