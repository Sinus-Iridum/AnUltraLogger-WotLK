# An Ultra Logger v1.03.000 — login capture and stall-window validation

## Changed
- Added a bounded rolling CPU snapshot history (up to 180 seconds / 80 samples) so stall analysis can select the nearest pre-stall profiler sample instead of relying only on a mutable latest baseline.
- Strictly reject CPU attribution when no pre-stall sample exists, the pre-stall baseline is stale, scriptProfile was off, or the comparison window cannot cover the stall.
- Capture the frame-resumption timestamp before CPU/memory diagnostics. Snapshot overhead is no longer added to the recorded wall-stall duration or used to shift the estimated stall start.
- Compare WoW's `OnUpdate` elapsed value with the monotonic `GetTime()` gap. If the two disagree beyond tolerance, mark the timing anchor uncertain and suppress per-addon attribution rather than guessing.
- Report CPU window quality, baseline source, pre-stall gap, post-resume snapshot gap, and profiler overhead separately. Wall-time ratios are shown only when sample timing is closely aligned.
- Tightened transition CPU validation: the baseline must be fresh, close enough to the trigger, and the measured window must cover the observed transition interval. Reports distinguish full, near-complete, and pre-transition-overlap windows.
- Added a 120-second login initialization capture beginning at `PLAYER_LOGIN`, with `PLAYER_ENTERING_WORLD` kept distinct, recent pre-login event seeding, compressed event timeline, and related-stall markers.
- Added `/aul login`, a Login tab in the report UI, login captures in `/aul export`, and bounded persistence of the latest 10 login captures.
- Kept deep per-addon memory attribution OFF by default. Memory comparisons now require a pre-stall baseline and a post-resume sample with a valid timing anchor; otherwise the reason is explicit.
- `/aul clear` now clears saved login captures in addition to incidents and transitions.
- Existing SavedVariables and prior incident/transition records are preserved; schema upgraded to 4.

## Compatibility
- World of Warcraft 3.3.5a / Interface 30300.
- Author / maintainer: `Sinus_Iridum`.
- This is a diagnostic update; it does not change other addons or their configurations.
