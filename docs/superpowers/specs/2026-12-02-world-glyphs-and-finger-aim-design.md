# World-anchored glyphs and fingertip aim: design (2026-12-02)

## Intent

In VR the game's "Interact" glyphs swim with head movement, and the game picks the target from
where the head looks. Bob wants the glyphs fixed to the in-game buttons, the way they look on
mouse and keyboard, and wants to aim at a button with a fingertip, poking with either hand when
that hand holds no tool.

Success: at the drydock and on doors and switch boxes, each prompt sits on its button, the one
the finger points at is the one that highlights and fires, and either empty hand can poke it.

## Goals

1. Productize the 2026-12-02 spike: world-anchored copies of the game's interaction glyphs
   (docs/research/2026-12-02-world-space-interaction-glyphs.md), slightly larger than the spike.
2. Fingertip target selection: the game's current interactable follows the pointing index
   finger, not the head.
3. Right-hand poke when the right hand holds no tool, with the same gesture as the left.

## Non-goals

- The sluice puzzle. It focuses the camera and needs its own method; it's the next piece of work.
- Helm, crafting table, intro movie.
- Changing which things are interactable, or their hold times. The game stays the authority
  (`TryToStartInteraction` and its guards).

## Anti-goals

- Anything that turns the view with the wrist. UEVR controller aim (`VR_AimMethod` 2/3) yaws
  the whole view (docs/research/2026-12-01-camera-vs-hand-aim.md). The view stays on the HMD (1)
  in walking mode with no aimed tool.
- Doubled glyphs or runaway copies (spike pitfall).
- Pokes firing on a target the player isn't pointing at.

## Constraints

- UE 5.6 calls checked against the headers. The spike's list is in the research doc.
- `m3_gestures.lua` is at Lua's 200-local limit; new state goes in a module or table.
- `main.lua` and `m0_probe.lua` carry Codex's uncommitted hunks; don't edit them.
- Fails closed: if reflection fails, fall back to the game's own screen glyph and head targeting.

## Approaches for fingertip targeting

| | How | Trade-off |
|-|-|-|
| **A (recommended)** | Each post tick, from the game's `InteractablesInRange`, pick the interactable closest to the pointing finger's ray (angle + distance limit) and write it to `CurrentInteractableTarget`. The poke calls `TryToStartInteraction` on that pick. | The highlight and the glyph state follow the finger, using the game's own list. Risk: the game's trace (`TraceInterval`) overwrites the target, so we re-write it every frame after the game's tick. Needs a quick runtime check that writing the property drives the highlight. |
| B | Switch `VR_AimMethod` to the hand while pointing. | Rejected: turns the view with the wrist (anti-goal). |
| C | Keep head targeting; only accept a poke when the fingertip is within a few cm of the target's anchored glyph. | Cheapest and no game-state writes, but the highlight still follows the head, which is what Bob asked to change. |

If A's runtime check shows that writing `CurrentInteractableTarget` doesn't drive the highlight, fall
back to C and report it to Bob before going further.

## Design

**Glyphs**, in a standalone script like the spike (keeps m3 and main untouched):
- Pair each live game glyph component (`BP_PlayerCharacter_C_*.WidgetComponent_*` showing
  `WBP_CUI_Interaction*`) with our own World-space copy. Create it deferred, set World before
  `FinishAddComponent`, show the game's widget, then switch the game component to World so it
  leaves the screen layer.
- Skip our own components by name.
- Each post tick: put the copy at the game location pushed 15 cm toward the camera, facing the
  camera, mirroring visibility. Canvas height 36 cm (spike 30 cm: "could be slightly larger").
- Destroy the copy when the game component goes; follow widget swaps.
- Tunables (size, push) in the existing user config.

**Fingertip aim (A)**: the pointing pose is the existing left-hand check (index ≤ 0.28, others
≥ 0.55), now per hand. The ray runs from the controller along its forward. Pick the in-range
interactable with the smallest angle to the ray, inside a cone (start at 10°) and the game's
`SearchRange`. With no pointing hand, leave the game's own selection alone.

**Right-hand poke**: run the same poke step for the right hand when the right hand holds no
tool (`tool == nil`) and isn't guarding. Per-hand poke state, so the two hands don't share
arm/retract. The first hand to complete a poke wins; the other re-arms.

## Left to the builder

- Where the per-hand state lives (table in `ui_scan` or a new lib).
- Exact cone angle and push, tuned in the headset.
- Tests: the pure parts (pairing and skip-own, placement math, cone pick, per-hand arming) in
  `tests/`; headset run at the drydock, a door and the switch box.
- Remove `src/scripts/spike_prompt_space.lua` from the repo and the profile once the product
  script replaces it.
