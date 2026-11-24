# 2026-11-24 New Game intro stereo investigation

## Scope and evidence

Inspected installed Dreadmoor Steam build `26869195` with local read-only REA scripts. Unreal MCP
0.6.0 is registered in the host Codex config and a live read-only search succeeded. The Editor is
open on `/Temp/Untitled_1` (146 actors, transient); it cannot inspect the shipped game's cooked
Blueprints. Game-specific findings below come from `artifacts/build-26869195/`, not live editor
graphs.

## Symptom boundary

User confirmed the splash and main menu render correctly; the right-eye failure begins when starting
a new game. The menu media widgets `FMS_DVE_Intro` and `FMS_MainMenuBackgroundVideo` are not the
trigger.

Two cooked sequences may participate in the New Game opening, and their roles must not be
conflated:

- `LS_StartGame_SecondPass4` contains a `CineCameraActor`, `CineCameraComponent`, and a
  `MovieSceneCameraCutTrack`/section. Its director disables player input, disables
  `BP_PlayerCharacter.Camera.bUsePawnControlRotation`, and pushes `WBP_LevelStartFadeSequense` to
  the QTE UI layer. This is the strongest asset-level candidate for the cinematic view that goes
  one-eyed.
- `LS_FirstStart` has a player-character binding, Control Rig and transform tracks. Its director
  also changes input/camera-control ownership and restores controller rotation on handoff. Its dump
  has no camera-cut track, so it may be the first-start/handoff portion rather than the cinematic
  camera sequence.

The menu's `WBP_MainMenu` delegates New Game restart through
`DrdPersistentDataSubsystem.EraseSaveGameAndRestart(GameLevels.Main)`. Current cooked imports do
not prove which start sequence is active when the right eye goes black; runtime correlation is still
needed, so neither sequence is the proven trigger.

## UEVR findings and cause assessment

The active profile remains Native Stereo (`VR_RenderingMethod=0`), pitch/yaw interpolation enabled,
and `VR_NativeStereoFix` off. The previous `NativeStereoFix` trial did not restore the missing right
eye and broke right-eye world/arm behavior in gameplay; do not re-enable it.

UEVR source review (`source/UEVR-frame/src/mods/VR.cpp`) shows its camera pitch/yaw interpolator
mutates shared `last_rotation` and `last_lerp_update` inside
`on_pre_calculate_stereo_view_offset`, which UEVR calls once per eye. The eyes can therefore receive
different smoothing steps, especially across a camera handoff. This is a stereo-consistency risk and
may contribute to head-motion jitter, but does not itself explain a completely black right-eye scene.

A local UEVR patch is drafted in `C:\Users\Bob\source\UEVR-frame\src\mods\VR.cpp` and `VR.hpp`:
initialize smoothing from the first real camera sample; advance it once per render-frame count; use
the same filtered base rotation for both eyes; use a bounded exponential interpolation factor; and
snap to the current target after a long hitch. It preserves the pitch/yaw options. It is not compiled
or deployed. CMake configuration stopped because the existing UEVR `spdlog` submodule worktree has
tracked deletions, including `src/`; that pre-existing state is being preserved. No Dreadmoor runtime
changes were made for the patch.

M2 paired-view counters only prove UEVR calculated both eye views; they do not prove both eye images
were rendered/presented. The captured `AppSlow`/low-cadence run is a separate performance issue; no
current evidence ties its cause to either sequence or the interpolator. M0's high-rate probe stays
out of the next run.

The active M2 once-per-second diagnostic now logs final `rot0`, `rot1`, and wrapped `rot01_delta` in
addition to callback counts and eye position. The 188-case Lua smoke suite passes, and the updated
scripts/config were deployed with `tools/deploy.ps1 -NoPak -Config`; this trace is prepared for the
next headset run, not yet hardware-validated.

## Next evidence

On the next comfortable headset run, leave splash/menu settings alone and capture both eyes during
the New Game cinematic, at each camera cut, exactly as control returns, and after control settles.
Record when the right eye goes black and whether it recovers at a cut or handoff. Keep M0 absent,
pitch/yaw interpolation on, Native Stereo selected, and camera offsets unchanged.

Add low-rate runtime diagnostics for the active camera component/view target, active camera-cut
target, `bUsePawnControlRotation`, sequence/fade transition, and per-eye view rotation around each
cut and handoff. Then isolate the per-eye interpolation state. Do not change rendering mode based on
static evidence alone.
