# Camera jitter feedback and HMD smoothing decision

Date: 2026-11-20

## Feedback

A viewer described the captured VR footage as laggy, with judder during movement that could become tiring. The developer's reply notes that the clip is an OBS capture and that motion looks smoother in the headset. Remaining interaction roughness, especially helm control, is a separate issue from headset camera motion.

## Source review

- DreadmoorVR does not currently filter or smooth the tracked HMD pose. UEVR owns the stereo view calculation and applies camera offsets; this project sets positional offsets and aim/movement modes.
- Boat steering has its own 80 ms input smoothing (`boat_steer_smoothing_s`). That filter applies to the steering gesture input, not to the camera or HMD.
- The boat code also aligns the copied visual body to the game's first-person camera. That affects the rendered avatar, not the tracked headset view.
- The current boat camera offset is user-tuned and has changed during prior headset passes. It should not be altered in response to a report about motion judder alone.

## UEVR preset adjustment

UEVR exposes `VR_LerpCameraPitch`, `VR_LerpCameraYaw`, `VR_LerpCameraRoll`, and
`VR_LerpCameraSpeed`. Its stereo-view hook interpolates the game's base view rotation before
applying the headset pose. This is distinct from filtering the tracked HMD pose itself.

The shipped `profile/config.txt` now enables pitch and yaw interpolation, leaves roll disabled,
and sets speed to `8.0` as a conservative starting point. It leaves the headset's live pose path
untouched. This may soften camera rotation driven by the game, but it cannot repair dropped frames
or OBS capture cadence and may add lag to the game's base view rotation. It is a test preset, not a
validated comfort fix.

Do not add a low-pass filter to HMD rotation or translation. It would delay the view behind
physical head movement. Do not describe controller/steering smoothing as camera smoothing.

The useful next diagnostic is a matched headset-versus-capture comparison: record the headset runtime's presented/reprojected frame timing alongside OBS output while repeating the same short head turns and walking movement. If the headset is smooth but OBS judders, address capture cadence/encoding. If both judder, inspect application and runtime frame timing before touching the HMD pose path. Any future camera change must preserve direct HMD tracking and be validated in-headset for latency and comfort.

## Status

No Lua camera code or camera offsets were changed. The UEVR profile now has a reversible base-view
rotation smoothing preset; the reported judder is not claimed fixed until it is checked in-headset.

## 2026-11-20 evening: avatar smoothing and camera fixes

- **Rendered hands:** M2 now runs a One Euro filter (`lib/smooth.lua`; min 4 Hz, beta 4 per m/s,
  tunable as `hand_smooth_min_hz` / `hand_smooth_beta`, 0 = off) on the hand targets after UObjectHook
  writes the raw pose each frame, so it cannot drift. About 40 ms of smoothing at rest, under 20 ms at
  1.5 m/s. Gestures (M3) and the HMD view still read raw poses. Walking only; the helm pins the hands.
- **Helm body hop:** the body-to-camera follow had a 1 cm deadband, so the body sat still and then
  jumped a centimetre. It now follows continuously.
- **Helm camera trailing the boat:** `FirstPersonSpringArm` lag, rotation lag and collision probe are
  switched off in first-person helm and restored on exit; the game's values are logged as
  `boat helm spring arm (game values): ...`. Whether lag was actually enabled is confirmed by that line.
- **Fishing headless torso:** `BP_FishingController` puts its camera on a spring arm at the fisherman
  body's `head` socket and hides only `head` (`HideBoneByName('head')`, L224B). The walking eye offset
  (-12 cm) put the eye behind the neck. Fishing now uses `fishing_camera_forward = 4` and M2 also hides
  `neck_01` on `GG_FishermanMix`.
