# World Glyphs and Fingertip Aim Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The interaction glyphs sit on the in-game buttons. The pointing fingertip picks the target and moves the highlight. Either empty hand can poke.

**Architecture:**
- Two new pure libs carry the math and are desk-tested: `lib/fingeraim.lua` and `lib/glyphs.lua`.
- A standalone UEVR script `world_glyphs.lua` replaces the spike.
- `m3_gestures.lua` gets one new local, the `fingeraim` require. Finger-aim and per-hand poke state live in one table.
- Task 2 is a headset gate. If writing `CurrentInteractableTarget` doesn't move the highlight, stop and report to Bob (spec fallback C).

**Tech Stack:** Lua 5.4 under UEVR; desk tests with `lua tests/run.lua`; UE 5.6 headers at `C:\Program Files\Epic Games\UE_5.6`.

**Spec:** `docs/superpowers/specs/2026-12-02-world-glyphs-and-finger-aim-design.md` (approved, option A). Spike notes: `docs/research/2026-12-02-world-space-interaction-glyphs.md`.

## Global Constraints

**Code rules**
- Check every engine call against the UE 5.6 headers. Cite `File.h:line` in a comment next to it.
- Don't edit `main.lua` or `m0_probe.lua`, which hold Codex's uncommitted hunks. In `tests/test_m3_smoke.lua`, stage only your own hunks (`git add -p`).
- `m3_gestures.lua` is at Lua's 200-local limit. Add at most one local (`fingeraim`); new state goes in tables.
- Fail closed. If reflection fails, fall back to the game's own screen glyph and head targeting, and never poke a target the finger isn't on.
- Never turn the view with the wrist. `VR_AimMethod` stays HMD (1) in walking mode.
- Tunables go in the user tuning file `dreadmoorvr_arms_tuning.lua`:
  - `glyphs = { height_cm = 36, push_cm = 15 }`
  - `gestures = { finger_cone_deg = 10 }`

**Deploy and test procedure**
- Check the game is closed before deploying: `tasklist //FI "IMAGENAME eq Dreadmoor-Win64-Shipping.exe"`. Then deploy with `pwsh -NoProfile -File tools/deploy.ps1 -NoPak`. Never use `-Config`.
- Deploy also removes scripts that are no longer shipped.
- One change per headset run. Commit after the tests pass and the deploy succeeds, before the headset run.
- Commit trailer: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Never commit `artifacts/` or `unreal/Dreadmoor/Config/DefaultEditor.ini`.

## Review Focus

Each item below has a test pinned in the task that owns the code.

1. **A pointing hand with nothing in the cone.** The game's own pick must stand. Don't clear it, and don't write nil. (Task 1, `pick_none_outside_cone`)
2. **Two interactables nearly in line with the finger,** such as the drydock button rows. Pick the smallest angle, and break ties by the nearer one. (Task 1, `pick_smallest_angle_then_nearest`)
3. **HMD at the tracking origin or a stale pose.** No world ray, so no write. (Task 1, `to_world_rejects_origin_hmd`)
4. **The pool reusing a game glyph component for a new widget,** or the component going away. The copy follows the new widget or is destroyed, and is never duplicated. (Task 3, `pairing_follows_rewidget_and_gone`)
5. **Both hands pointing and pushing in the same frame.** Exactly one interaction fires. (Task 4, `two_hand_poke_fires_once`)

---

### Task 1: Finger-ray math (`lib/fingeraim.lua`)

**Files:**
- Create: `src/scripts/lib/fingeraim.lua`
- Test: `tests/test_fingeraim.lua`

**Interfaces:**
- Produces:
  - `fingeraim.pointing(curls) -> boolean`. Returns true when index ≤ 0.28 and middle, ring and pinky are all ≥ 0.55. Same thresholds as `step_ui_poke` today; m3 switches to this.
  - `fingeraim.to_world(cam_loc, cam_rot, hmd_p, hmd_q, hand_p, hand_q) -> origin|nil, dir|nil`.
    - Inputs: UE camera location (cm, `{X,Y,Z}`) and rotator (`{Pitch,Yaw,Roll}`); OpenVR tracking poses (m, quaternions `{x,y,z,w}`).
    - Outputs: world-space cm origin and unit direction.
  - `fingeraim.pick(origin, dir, candidates, cone_deg, range_cm) -> index|nil`.
    - `candidates` is an array of `{X,Y,Z}` world locations.

