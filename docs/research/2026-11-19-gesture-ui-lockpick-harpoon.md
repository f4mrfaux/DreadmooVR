# UI, lockpicking, and harpoon gesture pass

## Asset evidence

Re-dumped the current game's cooked widgets with `tools/re/bpdump.py` and inspected input mapping
contexts with `tools/re/imc.py`:

- `WBP_QTE_WaterPump` reads `IA_QTE_Axis` vertical movement and calls `TryMouseTakeover` with
  `DeltaY`; mouse travel resets the gamepad hand-pull target. Its progress still uses the game's
  own `UpdateQTEValue` and `FinishQTE` path.
- `WBP_QTE_Lockpicking` calls `LockpickingActor.RotateLockpick(X)` from `IA_Look`, and toggles
  `LockpickingActor.bRotate` from `IA_QTE_Interact` press/release. `IMC_QTE_Lockpicking` maps
  `IA_Look` to MouseX and `IA_QTE_Previous` to D-pad left. The widget imports `IMC_QTE_Lockpicking`
  and the QTE interaction action. The A-button hold used by the gesture bridge is a gamepad
  interaction mapping assumption and needs headset validation.
- `WBP_QTE_Interact` binds `IA_QTE_Interact`; the poke bridge sends one short A pulse for this
  timed prompt. The QTE's own widget handles value/progress and completion.
- `GA_HarpoonAim` sets character aiming while the input is held and ends on input release.
  `GA_Harpoon` spawns one projectile from the view-derived launch transform and consumes harpoon
  ammo. The character input map associates PrimaryUse with right trigger and SecondaryUse with left
  trigger. The existing grapple-gun aim convention therefore carries over to harpoon aiming, while
  harpoon firing remains a discrete shot with no crank/reel phase.

## Gesture implementation

- Water-pump widget detection now activates the tracked left-hand cursor so vertical hand movement
  can enter the widget's mouse-takeover path. It does not send a generic click to the pump.
- A left index poke on `WBP_QTE_Interact` emits an 85 ms gamepad A pulse. Ship-upgrade and dam
  quick-tap pokes retain their foreground-gated mouse click path.
- While crafting, a supported gesture UI, or a QTE widget is active, M3 temporarily selects HMD
  aim and restores the configured aim method when the UI closes. Fishing QTE entry explicitly
  reasserts HMD aim, keeping rod/hand gestures from steering the game view.
- Dam/drydock mouse pokes now carry request IDs through the native plugin. The plugin confirms
  whether the game window was foreground and whether both `SendInput` edges were accepted; Lua
  gives the success haptic only after a confirmed two-event click. Partial clicks send a cleanup
  mouse-up. A queued event without a result times out without success feedback.
- If any known UI/QTE widget scan fails, M3 pauses ordinary gameplay gestures and native world
  pokes until all widget states can be read again. This prevents an unknown open prompt from
  falling through to weapon gestures. It also keeps HMD aim active while the UI state is uncertain.
- Lockpicking captures a head-yaw-aligned tracking frame when its widget appears. Horizontal left
  hand travel drives the left-stick look axis with a small deadzone and smoothing; a right thumb/index
  pinch with the other fingers open holds gamepad A to rotate the lock. Invalid/stale samples zero
  both controls. The frame is cleared when the widget closes.
- Harpoon uses a right index point to hold left-trigger aim. After the point is held for 120 ms,
  curling the index with the supporting fingers curled sends a 100 ms right-trigger shot and haptic.
  A new point pose is required before another shot. The bridge does not alter harpoon projectile
  origin, direction, ammo, or ability behavior.

## Validation status

These are code-level gesture routes based on the cooked asset paths and extracted input actions.
They have not been validated in the headset. Check the lockpicking A mapping and pick direction,
water-pump mouse takeover direction, one-shot harpoon gating/aim behavior, click acknowledgments,
QTE head-aim retention, and timed-interact QTE acceptance before calling these features complete.
The headset checklist is in
`docs/testing/m3-gesture-checklist.md`.

