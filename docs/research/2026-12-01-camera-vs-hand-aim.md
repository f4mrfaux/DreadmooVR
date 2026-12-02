# Camera vs hand aim: who owns the view (2026-12-01)

## Symptom

During Run B (session 20261201_193205, `build/run_20261201_193205_runB`), curling and twisting the right wrist turned the
whole view in walking mode. Turning camera lerp off (855a5dd) evened out the per-eye split, but the view still followed the wrist.

## What the log shows

- 19:32:05: M3 set `VR_AimMethod` to 1 while the UI scan was still uncertain at load.
- 19:32:44: when the scan settled, M3 restored it to 2 (right controller), and it stayed 2 for the rest of the run.
- No hook gun or harpoon was in hand during the complaint. Aim was 2 because walking mode used it as its default.

Before this fix, five places in M3 and M2 wrote `VR_AimMethod`:

- M3 gesture UI enter and exit (exit restored 2).
- M3 guard enter and exit (exit restored 2).
- M3 deactivate while guarding (restored 2).
- M3 fishing QTE (1).
- M2 mode transitions (the tuning value, 2; fishing 1).

Each one restored "the configured hand aim" when it finished. So right-hand aim was the resting state in walking mode, even with empty hands.

## Why hand aim moves the view (UEVR source, UEVR-frame checkout)

`src/mods/vr/IXRTrackingSystemHook.cpp:1904-1987`, the controller aim path:

- It builds a sightline from the standing origin through the aim pose:
  - right controller `get_aim_rotation`
  - OpenVR `/actions/default/in/pose`, which the Frame binding maps to `pose/tip`
- With AimInterp on, the result is slerped.
- It writes the view rotation from `rotation_offset * controller_rot` (line 1956).
- It then sets `set_rotation_offset(inverse(flatten(controller_rot)))` (line 1965). This yaw-only offset is meant to cancel the turn for the next frame.
- With `VR_AimModifyPlayerControlRotation=true`, `FFakeStereoRenderingHook.cpp:5043` calls
  `manual_update_control_rotation` (IXRTrackingSystemHook.cpp:836) at view 1 and writes the same aim into the game's control rotation.
- The game camera follows the control rotation. Any frame where the game camera and the offset disagree shows the controller's yaw as a turn of the view.

A wrist twist or curl changes the aim pose's yaw. The tip pose is ahead of the wrist, so its sightline swings with roll and pitch. Head aim
(else branch, line 1981) only calls `recenter_view()`: the controller never enters the view.

## Runtime question (answered)

Every UEVR log since 11-16 reads `Requested runtime: openvr_api`, which is correct for the Steam Frame through SteamVR. This covers:

- m0 and the phase runs
- benchmark_1518 and benchmark_1529
- run_1123_*
- Runs A and B

`Frontend_RequestedRuntime=openxr_loader.dll` in the profile is only the frontend's remembered choice. It was never the runtime used, so there was no
OpenXR to OpenVR switch to undo.

## Reference: how other VR ports split view and hands

These are design conventions, not source citations. Only the UEVR source above was read line by line.

- **Skyrim VR (native) and its hand mods (HIGGS, PLANCK, VRIK):**
  - The HMD always owns the view.
  - Bows, spells and melee aim from the hand's own pose.
  - The view turns only by snap or smooth turn on the thumbstick.
  - Movement direction is a separate option (HMD or controller). Body yaw follows the HMD.
  - No hand gesture ever writes the camera.
- **UEVR profiles:** the common recipe is head aim plus motion-controller attachments (UObjectHook) for weapons. Controller aim is used
  only where the game's hit trace comes from the control rotation and nothing else can redirect it.
- **This mod:**
  - Tools follow the hands through M2's item follow.
  - Only the hook gun's shot depends on the control rotation. It traces from `PlayerController.GetPlayerViewPoint`
    (docs/research/2026-11-17-remaining-hooks.md, `log_gun_aim`).
  - The harpoon fires from the same view ray.

## Decision

The HMD owns the view by default. One function in `m3_gestures.lua` (`apply_aim` / `wanted_aim`) owns `VR_AimMethod` in walking mode and the gesture UIs:

| State | Aim |
|---|---|
| Gesture UI open (dry dock, sluice/dam QTE, water pump, lockpick, interact QTE, crafting, scan uncertain) | 1 head |
| Guard held | 1 head |
| Walking, no tool / melee / other item | 1 head |
| Walking, hook gun or harpoon in hand, no UI, no guard | `cfg.aim_method` (2, right hand) |
| Diving, unknown pawn, no pawn (menus, loading) | 1 head (added after the hostile review: M2's transition write had left these at 2) |
| Fishing, boat | not M3's: M2 (fishing 1) and boatcontrols (helm 0) own it |

The function reads the live value every tick (`vr:get_mod_value`, colon call) and writes only when it differs. A transition write
from M2 is corrected on the next tick.

Correction (2026-12-02): the wrist steering the view was not how UEVR controller aim works. 855a5dd had turned camera
lerp pitch/yaw off; the beta.2-era runs (11-23) had it on. With lerp back on (fc06ab8), the right hand no longer moves the view.

## Not changed in this run (one change per headset test)

Run B stalls: 263 stalls over 70 ms, 7% of the run. 98% of them were M3 `find_class` retries for widget classes that are not loaded, at
about 117 ms each. Each retry is one `find_uobject` miss, which walks the object table and has grown slower since Run A's 23 ms.
Fixed after Run C was set up (same day): M3 no longer looks widget classes up by name. All wanted class names are
registered at load. While any is unknown, one `GetAllWidgetsOfClass(UserWidget)` runs at most every 0.5 s, and each live
widget's class full name is matched against them. A widget can only be open while an instance of its class is live,
so nothing is missed. The cost now shows up as the `discover` perf section in the run report instead of `find_class`.

## Accepted in-world targeting (run_20261202_lerp_on, 2026-12-02)

Bob tested with lerp on and accepted this as working:

- No item in hand: the game's white targeting dot follows the HMD. It selects in-world buttons (checked on the drydock buttons by
  targeting only, not pressing).
- Hook gun out: aim method 2, so right-hand movement moves the dot instead of the head.
- Camera look stays on the head in both cases.

No M3 gesture UI was involved: the log shows no ship-upgrade widget, only the crafting bench (`BP_CraftController_C`,
09:56:58-09:57:51). The crafting bench needs work later. Button presses at the drydock and sluice are still to be refined.