The method in `to_world` is fixed by this plan, so implement exactly this:
1. Put the hand in the HMD's frame: `rel = conj(hmd_q) * (hand_p - hmd_p)` and `fwd = conj(hmd_q) * hand_q * (0,0,-1)`.
2. Map the OpenVR local axes (x right, y up, −z forward) to UE local axes (X forward, Y right, Z up): `ue = (-v.z, v.x, v.y)`. Scale position by 100 (m to cm).
3. Rotate both vectors by the camera rotator (UE yaw, then pitch, then roll), and add `cam_loc` to the position.

This works because UEVR's camera is the HMD pose in the world, so the camera frame equals the HMD frame. Return nil when the HMD is within 0.05 m of the tracking origin, the same rule as `validated_hmd_pose`.

- [ ] **Step 1: Write the failing tests**

```lua
-- tests/test_fingeraim.lua (return a table of name -> function, as the other suites do)
pointing_thresholds = function()
    assert(fingeraim.pointing({ index = 0.2, middle = 0.6, ring = 0.6, pinky = 0.6 }))
    assert(not fingeraim.pointing({ index = 0.3, middle = 0.6, ring = 0.6, pinky = 0.6 }))
    assert(not fingeraim.pointing(nil))
end
to_world_identity_forward = function()
    -- identity HMD at (0,1.6,0), hand 0.3 m straight ahead (-z) pointing ahead; camera at origin, yaw 0
    local o, d = fingeraim.to_world({X=0,Y=0,Z=0}, {Pitch=0,Yaw=0,Roll=0},
        {X=0,Y=1.6,Z=0}, {x=0,y=0,z=0,w=1}, {X=0,Y=1.6,Z=-0.3}, {x=0,y=0,z=0,w=1})
    assert(math.abs(o.X - 30) < 1e-6 and math.abs(o.Y) < 1e-6 and math.abs(o.Z) < 1e-6)
    assert(math.abs(d.X - 1) < 1e-6)
end
to_world_camera_yaw_90 = function()
    -- same poses, camera yaw 90: the ray must point along +Y in the world
    local o, d = fingeraim.to_world({X=100,Y=0,Z=0}, {Pitch=0,Yaw=90,Roll=0},
        {X=0,Y=1.6,Z=0}, {x=0,y=0,z=0,w=1}, {X=0,Y=1.6,Z=-0.3}, {x=0,y=0,z=0,w=1})
    assert(math.abs(o.X - 100) < 1e-6 and math.abs(o.Y - 30) < 1e-6)
    assert(math.abs(d.Y - 1) < 1e-6)
end
to_world_rejects_origin_hmd = function()
    assert(fingeraim.to_world({X=0,Y=0,Z=0}, {Pitch=0,Yaw=0,Roll=0},
        {X=0,Y=0,Z=0}, {x=0,y=0,z=0,w=1}, {X=0,Y=0,Z=-0.3}, {x=0,y=0,z=0,w=1}) == nil)
end
pick_none_outside_cone = function()
    assert(fingeraim.pick({X=0,Y=0,Z=0}, {X=1,Y=0,Z=0}, { {X=100,Y=30,Z=0} }, 10, 300) == nil) -- ~16.7°
end
pick_smallest_angle_then_nearest = function()
    local c = { {X=200,Y=10,Z=0}, {X=100,Y=2,Z=0}, {X=150,Y=0,Z=0}, {X=80,Y=0,Z=0} }
    assert(fingeraim.pick({X=0,Y=0,Z=0}, {X=1,Y=0,Z=0}, c, 10, 300) == 4)  -- 0° tie: nearer wins
end
pick_respects_range = function()
    assert(fingeraim.pick({X=0,Y=0,Z=0}, {X=1,Y=0,Z=0}, { {X=400,Y=0,Z=0} }, 10, 300) == nil)
end
```

- [ ] **Step 2: Run the tests and see them fail.** Run `lua tests/run.lua fingeraim`. Expected: FAIL, could not load `fingeraim`.
- [ ] **Step 3: Implement the three functions** in `src/scripts/lib/fingeraim.lua`. Plain tables only; no `uevr` access.
- [ ] **Step 4: Run the tests and see them pass.** Run `lua tests/run.lua`. Expected: all suites PASS.
- [ ] **Step 5: Commit.** `git add src/scripts/lib/fingeraim.lua tests/test_fingeraim.lua`, message `Add finger-ray world math and cone pick`.

### Task 2: Finger targeting in m3 and the highlight gate (headset)

**Files:**
- Modify: `src/scripts/lib/gameapi.lua`. Add two functions next to `current_interactable`.
- Modify: `src/scripts/m3_gestures.lua`:
  - require `fingeraim`
  - the post-tick targeting step
  - `step_ui_poke` uses the finger pick
