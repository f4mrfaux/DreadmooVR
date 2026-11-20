# 2026-11-19 live throttle, intro stereo, and panel interaction findings

## Evidence from the new-save session

- UEVR log: `%APPDATA%/UnrealVRMod/Dreadmoor-Win64-Shipping/log.txt`.
- The first-person boat gesture path repeatedly failed immediately after accepting the helm pose:
  `m3_gestures.lua:767: attempt to call a nil value (global 'vsub')`; its fail-safe then held
  first-person axes neutral. This directly explains why throttle (and steering on that same
  callback) could be unresponsive. M3 is loaded as its own Lua chunk; M2's same-named helpers are
  local to `m2_arms.lua` and cannot satisfy the references in M3.
- The fishing fight path also calls `vsub` at line 1112. It has the same latent undefined-local
  defect, so fix the shared M3 helper rather than patching only the boat branch.
- Added M3-local `vsub` and `vdot` helpers after the raw-pose rotation helper and deployed the Lua
  update with `tools/deploy.ps1 -NoPak`. Source and deployed `m3_gestures.lua` SHA-256 values match.
  This confirms file deployment only; it still needs Lua reload and headset verification.
- The log records `UpdateViewportRHI (embedded)` at 15:28:49 during the session. This does not say
  which eye rendered, which camera/sequence was active, or whether the right-eye view was submitted;
  it is insufficient to assign the intro-only blank eye to a specific game or UEVR cause.
- The VR input report shows both Frame controller poses valid for 99.53% of sampled ticks and
  ordinary button presses reaching the gamepad mapping. It does not contain UI pointer/click
  delivery or per-eye render telemetry.

## Hook crank follow-up

The same log contains hook-gun equip/aim messages, but no `hook out: crank live`, `crank
hand_from_point`, or `crank click` messages. This means it gives no evidence that the grapple-out
gate passed or that the crank detector queued a press; it cannot diagnose the XInput pulse itself.
The gate was silently converting component lookup/visibility errors into `false`. M3 now reports
the hook mesh state and tapper queue at a one-second rate, and reports synthetic trigger down/release
edges. The 60 ms trigger hold remains unchanged pending evidence from that instrumented run.

## Dam/panel interaction plan

The user reports the hand movement moves the highlight, but panel buttons do not reliably activate.
Treat pointing and activation as separate paths. A pointer highlight is not proof that the widget
received a click or the QTE's Enhanced Input action.

The user clarified that they had to use a desktop cursor click and that the crafting cursor has never
been tested. Therefore neither the cursor mapping nor any gesture-to-click route is currently
validated; the existing crafting cursor is only a code prototype.

Asset inspection narrows the two requested panels:

- The ship drydock table is `WBP_ShipUpgradesTable` and has its own `IMC_ShipUpdgradesTable`
  mapping context. Its UI has real button click handlers and a `IA_ShipUpgrade_CraftItem` action.
- The opening dam sequence is `BP_QTE_QuickTap_Damb` / `WBP_QTE_QuickTap_Damb`. The widget listens
  to `IA_QTE_LMB`, and the `IMC_QTE_Drag_UI` mapping binds that action to `LeftMouseButton`. A
  gamepad-only face-button press cannot substitute for the expected mouse click in this path.

The prototype now sends the mapped tracked-hand cursor to the viewport while either target widget
is visible (or the normal craft controller is active). A left index-finger poke sends a debounced
left click through the native plugin, gated on the game window being foreground; the detector
requires the index extended and middle/ring/pinky curled, then a forward push and pullback to rearm.
This is built and deployed locally; the headset interaction still needs validation. The cursor now
uses validated controller/HMD poses and holds its last valid location on tracking loss. The poke
threshold is a 4 cm forward push over at most 400 ms, with a minimum average speed of 0.10 m/s; it
requires 3.5 cm retraction to rearm. UI-widget checks are cached for 250 ms and run outside boat
and fishing modes, rather than assuming the pawn classifier always says `walking`. Logs report UI
gesture activation transitions and poke requests. Native click delivery remains foreground-window
gated and reports the `SendInput` result.

The inspected dam widget uses `IA_QTE_LMB`, mapped to left mouse in `IMC_QTE_Drag_UI`; the drydock
screen has its own input context. Keep activation routed through the foreground mouse click and
validate hover/highlight, one click per push, and actual QTE/table response separately. Headset
validation is still pending, including whether the cursor feels responsive and whether the dam
widget accepts the click under its active input context.

## Intro left-eye-only symptom

Reported behavior: intro cinematic is visible in the left eye while the right Frame eye is blank;
the right eye starts rendering when player control begins. No per-eye render events or sequence
camera changes are exposed in the captured runtime log. Next investigation should compare the active
camera/sequence and stereo callbacks before the player-control transition, then inspect UEVR's fake
stereo viewport behavior for that camera path. Avoid changing global stereo settings based on the
single `UpdateViewportRHI` entry.
