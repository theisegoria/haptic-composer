# Continuous haptic states

In **Bench**, enable **Continuous states** below the mix controls. Scrub the drive display to see the same interleaved actuator samples that the native CLI renders. Hardware calibration remains open. The standard build has no device or audio output.

## File contract

A `.hapticrules` project uses integer version 2 when `workbench.states` or `workbench.press` is present. Omitting both preserves v1. The optional `states` object contains the following numeric values.

| Field | Meaning | Range |
| --- | --- | --- |
| `duration` | State duration in seconds, including the final 5 ms release | 0.1–60 |
| `bpm`, `heartbeat`, `irregularity` | Heart rate per minute, amplitude and fractional jitter | 30–220, 0–1, 0–0.25 |
| `breaths`, `depth` | Breaths per minute and depth | 4–60, 0–1 |
| `closeness`, `bearing` | Proximity and left-to-right placement | 0–1, −1–1 |
| `gain` | State bus level before master gain | 0–1 |
| `duckDB`, `duckMS` | State attenuation and hold after a non-muted impact | 0–30 dB, 0–1000 ms |

Use `haptic-composer states --out build/States.hapticrules` to create an independent example. Render with `haptic-composer render build/States.hapticrules --out build/States.s8`. The file contains signed 8-bit stereo actuator samples at 3 kHz. Baking a sampled library includes states. Choose a finite sampled export when states are enabled because the editable contact format cannot represent the continuous controller. Events beyond the state duration still finish in full.

## Runtime

Recompile the C99 director with the matching header. The director owns three state slots in addition to its 16 contact voices. Initialise with `hc_init`, then use `hc_director_post_state` to queue parameter changes before the next render call. Calls use a single owner thread. The 32-entry FIFO rejects an update on overflow and increments `stateDrops`. A zero strength releases a slot over 15 output frames. A new heartbeat rate is latched on the next beat. Proximity uses the closeness value as a monotone input to rate and strength. The host supplies all scalars. No physical input or sensor access is required.

Heartbeat timing uses a 48 kHz reference clock. Each 3 kHz output step advances 16 reference ticks. The scheduled instant is kept separately from the output frame that contains it. All controller streams are deterministic for a fixed seed and update sequence.

## Checks

The test suite compares 32, 64, 256 and 480 frame calls with three state channels and 16 simultaneous contacts. The four-second fixture produces identical drive bytes across block sizes. The reference clock test changes from 60 to 140 beats per minute and checks 18 scheduled starts, including the exact tick boundary. Its largest step between adjacent frames was eight signed drive codes. No perceptual threshold is claimed. Separate checks cover FIFO saturation, 150 ms attenuation and recovery, release at 15 frames, directed proximity, invalid inputs and identical repeated bakes.

The optional CTactile validation script decoded 12,000 frames from the finite library example. It also checks the contact fixture and static material press. No physical device was used. The original contact-only preview retained its 4,235 frames byte for byte.

## Compare heartbeat parameters

[Paired calibration](Calibration.md) isolates primary carrier frequency and the secondary pulse gap. A C host can use `hc_render_pulses` with a 40–60 Hz primary carrier and a 0.15–0.35 beat fraction. Invalid parameters leave state and output untouched. Keep the settings constant across a clip. Existing `hc_render` and `hc_render_scope` callers retain 48 Hz and 0.21. No controller response has been measured.
