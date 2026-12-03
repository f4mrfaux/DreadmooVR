# Contributing to DreadmoorVR

Welcome aboard. This page covers how the repo is laid out, how to test and deploy, and the house
rules that keep the headset rig working. Read the [README](README.md) first for what the mod does
and what has actually been confirmed in a headset.

## Repo layout

| Path | What's there |
|---|---|
| `src/scripts/` | UEVR Lua. `main.lua` loads the rest; `m2_arms.lua` = arms and hands; `m3_gestures.lua` = all gestures; `diag_*.lua` = diagnostic scripts |
| `src/scripts/lib/` | Pure Lua units (no UEVR calls) shared by the scripts: gestures, poke, fingeraim, panelaim, smooth, wristfit, config, tuning … |
| `src/data/` | Tuning data (arm offsets, hand rotations) |
| `plugin/` | Native C++ OpenVR plugin (CMake). Frame input, grip squeeze, finger curl, pose validity |
| `unreal/Dreadmoor/` | UE 5.6 project for the mod's content pak (VR arms actor, `ABP_VRArms`) |
| `profile/` | UEVR profile: `config.txt`, SteamVR Frame bindings |
| `tests/` | Lua desk tests (`tests/run.lua`) |
| `tools/` | `deploy.ps1`, `cook.ps1`, `package-release.ps1`, `snap.ps1` (game screenshots), `collect_run.py` (gather a run's logs), `re/` (IoStore and Blueprint bytecode readers) |
| `docs/research/` | Dated findings: what the game does, with evidence. Check here before re-investigating |
| `docs/superpowers/` | Specs and implementation plans |
| `docs/testing/` | Headset checklists |
| `docs/TODO.md` | Requests and known bugs not yet planned |

Never commit `artifacts/`, `build/`, `dist/` or `unreal/Dreadmoor/Config/DefaultEditor.ini`. They
hold dumps, logs, packaged builds and editor noise.

## Tests

Lua desk tests (needs Lua 5.4 on PATH), from the repo root:

```powershell
lua tests/run.lua
```

Pass a pattern to run a subset, e.g. `lua tests/run.lua poke`. Every gesture change needs a desk
test first; `test_m2_smoke.lua` and `test_m3_smoke.lua` load the full scripts against a fake UEVR so
a script that fails to load (Lua's 200-local limit has bitten us) is caught here.

Native plugin tests live in `plugin/tests/` and build with the plugin's CMake project.

## Deploy to the dev rig

`tools/deploy.ps1` copies the pak, plugin and scripts to this machine's game and UEVR profile
paths. Review the paths at the top before using it on a different machine.

- **Game closed:** `pwsh -NoProfile -File tools/deploy.ps1`
- **Game running:** copy only the changed Lua files into
  `%APPDATA%/UnrealVRMod/Dreadmoor-Win64-Shipping/scripts/`, then use UEVR menu → Lua → Reset
  Scripts. The pak and plugin can't be swapped while the game runs.
- **Never run `deploy.ps1 -Config`.** It merges `profile/config.txt` over the installed UEVR
  `config.txt`, which holds the rig's tuned, headset-approved values. Edit the installed
  `config.txt` by hand, only with the game closed, and keep a backup.

Cooking the pak: `tools/cook.ps1` (UE 5.6). Release archives: `tools/package-release.ps1`.

## House rules

1. **Verify against the game first.** Before building on a game behaviour, find it in the cooked
   Blueprint dumps (`tools/re`) or a live log. Use the game's real names in tests.
2. **Check engine calls against the UE 5.6 headers** before calling them from Lua or C++.
3. **Don't change the game's rules.** No automatic pickups, no skipping quest gates. Gestures send
   the same inputs the game already reads.
4. **One change per headset test.** If two fixes of the same kind fail, go back to the last setup
   that worked and change one thing at a time.
5. **Status is earned in the headset.** Desk tests passing means "Pending", not "Confirmed". Update
   the README status column only after a headset run, and say what was tested.
6. **Record findings** in `docs/research/YYYY-MM-DD-topic.md`: what was found, the evidence (log
   lines, dump paths), and what is still unverified.
7. **Changelog** entries go in `CHANGELOG.md` under the next version, written for players.

## Common traps

- **Frame passthrough on** makes SteamVR treat the headset as inactive: only Start gets through.
  Check this first when input stops working.
- **UEVR mod values:** read with `vr:get_mod_value(...)` (colon), write with
  `vr.set_mod_value(...)` (dot). A dot on the read throws, and settings silently never apply.
- **Screenshots without touching the game:** `pwsh tools/snap.ps1`. Don't bring the game window to
  the front from tools while a headset session is running.
- **Game updates** can change Blueprints. Record the new Steam build ID and re-dump anything we
  hook (see `docs/research/2026-12-03-update12-build-27122186.md` for the pattern).
