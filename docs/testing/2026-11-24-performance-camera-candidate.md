# 2026-11-24 local camera/performance test candidate

## Candidate contents

- Normal UEVR profile scripts only: M2, M3, and their libraries. M0 remains excluded because its
  high-rate diagnostic logging confounded the 2026-11-23 performance capture.
- UEVR pitch/yaw base-camera interpolation enabled at speed 8, per the user's preference. Direct
  HMD tracking remains enabled.
- Native Stereo rendering retained (`VR_RenderingMethod=0`). `VR_NativeStereoFix` stays off because
  its prior trial failed to restore the intro's right-eye scene and caused arm regressions.
- M2's existing once-per-second stereo diagnostic now also records the final per-eye pitch/yaw/roll
  and wrapped angular difference (`rot0`, `rot1`, `rot01_delta`). This can expose view divergence at
  the New Game camera cuts without enabling M0's high-rate probe.
- No pak rebuild is needed for these script and UEVR-profile changes. No game or Unreal assets were
  modified for this candidate.

## Evidence and limits

The 2026-11-23 run showed about 24–35 paired stereo callbacks/s during the visibly poor segment,
while the Frame headset target was 72 Hz. That establishes low app cadence in the captured session,
but does not prove whether the cause was the mod, game build `26869195`, or the Steam Frame compositor
path. The optional M0 probe was active in that run; it is removed from the candidate. The SteamVR
compositor also logged repeated sync-texture acquisition timeouts.

This candidate is a controlled first pass, not a claimed framerate fix. It keeps the user's camera
interpolation preference and removes M0 logging as a confound. The intro's missing right-eye scene
is still unresolved; the earlier NativeStereoFix experiment failed. Do not change rendering method
or camera offsets in this pass.

## Short validation order

1. Splash and menu are known good. Capture the New Game opening cinematic during its camera cuts,
   at control handoff, and after control settles. Record when the right-eye scene goes black or
   returns. Compare M2 `rot0`, `rot1`, and `rot01_delta`; do not interpret paired Lua callbacks as
   proof that both eye images were presented. Candidate sequences and evidence limits:
   `docs/research/2026-11-24-intro-stereo-path.md`.
2. If comfortable, continue only long enough to check whether head turns feel direct and whether the
   in-game view still has slideshow cadence. Stop if motion feels nauseating.
3. Save the matching UEVR log and Steam Frame `vrserver`/`vrcompositor` logs. Compare M2 view0/view1
   counts to the Frame-link AppSlow interval; note whether compositor `WaitForAcquire` warnings recur.
4. If app cadence is still low, the next engineering step is low-rate timing of the M3 widget scans
   and M2 post-view work before changing gesture scan cadence or rendering method.

## Build state

Prepared locally from branch `plan1-foundations`, HEAD `04ed608`, plus the working-tree profile change
above and existing uncommitted M2 callback diagnostics. It is a local test candidate, not a release
archive. Lua smoke suite: 188 passed, 0 failed. `tools/deploy.ps1 -NoPak -Config` deployed 22 files
on 2026-11-24. No headset run was performed while preparing it. The separate UEVR C++ interpolation
patch is not compiled/deployed because its source checkout's `spdlog` worktree has tracked deletions.
