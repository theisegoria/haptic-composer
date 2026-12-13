# Material press preview

In **Mechanisms**, turn on **Material press**. Pick a material and set the effective radius in mm, indentation per zone in µm and the calibration force in N. The ten rows show the continuous force, requested strength, nearest hardware strength and signed rounding error. These are uncalibrated starting values. Nothing on this screen changes a physical controller.

## Project and export formats

A project with a material press uses the existing JSON document identifier and integer `version` 2. It adds `workbench.press` with the following fields. A project without a press or [continuous states](States.md) still uses version 1. Turning the option off drops the press settings and restores the original manually edited dial. Undo recovers them. The embedded contact-event format is independent and remains at schema 1.

| Field | Meaning |
| --- | --- |
| `kind` | The string `press` |
| `material` | Existing surface ID with modulus in GPa and a Poisson ratio |
| `indenterRadiusM` | Effective radius in metres |
| `travelToDepthM` | Indentation in metres per zone, starting at zero in zone 0 |
| `calibrationForceN` | Force that maps to strength 8 |
| `yieldForceN` | Optional force threshold in newtons |
| `onYield` | `break` or `hold` |

Use `haptic-composer press Examples/Sample.hapticrules --material wood` to inspect a stock preview, or `haptic-composer press path/to/edited.hapticrules` for the saved settings. The `trigger` command and library export write the static ten-zone strengths as a schema 1 Tactile effect. The exported static effect cannot by itself simulate a changing press.

## Host processing

To create a new v2 project from a v1 file, run `haptic-composer press Examples/Sample.hapticrules --material wood --out build/Press.hapticrules`. The output path must be unused. The original file is preserved. The zone report goes to standard output.

With indentation d and radius R, the rigid sphere approximation uses F = 4 E √R d¹·⁵ / (3 (1 − ν²)). E is in pascals. Clamp 8 F / calibrationForceN to 0…8, then round to the nearest supported strength in 1…8. Residual is compiled minus requested strength. A fully released mechanism sends an independent off state.

Initialise one zeroed `hc_press_state` per contact. Call `hc_press_update` with monotonic milliseconds, a normalised position, a ten-byte strength array, the zone-nine force and a yield policy. Pass zero force threshold to disable yielding. Poll until the off state is delivered. The host consumes returned flags and submits any controller reports through its own adapter. Identical reports are coalesced. A 50 ms minimum interval is an initial offline setting. Respect the device's actual limit if longer.

A breaking press emits fracture and detent flags once, then requests off on the next eligible update. Release rearms it. A held press caps the force at yield without emitting a break. The C state machine uses caller-owned storage and does no device I/O. Real controller calibration and transport timing remain open.

## Compare settings

[Paired calibration](Calibration.md) compares two material force scales and two isolated detent levels. A host can call `hc_fire_yield_click` once on `HC_PRESS_CLICK`. It affects the haptic stream only. A host still needs its own verified implementation of adaptive-trigger switching and release.
