# Refactor audit: src/ since v1.0.0-beta.2 (2026-12-01)

I read every src/ change since `v1.0.0-beta.2`. That covers 8 files, +1,323 / -327 lines. The bulk is in `m3_gestures.lua` (+979) and `m2_arms.lua` (326 lines changed).

I read all of `m3_gestures.lua` (2,160 lines) and all of M2's diff since beta.2.

## Verdict

The aim regression is real. It is already fixed in 2016a85 and c5f4b50:

- **What broke:** after beta.2, five places wrote `VR_AimMethod`. Each one restored the configured hand aim (2) when it finished, so walking with empty hands ran on controller aim and the wrist turned the view.
- **What owns it now:** one function in M3, `apply_aim` / `wanted_aim`. Head aim is the default; the hook gun and harpoon get hand aim. See `2026-12-01-camera-vs-hand-aim.md`.

Beyond that, I found no other behaviour regression in the code. The "slop" is duplication, plus code that can never run:

| # | Where | Finding | Kind |
|---|---|---|---|
| 1 | m3 `step_fishing` top, `step` top | Each copies the 1 s config reload and the `enabled` check. The tick already runs `refresh_cfg()` and returns when disabled, before calling either one, with the same `clock`. Both copies are unreachable, including `step_fishing`'s whole disabled branch. | dead code |
| 2 | m3 `is_dam_qte_open`, `is_ship_upgrade_ui_open`, `is_extra_ui_widget_open` | Three copies of one widget scan, line for line. The first two keep their state in loose locals plus `ui_scan` fields. | duplication |
| 3 | m2 `boat_hand_anchor_offsets` | Nothing writes this table any more. Since b57ee59/1cb9ccb the helm always uses the direct socket pin, and the controller-offset route that filled it was deleted. It is only ever reset to `{}` or tested for emptiness. | dead state |

## Refactors done (behaviour-preserving, one commit each, tests green)

1. Delete the unreachable config reload and disabled branches (finding 1).
2. Route the dam and ship-upgrade scans through `is_extra_ui_widget_open` (finding 2). The scan logic, the 0.25 s cadence and the return values are unchanged. This also frees two of M3's 200 Lua locals.
3. Drop `boat_hand_anchor_offsets` (finding 3).

## Not changed: these change behaviour, so Bob decides

- **A. Stereo callback diagnostics (M2).** A read-only trace logs one line per second for the whole session. It is useful while chasing jitter, but otherwise it is log noise. Options: keep it, or put it behind a tuning flag.
- **B. Fishing QTE aim write (M3 `step_fishing`).** It writes `VR_AimMethod=1` directly, outside `apply_aim`. M2 already writes 1 for fishing, so the write is redundant but harmless. Routing it through `apply_aim` would make `apply_aim` the only aim writer in M3.
- **C. `step_guard` reads `raw_pose`, not `validated_pose`.** The guard can trigger from a stale or lost-tracking pose. Switching to the validated pose matches every other gesture, but it changes when the guard fires.
- **D. Wrist moving the view.** Bob: beta.2 had hand aim for the gun and head aim for the camera. Compared with beta.2-era runs (run_1123_0052, run_1123_1912) and Run A:
  - Same UEVR build (4ee5c6b, 1.05+195), same Frame binding (unchanged since 11-16, aim pose = `pose/tip`), and `VR_AimMethod=2` in walking then too.
  - The UEVR config of run_1123_1912 and Run A is byte-identical apart from the frontend runtime line.
  - The only UEVR difference in Run B, where the wrist complaint was logged: `VR_LerpCameraPitch/Yaw` went from true to false (855a5dd). That commit called this "the beta.2 setting", which was wrong.
  - The `hook aim` telemetry can't settle it: it reads the game view point, which follows the controller under aim 2 in both eras (166 of 183 samples within 5 degrees on 11-23). It doesn't show what the headset rendered.
  - Next test: one change, lerp pitch/yaw back on, with the game closed.