## World button, switch, and lever gesture

The walking-mode left index poke has a separate native-world interaction route. It asks the pawn's
`DrdPlayerInteractionComponent.GetCurrentInteractable()` for the selected target. Once that same
target has remained selected for 180 ms, it rechecks the target and calls the game's
`TryToStartInteraction(Pawn)` method directly. `BP_ShipSteeringWheel` uses this same component method
when a player pawn is possessed. This avoids synthesizing an X button through `on_xinput_get_state`,
which UEVR rebuilds after Lua callbacks. Known gesture UMG/QTE widgets are forcibly rescanned before
the native call, preventing the ordinary 250 ms widget-cache interval from routing a world poke
into a newly opened prompt. The dam/ship UMG mouse click and timed-QTE A pulse stay separate.
Only targets that resolve as `DrdInteractableComponent` with a readable `InteractHoldTime <= 0` are
eligible. Positive hold times need a paired release gesture and are skipped for now, preventing a
tap from leaving a held interaction active. Reflection failures, a rejected interaction, or a
missing target fail closed. The poke rearms only after the existing 3.5 cm hand retraction.

This follows the game's native interaction-component route, but is not proof every actor accepts the
call. `BP_DrdPlayerController`'s `IA_Interact` handler skips its hand-tool fallback when a current
target exists. The component's `TryToStartInteraction` return value gates haptics and reports
rejection. The reflection return type and direct call still need a live-game check. Validate with an
empty hand and an equipped tool before broad use. `BP_ElevatorButton` and ship interactables own
`DrdInteractableComponent` handlers; the wooden flume puzzle switch instead
exposes hook-projectile methods (`TryInteractWithHook`, `TryDragWithHook`, and mesh rotation). That
switch should continue using the game's hook mechanic. Confirm an elevator/drydock button and an
ordinary lever in the headset before claiming universal switch support.

## Review 2026-11-20 (fixed and open items)

Fixed, with regression tests in `tests/test_m3_smoke.lua`:

- Widget scans called `GetAllWidgetsOfClass` on `WidgetLayoutLibrary`; UE 5.6 defines it only on
  `UWidgetBlueprintLibrary` (`WidgetBlueprintLibrary.h`). Once any scanned QTE class had loaded,
  every scan errored, which with the fail-closed rule would have frozen all gameplay gestures.
- Water-pump, lockpick and boat frames took yaw from `atan2(2(wy+xz), 1-2(y^2+z^2))`, which pairs
  the forward axis with the right axis and under-reads yaw when the head is pitched (45 deg yaw at
  70 deg down read 19 deg). `head_yaw()` now uses the rotated forward axis, which is pitch- and
  roll-independent. The boat formula predates this pass.

Open, needs the headset or more evidence:

- **Water-pump cursor route.** `SetMouseLocation` warps the OS cursor. `FSceneViewport::OnMouseMove`
  (`SceneViewport.cpp`) only accumulates MouseX/Y axis deltas while the viewport has mouse capture,
  and captured, hidden-cursor input normally comes from raw input, which a cursor warp does not
  produce. `IA_QTE_Axis` has no decodable mapping (`imc.py` reads `IMC_QTE_WaterPump` as 0 mappings).
  If the pump does not respond, use relative `SendInput` mouse moves from the plugin or the
  `IA_QTE_GamepadPull` route instead.
- **`IA_QTE_Interact` = A is unproven.** No decoded IMC maps `IA_QTE_Interact` (or `IA_QTE_Next`);
  `IMC_CharacterMapping` maps A to `IA_Jump`. Watch for a jump on the timed-interact poke or lock
  rotation pinch.
- **Aim-method ownership.** M2 caches the last `VR_AimMethod` it wrote; M3 writes it for UI, guard
  and fishing QTE without updating that cache. A mode change while UI aim is active (UI -> fishing)
  can leave the configured aim instead of HMD until the next fishing QTE reasserts it.
