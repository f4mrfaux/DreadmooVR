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
