# World-space interaction glyphs (spike, 2026-12-02)

Spike script: `src/scripts/spike_prompt_space.lua` (throwaway, not product code).

## Result (Bob, headset, drydock + switch box)

Glyphs are single, anchored to their buttons, readable at 30 cm canvas height ("could be
slightly larger"). Gestures still work.

## What the game does

- The "Interact" glyphs are UMG `WidgetComponent`s on the player character
  (`BP_PlayerCharacter_C_*.WidgetComponent_*`), pooled by native `UInteractionWidgetDisplay`.
  Widget: `WBP_CUI_InteractionInfo_C` (also `WBP_CUI_InteractionFuel_C`).
- Space = Screen (1), DrawSize 500x500. The game sets the component's world location to the
  interactable every frame. Screen space projects that point to the flat viewport, which is why
  the glyphs swam in VR.
- Only ~2-5 live at a time.

## Why the obvious fix fails

`SetWidgetSpace` is an inline setter (WidgetComponent.h:340). The `FWidgetRenderer` World space
needs is created only in `OnRegister` when Space != Screen (WidgetComponent.cpp:948-960), and
`DrawWidgetToRenderTarget` returns early without it (~1385). So switching a registered Screen
component to World draws nothing.

## What works

For each game glyph:

1. `owner:AddComponentByClass(WidgetComponent, true, xf, true)` with deferred finish
   (Actor.h:1965). `xf = game:K2_GetComponentToWorld()`, because `FinishAddComponent` always applies the
   transform (ActorConstruction.cpp:1319).
2. `SetWidgetSpace(0)` **before** `owner:FinishAddComponent(mine, true, xf)` (Actor.h:1978), so
   OnRegister builds the renderer. Then `SetDrawSize`, `SetTwoSided(true)`, `SetWidget(game widget)`
   (the same widget instance, so the game's text/icon updates show).
3. Switch the game component to World (`SetWidgetSpace(0)`). `UpdateWidgetOnScreen` only keeps it
   on the screen layer while Space == Screen (WidgetComponent.cpp:1296), and it has no renderer,
   so it disappears. Only our copy shows.
4. Each post-engine tick: place the copy at the game component's location pushed 15 cm toward the
   camera, face the camera (`FindLookAtRotation`), mirror the game component's `IsVisible`.
   Scale = 30 cm / draw height.
5. Destroy the copy with `K2_DestroyComponent(owner)` when the game component goes away.

Pitfall hit: the copies are also WidgetComponents on the player, so a scan of the class must skip
our own components or it copies copies (187 runaway copies in one run).

## Open for the product version

- Size: slightly larger than 30 cm.
- Push-toward-camera 15 cm vs. anchoring on the button face; pairing with fingertip aim.
- Pool reuse: the copy follows the game's widget changes (`rewidget`), not yet seen in a run.
