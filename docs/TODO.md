# Dreadmoor VR to-do

Requests from headset testing that aren't planned yet. Move an item into a spec or plan when work starts.

## Gestures

- **Generator pull cord as a real pull (requested 2026-12-03).** Today, after fuelling the crane
  generator (BP_GraneGeneratorProxy_C), starting it means pulling the right stick back several times.
  Add an optional gesture: grab the cord and yank the hand back, with each pull counting as one stick
  pull. Keep the stick working as before (gesture is an option, not a replacement). First find in the
  generator's Blueprint how the stick pull is read (input action vs. axis value) so the gesture sends
  the same signal.

## Open from earlier sessions

- The intro cutscene fix (zero the CineCamera PostProcessBlendWeight) is headset-verified. Move it out
  of `diag_intro_pickup.lua` into the main scripts so it survives removing the diag script.
- World glyphs and finger aim: headset check of task 2, then tasks 3-5
  (docs/superpowers/plans/2026-12-02-world-glyphs-and-finger-aim.md).
- Check whether gameapi.interactables_in_range is always empty (InteractablesInRange read empty even
  while targeting worked).

## Known bugs
- Right eye shows slightly different ray-traced occlusion/shadowing than the left eye. Minor. Likely the per-eye ray-traced effects (AO/shadows) being computed from each eye's own offset view, so the parallax differs between eyes. Reported 2026-12-03.