- Test: `tests/test_gameapi.lua`, `tests/test_m3_smoke.lua`. Add `fingeraim` to `LIBS`.

**Interfaces:**
- Consumes: Task 1's `pointing`, `to_world` and `pick`.
- Produces:
  - `gameapi.interactables_in_range(pawn) -> array of { comp = UObject, loc = {X,Y,Z} }`. Reads `InteractablesInRange` from the `DrdPlayerInteractionComponent`. Location comes from `K2_GetComponentLocation` (SceneComponent.h:644). Skip any entry where a pcall fails. On any failure, return `{}`.
  - `gameapi.set_current_interactable(pawn, comp) -> boolean`. Writes `CurrentInteractableTarget`.
  - `gameapi.search_range(pawn) -> number|nil`. Reads `SearchRange`.
  - State: `ui_scan.finger = { comp = UObject|nil, side = "L"|"R"|nil }`.

Before coding, confirm in the RE dumps that `InteractablesInRange` and `CurrentInteractableTarget` exist and have those types. See [[verify-against-game-code]] and `docs/research/` for the bpdump/CXX header locations.

Behaviour:
- Each `on_post_engine_tick` in walking mode with no aimed tool, for each side whose `fingeraim.pointing(ui_finger_curls[side])` is true and whose curls are fresh (≤ 0.20 s), do this:
  1. Build the ray.
  2. Pick from `interactables_in_range`, using cone `gestures.finger_cone_deg` (default 10) and `search_range(pawn)` (default 300 if nil).
  3. If there's a pick, write it with `set_current_interactable` and store it in `ui_scan.finger`.
- With no pointing hand, or no pick, write nothing and set `ui_scan.finger.comp = nil`.
- In `step_ui_poke` with `"world_interact"`, use `ui_scan.finger.comp` as the target when it is set, instead of `gameapi.current_interactable`. Keep the existing 0.18 s target-stable rule, keyed on that object. Pass it to `gameapi.try_start_interaction(target, pawn)`.
- Log the pick when it changes, using the existing m3 `log`, in the form `finger pick <side> <full name>`.

- [ ] **Step 1: Write the failing tests.**
  - `test_gameapi.lua: interactables_in_range_reads_property_and_skips_bad`. A fake component has `InteractablesInRange = { good, bad }`, where `bad:K2_GetComponentLocation()` errors. Assert the result has one entry and that its `loc` matches.
  - `test_m3_smoke.lua: finger_pick_writes_current_target`. Set up a fake pawn with two interactables, one 2° off the left finger ray and one 20° off. Use left curls pointing and run one tick. Assert the fake component's `CurrentInteractableTarget` is the 2° one.
  - `test_m3_smoke.lua: no_pointing_leaves_game_target`. Same setup with curls open. Assert `CurrentInteractableTarget` is unchanged.
- [ ] **Step 2: Run the tests and see them fail.** Run `lua tests/run.lua`. Expected: the three new tests FAIL.
- [ ] **Step 3: Implement** the gameapi functions and the m3 step above. Check the local count with `luac -p` (it errors past 200 locals).
- [ ] **Step 4: Run the tests and see them pass.** Run `lua tests/run.lua`. Expected: all PASS.
- [ ] **Step 5: Commit and deploy.** Commit with message `Pick the interaction target with the pointing finger`. Then check the game is closed and deploy.
- [ ] **Step 6: Headset gate (Bob).** At the drydock, point at one button, then the other, without turning the head.
  - Pass: the highlight moves with the finger.
  - Also read the m3 log: `finger pick` lines should name different components.
  - If the log picks change but the highlight doesn't, stop here and report to Bob. That is spec fallback C. Don't start Task 3.

### Task 3: Product world glyphs (`world_glyphs.lua`, `lib/glyphs.lua`)

**Files:**
- Create: `src/scripts/lib/glyphs.lua` (pure), `src/scripts/world_glyphs.lua`
- Delete: `src/scripts/spike_prompt_space.lua`. Deploy removes the profile copy.
- Test: `tests/test_glyphs.lua`

**Interfaces:**
- Produces:
  - `glyphs.place(base, cam, push_cm) -> pos|nil`. Moves `base` toward `cam` by `min(push_cm, dist*0.5)`. Returns nil when the distance is < 1 cm.
  - `glyphs.scale(draw_h, height_cm) -> number|nil`. Returns `height_cm / draw_h`, or nil when `draw_h <= 1`.
  - `glyphs.diff(pairs, live) -> adds, rewidgets, gones`. The pairing bookkeeping:
    - `pairs`: our existing pairs, keyed by game component name.
    - `live`: this scan's interesting game components, `name -> { widget = id }`, with our own names already skipped.

