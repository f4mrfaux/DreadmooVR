# Regression run, 2026-12-01 (Steam build 26963216)

One change per run. If you feel sick, stop: a short run is still useful.

## What is installed

Scripts `m2_arms.lua` and `m3_gestures.lua` from `1fcc908` plus read-only timing wrappers, and
`DreadmoorVR.dll` from `1fcc908` plus a read-only frame recorder. NativeStereoFix off, OpenVR, pak from 11-19.
The previous DLL and scripts are in `build/backup_1201_prelogger/`.
No M0 logger and no `main.lua` bridge.

Known differences from the 11-23 19:12 run:
- The recorder (writes two CSV files, adds `perf` lines to `log.txt`). It is not in any earlier run.
- Game build.
- M0 is not installed.
- `m2_arms.lua` is the later `1fcc908` file (installed 11-24), which adds per-eye rotation to the diag line.
- Headset, SteamVR and driver state were not compared.

`config.txt` was set back to match `config.txt.bak-nsfix` on 12-01. Between the runs,
`Frontend_RequestedRuntime` had become OpenXR and `VR_AimMethod` had become 1. The likely source is the
11-24 `deploy.ps1 -Config` (inferred). The injector may set the runtime itself at inject (not checked), so check the log.
`profile/config.txt` no longer says OpenXR, but `-Config` will still write its other values.

Do not run `deploy.ps1 -Bridge` first: the uncommitted `main.lua` turns camera pitch/yaw interpolation off.

## Before injecting

1. Frame passthrough off.
2. UEVR injector set to OpenVR. The log must say `runtime openvr=1 openxr=0`.

## Run A: no changes, from an existing save (about 5 minutes)

1. Close one eye, then the other. Is the world in both?
2. Stand and wave both hands for 20 s.
3. Walk about 30 s, turning. Do both hands follow?
4. Note how smooth head turning feels.
5. Boat helm: steer, forward, neutral, reverse.
6. Quit. Only if you feel fine, a second launch: New Game intro, one eye at a time.

After each launch, before the next one (UEVR replaces `log.txt`):

```powershell
python -I tools/collect_run.py runA
```

It copies the game and SteamVR logs to `build/run_<stamp>_runA/` and writes `report.txt`.
The UEVR log must contain `perf log open, IVRCompositor ok`.

## Stalls

SteamVR traces from 11-23 evening show 87-97 ms stalls taking about 55% of the time, repeating near 0.25 s;
between them the game ran near 48 fps. The 11-19 traces have no stall over 70 ms. Suspects, none proven: the M3
0.25 s scans, the M2 item scan, M0, the game update. This does not explain the right eye or the arms.

| Report says | Next single change |
|---|---|
| Stalls, and an M3 `find_class`/`find_wbl`/`get_widgets` line in most of them | M3 scans only |
| Stalls, and `follow_items` in most of them | M2 item scan only |
| Stalls, no script section in them | Not our timed Lua: compare against a run with no scripts |
| No stalls | Slow runs were M0 or something else that differed |
| Long gaps spent outside the engine tick | Look at the SteamVR and GPU columns first |

Not timed: UEVR itself, the plugin's other code, `view_index` work before our callbacks.

## What the result means

| Result | Next single change |
|---|---|
| Arms and both eyes good | The regression no longer reproduces. NativeStereoFix stays off. Only the intro is left. |
| Arms frozen, `view1=0` in `stereo callback diag` | View 1 never arrives: compare UEVR settings, not arm code. |
| Arms frozen, `view1` equals `view0` | Run B: `m2_arms.lua` from `329b09b`, nothing else. |
| Arms follow but feel off | `hand_smooth_min_hz = 0` in the tuning file (live reload). |
| Right eye black in gameplay with `view1` present | Run B: pak out of `~mods`, nothing else. |
| Low frame rate (`view1` under about 30 per diag line) | Run B: remove `m3_gestures.lua`, nothing else. |
| Intro only is one-eyed | Known open issue; compare with the 11-24 intro note. |

## Game update check (26869195 to 26963216)

Static dumps, after ignoring numbering churn. Boat: one new component, `RoofPatch`, found; no other named
additions. Player controller: one extra interaction check and reordering. Player character, wheel, wheel
module, take/release control abilities, first-start sequence, fade widget, prompts: no difference.
`LS_StartGame_SecondPass4`: one `goto` line added after stripping numbers; the other raw differences were offsets.
The comparison strips numbers and ignores order, so changed constants or reordering would not show.
Not compared: native code, default values, input mappings, harpoon/lockpick/arms ABP against `26869195`
(they match the older dumps, harpoon except its path case).
