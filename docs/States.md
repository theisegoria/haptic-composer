# Continuous haptic states

In **Bench**, enable **Continuous states** below the mix controls. Scrub the drive display to see the same interleaved actuator samples that the native CLI renders. Hardware calibration remains open. The standard build has no device or audio output.

## File contract

A `.hapticrules` project uses integer version 2 when `workbench.states`, `workbench.press` or a [rule tag](Engine.md#edit-the-bench) is present. Omitting all three preserves v1. The optional `states` object contains the following numeric values.

| Field | Meaning | Range |
| --- | --- | --- |
| `duration` | State duration in seconds, including the final 5 ms release | 0.1–60 |
| `bpm`, `heartbeat`, `irregularity` | Heart rate per minute, amplitude and fractional jitter | 30–220, 0–1, 0–0.25 |
| `heartbeatCarrierHz`, `pulseGapFraction` | Optional primary frequency and time to the second pulse, as a fraction of the beat | 40–60 Hz, 0.15–0.35 beats |
| `breaths`, `depth` | Breaths per minute and depth | 4–60, 0–1 |
| `closeness`, `bearing` | Proximity and left-to-right placement | 0–1, −1–1 |
| `gain` | State bus level before master gain | 0–1 |
| `duckDB`, `duckMS` | State attenuation and hold after a non-muted impact | 0–30 dB, 0–1000 ms |
| `proximityCurve` | Optional object with `rateHz` and `strength`, five values each | 0.25–12 pulses per second, 0–1 |

Use `haptic-composer states --out build/States.hapticrules` to create an independent example. Render with `haptic-composer render build/States.hapticrules --out build/States.s8`. The file contains signed 8-bit stereo actuator samples at 3 kHz. Baking a sampled library includes states. Choose a finite sampled export when states are enabled because the editable contact format cannot represent the continuous controller. Events beyond the state duration still finish in full.

## Proximity curves

Without `proximityCurve`, closeness c gives 0.5 + 5.5 c pulses per second at strength c. Documents and exports made with this fixed mapping keep their bytes. In **Bench → Continuous states → Proximity**, turn on **Custom curve** to edit two tables. Each has five points at 0, 25, 50, 75 and 100 percent closeness. The director interpolates linearly between them. A slider stops at its neighbours, so a table never decreases. Equal neighbours hold a value flat. **Reset Curve** restores tables that sample the fixed mapping. Turning the option off removes the field.

```sh
haptic-composer states --proximity-rates 1,2,4,8,12 --proximity-strengths 0.2,0.4,0.6,0.8,1 \
  --out build/Curve.hapticrules
haptic-composer states build/Curve.hapticrules --proximity-curve fixed --out build/Fixed.hapticrules
```

Supplying one table keeps the other at its saved or default values. The command copies an existing project when a path precedes the options. If the source keeps history, the copy retains its links and records the change as one undoable edit. New and plain projects stay plain. Use [history extract](STUDIO_PROJECT.md) to remove private undo data before sharing.

Readers reject a table with a missing point, a decrease or a value out of range. The drive export, sampled library and [profile batch](Profiles.md) all render with the saved tables. A proximity entry in a profile index then ends its summary with `Custom proximity curve.`

A C host copies the same ten numbers with `hc_director_proximity_curve`. Two NULL tables restore the fixed mapping. A changed rate applies from the next pulse. Invalid tables return 0 and leave the director untouched.

## Runtime

For a finite clip, the [event timeline](Engine.md#review-event-timing) schedules both contacts and state changes. The offline bench uses this path to preserve the 15-frame release even when a burst fills the queue at the release frame.

Recompile the C99 director with the matching header. The director owns three state slots in addition to its 16 contact voices. Initialise with `hc_init`, then use `hc_director_post_state` to queue parameter changes before the next render call. Calls use a single owner thread. The 32-entry FIFO rejects an update on overflow and increments `stateDrops`. A zero strength releases a slot over 15 output frames. A new heartbeat rate is latched on the next beat. Proximity uses the closeness value as a monotone input to rate and strength, through the fixed mapping or the current tables. The host supplies all scalars. No physical input or sensor access is required.

Contacts can use the same FIFO. `hc_director_post_contact` takes the arguments of `hc_fire` and queues the contact behind earlier state updates. The next render call applies every entry in post order before its first frame. Admission, voice stealing and impact ducking then behave as if `hc_fire` ran at that point. A full queue rejects the contact and increments `contactDrops`. Invalid input returns 0 without counting a drop. `queuePeak` records the largest occupancy. A render call of zero frames drains the queue without advancing time. `hc_fire` still acts immediately, ahead of anything queued, so use one path per host to keep a single order. The offline bench posts its contacts through this queue.

Heartbeat timing uses a 48 kHz reference clock. Each 3 kHz output step advances 16 reference ticks. The scheduled instant is kept separately from the output frame that contains it. All controller streams are deterministic for a fixed seed and update sequence.

## Checks

The test suite compares 32, 64, 256 and 480 frame calls with three state channels and 16 simultaneous contacts. The four-second fixture produces identical drive bytes across block sizes. The reference clock test changes from 60 to 140 beats per minute and checks 18 scheduled starts, including the exact tick boundary. Its largest step between adjacent frames was eight signed drive codes. No perceptual threshold is claimed. Curve checks compare default tables with the fixed mapping at all five points, sweep an edited curve over 21 closeness values, reject eight malformed tables and repeat the block-size comparison. Queue checks compare queued contacts with direct fires byte for byte at four block sizes, interleave 32 contact and state entries, count three rejected posts and wrap the ring three times. A bake of 100 contacts, 80 of them simultaneous, matches direct firing. Separate checks cover FIFO saturation, 150 ms attenuation and recovery, release at 15 frames, directed proximity, invalid inputs and identical repeated bakes.

The optional CTactile validation script decoded 12,000 frames from the finite library example. It also checks the contact fixture and static material press. No physical device was used. The original contact-only preview retained its 4,235 frames byte for byte.

## Compare heartbeat parameters

Use **Bench → Continuous states → Heartbeat** to edit the carrier and pulse gap. The gap readout shows the equivalent milliseconds at the selected rate before jitter. **Reset Pulse Shape** restores 48 Hz and 0.21 of a beat and removes both optional fields. Use `states --carrier-hz 54 --gap-fraction 0.18 --out build/Pulse.hapticrules` to author them from the CLI. The bench, sampled export and profile batch use the same settings. A profile requested at another BPM keeps the fraction and scales the gap in milliseconds.

[Paired calibration](Calibration.md) isolates primary carrier frequency and the secondary pulse gap. A C host can use `hc_render_pulses` with a 40–60 Hz primary carrier and a 0.15–0.35 beat fraction. Invalid parameters leave state and output untouched. Keep the settings constant across a clip. Existing `hc_render` and `hc_render_scope` callers retain 48 Hz and 0.21. No controller response has been measured.