`world_glyphs.lua` is the spike with these changes:
- Its bookkeeping goes through `glyphs.diff`, `glyphs.place` and `glyphs.scale`.
- The tunables come from the tuning file's `glyphs` table: `height_cm` 36, `push_cm` 15. Load it the way m3 loads `gestures`, and re-read it on the same cadence.
- The `seen` log spam is dropped. Log only add, rewidget, gone and the first error.
- Keep the spike's engine-call recipe exactly, with its header citations. It is listed in the research doc.

- [ ] **Step 1: Write the failing tests.**
  - `place_pushes_toward_camera`: base (0,0,0), cam (100,0,0), push 15 gives (15,0,0).
  - `place_caps_at_half_distance`: cam (20,0,0) gives (10,0,0).
  - `place_nil_when_coincident`
  - `scale_36_over_500`: 0.072, and nil for draw_h 0.
  - `pairing_follows_rewidget_and_gone`: pairs `{a={widget=1}, b={widget=2}}`, live `{a={widget=3}, c={widget=4}}`. Expect adds `{c}`, rewidgets `{a}`, gones `{b}`.
  - `pairing_never_adds_existing`: same live twice gives no adds the second time.
- [ ] **Step 2: Run the tests and see them fail.** Run `lua tests/run.lua glyphs`. Expected: FAIL, could not load.
- [ ] **Step 3: Implement** `lib/glyphs.lua`, then write `world_glyphs.lua` and delete the spike.
- [ ] **Step 4: Run the tests and see them pass.** Run `lua tests/run.lua`. Expected: all PASS.
- [ ] **Step 5: Commit and deploy.** Commit with message `Ship world-anchored interaction glyphs; remove the spike`, and include the spike deletion. Check the game is closed, then deploy. Confirm the deploy output shows `spike_prompt_space.lua` removed.
- [ ] **Step 6: Headset run (Bob).**
  - Pass at the drydock, a door and the switch box: single glyphs on their buttons, at 36 cm.
  - The log shows no runaway adds: fewer than 10 `add` lines per area.

### Task 4: Right-hand poke

**Files:**
- Modify: `src/scripts/m3_gestures.lua`:
  - `step_ui_poke(action)` becomes `step_ui_poke(action, side)`.
  - Replace the `ui_poke_*` locals and `reset_ui_poke` with `ui_scan.poke = { L = {...}, R = {...} }`. This frees locals.
  - Update its callers around line 1965.
- Test: `tests/test_m3_smoke.lua`

**Interfaces:**
- Consumes: `ui_scan.finger` from Task 2. The poke uses the pick made by its own side, so `ui_scan.finger.side == side`.
- Produces: per-side poke state `{ start_hand, start_time, start_forward, origin, forward, armed }`.

Behaviour:
- `"world_interact"` runs `step_ui_poke(action, "L")` always. It runs `step_ui_poke(action, "R")` when `tool == nil` and not guarding.
- The `"mouse"` and `"qte_interact"` callers stay left-only. Bob asked for world pokes; don't widen scope.
- The controller index comes from `side`.
- The first side to complete a poke in a frame fires. The other side's state disarms; it re-arms on retract, as today.

- [ ] **Step 1: Write the failing tests.**
  - `right_poke_fires_without_tool`: right curls pointing, right hand pushes 6 cm in 0.1 s, with a finger pick. Assert the fake `TryToStartInteraction` is called once.
  - `right_poke_blocked_with_tool`: same, with the hook gun equipped. Assert no call.
  - `two_hand_poke_fires_once`: both hands push in the same frame. Assert exactly one call.
- [ ] **Step 2: Run the tests and see them fail.** Run `lua tests/run.lua m3`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** the per-side state and the `side` parameter as above.
- [ ] **Step 4: Run the tests and see them pass.** Run `lua tests/run.lua`. Expected: all PASS, including the existing left-poke smoke tests.
- [ ] **Step 5: Commit and deploy.** Commit with message `Poke world buttons with an empty right hand`. Check the game is closed, then deploy.
- [ ] **Step 6: Headset run (Bob).** At the drydock, poke with the empty right hand, then draw the hook gun and confirm the right hand no longer pokes. The left still works.

### Task 5: Record the result

- [ ] Update `docs/research/2026-12-02-world-space-interaction-glyphs.md` with the finger-aim gate result, the final cone and push, and any tuning Bob asked for. Commit with message `Record finger aim and world glyph results`.
