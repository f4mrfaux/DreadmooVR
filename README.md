# DreadmoorVR

<img src="docs/assets/dreadmoovr-kraken-storm.png" alt="DreadmoorVR logo" width="420">

A VR mod for **Dreadmoor** (Unreal Engine 5.6) built on UEVR and the Steam Frame. It adds tracked
arms and hands, and gesture controls for the boat helm, fishing, lockpicking, the hook gun, melee
guard, crafting and in-world UI. The game's rules are unchanged: no automatic pickups, no skipped
quest gates.

**Status:** test build `1.0.0-beta.3` (2026-12-03), built against Dreadmoor Early Access
**Update #12** (Steam build 27122186). **Not headset-accepted.** Most gestures below are
implemented and pass the desk tests but still need a headset check. The status column says which
is which.

## Requirements

- Windows, a Steam copy of Dreadmoor (Update #12).
- UEVR nightly 01143, with the profile from this repo.
- SteamVR and a Steam Frame headset and controllers. The bindings target the Frame; other
  controllers are untested.
- Steam Frame passthrough must be **off** while playing. With passthrough on, SteamVR treats the
  headset as inactive and only the Start button reaches the game.

## Features and gestures

Status key: **Confirmed** = passed a headset test; **Pending** = implemented and desk-tested,
headset check still to do; **Planned** = not built yet.

### Body, view and hands

| Feature | How it works | Status |
|---|---|---|
| Mod loads in game | Content pak, native plugin and Lua scripts load through UEVR | Confirmed (2026-11-16) |
| Head-driven view | The HMD stays on the view; gentle camera pitch/yaw smoothing (speed 8) | Confirmed with in-world targeting (2026-12-02) |
| Tracked arms and hands | Your own arms follow the controllers; five-finger curl from the Frame's finger tracking; smoothed hand motion | Pending |
| Point to target | Point with the index finger to pick what you interact with | Confirmed for in-world targets (2026-12-02); UI and panels pending |
| Hand aim for weapons | Hand aim is used only while holding the hook gun or harpoon; everything else aims with your head | Pending |

### Boat

| Gesture | How it works | Status |
|---|---|---|
| Take the helm | Squeeze the right grip to take the throttle lever, the left grip to take the wheel; your hands sit on the wheel and knob | Pending |
| Steer | Turn the wheel with your left hand; soft ticks as it turns | Pending |
| Throttle | Push the lever through detents with gear clunks; 25% forward minimum; rest in neutral before changing direction | Pending |
| Third-person boat | The game's own stick controls, unchanged | Pending |

### Fishing

| Gesture | How it works | Status |
|---|---|---|
| Cast | Hold the right hand at your ear to charge, extend forward to release | Pending |
| Set the hook | A quick upward flick during the bite QTE | Pending |
| Fight | Lean the rod with your hands; crank to reel; drag in the shown direction for the directional QTE | Pending |

### Tools and combat

| Gesture | How it works | Status |
|---|---|---|
| Lockpick | Move the left hand sideways to steer the pick; pinch right thumb and index to turn the lock | Pending |
| Hook gun | Point to aim; the reel gesture works once the hook is out | Pending |
| Harpoon | Point to aim, curl the index finger to fire | Pending |
| Sickle guard | Hold the sickle out in front of your head to block; only when hand and head tracking are valid | Pending |

### Panels and UI

| Gesture | How it works | Status |
|---|---|---|
| Crafting bench | Your hand moves the cursor | Pending |
| UI buttons and QTEs | Poke with the index finger: dam quick-tap, ship upgrades, water-pump QTE, timed interacts. Sideways sweeps don't count as pokes | Pending |
| Sluice puzzle panel | Look at a part to highlight it, press X to click; a finger poke also works | Pending. Finger pointing does not highlight parts since Update #12 (see known issues) |

### Planned

- Sluice lever as grab-and-pull instead of a poke.
- Squeeze the grip to grab items, the gas can and drawers.
- Generator pull cord as a real hand pull (the stick will still work).
- World glyphs and fingertip aim for in-world buttons
  ([plan](docs/superpowers/plans/2026-12-02-world-glyphs-and-finger-aim.md)).

## Known issues

- **Intro cutscene shows in one eye only.** beta.3 ships a candidate fix: `diag_intro_pickup.lua`
  zeroes the intro cine camera's post-process weight while it is the view. It has not yet been
  seen working in a headset, because no test run has reached the New Game intro with it on.
- **Sluice panel:** after Update #12, pointing a finger does not highlight panel parts. The game's
  panel Blueprint did not change, so the fault is on our side. Head-aim plus X still works.
- **Right eye** shows slightly different ray-traced shadows/occlusion than the left. Minor.
- **Fish landing animation** sometimes restarts. This is a base-game issue, not the mod.
- **Hook gun:** Update #12 changed hook-gun aiming with advanced modules; our aim has not been
  re-checked against it.
- Performance has not been profiled; SteamVR may report dropped frames on heavy scenes.

See [`docs/TODO.md`](docs/TODO.md) for the working list.

## How it's built

Three parts:

- **Unreal content pak** (`unreal/Dreadmoor`, cooked with UE 5.6): the VR arms actor and its
  animation Blueprint.
- **Native OpenVR plugin** (`plugin/`, C++): reads Frame input (grip squeeze, finger curl, pose
  validity) and passes it to Lua.
- **UEVR Lua scripts** (`src/scripts/`): `m2_arms.lua` drives the arms and hands,
  `m3_gestures.lua` the gestures; shared logic lives in `src/scripts/lib/`.

The repo also has Python tools for reading the game's cooked IoStore containers, Blueprint bytecode
and input mappings ([`tools/re`](tools/re)), and research notes on what they found
([`docs/research`](docs/research)).

## Docs

- [Install, update and rollback](docs/release/INSTALL.md)
- [Contributing](CONTRIBUTING.md): repo layout, tests, deploy, house rules
- [Changelog](CHANGELOG.md)
- [Gesture checklist for headset tests](docs/testing/m3-gesture-checklist.md)
- [Game build tracking and Update #12 notes](docs/research/2026-12-03-update12-build-27122186.md)

## About the reverse engineering

This is authorized game-mod work. I built the local parsers and used them to trace shipped Blueprint
and input behavior, then checked the findings against the Unreal project and runtime. The notes
distinguish verified behavior from hypotheses and headset-only checks. The workflow and toolchain
are documented in [`docs/research`](docs/research) and the
[Unreal MCP setup notes](docs/setup/unreal-editor-mcp.md).

**Toolchain:** C++, Lua, Python, Unreal Engine 5.6, UEVR, OpenVR, SteamVR, EngineWire Unreal MCP.

## Developer note

AI helped trace and cross-check shipped-game calls and Unreal APIs. I verified the findings against the project and runtime, then did the headset tuning. I can read C++; I just can’t read a whole game’s worth of Blueprint bytecode by hand before breakfast.
