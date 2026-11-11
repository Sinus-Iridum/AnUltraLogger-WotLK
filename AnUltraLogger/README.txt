An Ultra Logger (AnUltraLogger) v1.05.001
WoW 3.3.5a / Interface 30300
Author / Maintainer: Sinus_Iridum

PURPOSE
=======
An Ultra Logger is a diagnostic addon for investigating stalls around login,
PLAYER_ENTERING_WORLD, map/instance transitions, and addon initialization in
large WoW 3.3.5a addon setups.

v1.05.001 CPU PROFILING CONTROLS FIX
====================================
- Shows separate Enable CPU Profiling and Disable CPU Profiling buttons side by
  side in Config. Both controls remain visible; the action that matches the
  current CVar state is disabled to prevent redundant changes.
- Each button opens its own confirmation and reload flow. The displayed state
  is refreshed from the actual `scriptProfile` CVar.

v1.05.000 UNIFIED CONFIGURATION + UI OVERHAUL
================================================
- Centers the title/version, moves the selectable-text hint to the upper-left,
  adds a blue Config button, and colors live CPU profiling status red (OFF) or
  green (ON).
- Adds one scrollable Config page with soft-disable, independent chat warnings,
  recording toggles, deep-memory and CPU-history options, thresholds, sampling
  intervals, observation windows, retention settings, and system actions.
- Soft-disable pauses collection without unloading AUL; `/aul` and Config remain
  available so the logger can be re-enabled.
- Reset to Defaults requires confirmation, restores settings only, preserves all
  diagnostic history, and does not change the global `scriptProfile` CVar.
- Clear, Reload UI, and CPU profiling changes require confirmation. Profiling
  controls explain the performance impact and reload requirement.
- Adds separators to key report sections without removing diagnostic fields.
- Preserves the v1.04 dynamic addon inventory and timing-anchor safeguards.
- All previous defaults are preserved. New recording toggles default ON,
  rolling CPU history defaults ON, and the selectable-report helper defaults ON.

v1.04.000 DYNAMIC ADDON INVENTORY + SAFER TIMELINE CORRELATION
===============================================================
- Removes the bundled personalized static addon watchlist and replaces it with
  a live inventory of addons enabled for the current character. Disabled addons
  are omitted, even if WoW keeps them loaded until `/reload`.
- Removes audit labels from runtime CPU reports; the addon no longer ships with
  personal addon names, ranks, or setup-specific test notes.
- Suppresses unreliable stall markers in login/transition timelines, including
  misleading markers already present in saved v1.03 captures. The related
  incident remains visible separately with its timestamp and uncertainty label.
- Keeps nearby addon-load evidence anchored to the detection/resume time when
  the estimated stall start is unreliable.
- Preserves existing SavedVariables and prior incident histories.

v1.03.000 LOGIN CAPTURE + STRICT STALL-WINDOW VALIDATION
========================================================
- Retains a rolling history of CPU profiler snapshots (up to 180 seconds / 80
  samples) and selects the nearest snapshot at or before the estimated stall
  start. A sample taken after the estimated start is never treated as a full
  pre-stall baseline.
- Captures the frame-resumption timestamp before CPU/memory scans, so AUL's
  own diagnostic overhead does not extend the measured wall-stall duration.
- Compares the `OnUpdate` elapsed value with the `GetTime()` gap. If they
  disagree materially, AUL marks the timing anchor uncertain and withholds
  per-addon CPU/memory attribution rather than guessing.
- Reports baseline source, sample uptimes, pre-stall gap, post-resume snapshot
  gap, and window quality. Wall-time CPU ratios are shown only when the sampling
  boundaries closely align with the measured stall. Profiler/deep-mode changes
  invalidate comparisons that cross those changes.
- Adds a 120-second login initialization capture with negative-offset events
  immediately preceding PLAYER_LOGIN, a separate PLAYER_ENTERING_WORLD marker,
  ADDON_LOADED events, and correlated stall incidents.
- Use `/aul login` or the new Login UI tab to inspect the active/latest login
  capture. `/aul export` includes the latest login timeline.
- Transition CPU comparisons now reject stale/late baselines and insufficient
  observation coverage instead of labelling partial windows as valid.
- Deep memory diagnostics remain OFF by default. A memory comparison requires
  a valid pre-stall baseline, a post-resume snapshot, and a consistent timing
  anchor. Missing prerequisites are reported explicitly.
- SavedVariables schema upgraded to 4; existing incident and transition
  records/settings are retained. Up to 10 login captures are saved.

v1.02.000 LIGHTWEIGHT DIAGNOSTICS UPDATE
========================================
- Per-addon memory attribution is OFF by default to avoid expensive
  UpdateAddOnMemoryUsage scans during ordinary monitoring.
- Stall detection, event logging/compression, CPU attribution, transition
  timelines, incident correlation, and A/B notes continue to work with deep
  memory diagnostics disabled.
- Added `/aul deep on|off` (also `/aul memory on|off`) to opt into per-addon
  memory snapshots only when investigating memory behavior. `/aul deep status`
  reports the current setting.
- Enabling deep diagnostics takes an immediate baseline and reports its measured
  cost. Further snapshots can introduce measurable UI pauses on large addon sets.
- Reports explicitly distinguish disabled/unavailable memory attribution from
  a real zero memory delta, and show baseline/final snapshot overhead when known.
- SavedVariables are preserved; the new deepDiagnostics setting defaults to OFF
  for existing profiles unless the user explicitly enables it.

v1.01.000 DIAGNOSTICS UPDATE
============================
- Correlates stall incidents with overlapping or immediately adjacent transition
  events. Adjacent links explicitly warn that event-handler ordering is uncertain.
- Adds a relative transition timeline, compressed repeated-event counts, and
  related stall markers.
- Compresses consecutive duplicate events such as WORLD_MAP_UPDATE x14.
- Highlights ADDON_LOADED events observed near a stall.
- Rejects stale CPU/memory baselines instead of presenting old deltas as if they
  were measured during the freeze.
- Reports wall-stall duration separately from measured summed addon CPU and the
  unaccounted difference. Unaccounted time is not proof that addons are innocent.
- Shows profiler state at capture time separately from current profiler state.
- Adds `/aul note <label>` and `/aul compare` for labelled A/B testing.
- Caches addon index/load information. In v1.01.000, periodic CPU snapshots were
  reduced to every 3 seconds and memory snapshots to every 15 seconds. In v1.02.000,
  per-addon memory snapshots are disabled by default; the 15-second interval applies
  only while deep diagnostics is explicitly enabled. Existing customized intervals
  are retained.
- Shows unknown zone state with the last known zone when available.
- Records whether a transition report was finalized later than its target window.

FIRST INSTALL
=============
1. Put the AnUltraLogger folder in Interface\AddOns\
2. For per-addon CPU profiling, enable the WoW profiler and reload:

   /console scriptProfile 1
   /reload

   Alternatively, open `/aul config` and use the CPU Profiling button; it asks
   for confirmation and reloads the UI. Profiling can reduce FPS.

   Per-addon memory attribution is OFF by default. Use `/aul deep on` only when you
   need memory comparisons; this can cause visible pauses on large addon sets.

3. Check the status:

   /aul status

4. Reproduce the freeze or map transition.
5. Inspect `/aul last`, `/aul transitions`, or `/aul export`.

COMMANDS
========
/aul                    Open/close the report window
/aul config             Open the unified configuration page
/aul active on|off      Soft-enable/disable AUL without unloading it
/aul chat on|off        Toggle chat warnings independently of recording
/aul reset              Reset configuration to defaults (confirmation required)
/aul last               Last recorded stall
/aul top                Current cumulative addon CPU leaders
/aul status             Logger/profiler status
/aul transitions        Latest completed transition report and timeline
/aul timeline           Alias for transitions
/aul login              Active/latest login initialization timeline (120s capture)
/aul addons             Current enabled-addon inventory (dynamic; disabled addons omitted)
/aul suspects           Legacy alias for /aul addons; not a culprit list
/aul export             Copyable recent multi-incident report
/aul note <label>       Label the current test condition for new records
/aul deep on|off        Toggle expensive per-addon memory attribution (default OFF)
/aul deep status        Show the current deep-diagnostics setting
/aul note               Show the current test label
/aul note clear         Clear the current test label
/aul compare            Group saved stalls/transitions by captured test label
/aul sample <1-10 sec> Change CPU profiler snapshot interval; lower is more precise but heavier
/aul threshold <sec>    Change stall recording threshold (default 1.00)
/aul notify <sec>       Change chat notification threshold (default 2.00)
/aul profile on|off     Change scriptProfile CVar (confirmation and reload)
/aul clear              Clear stored incidents/transitions/login captures (confirmed)
/aul help               Command help

A/B TEST EXAMPLE
================
Before the first condition:
   /aul note condition A - feature enabled

Reproduce the same route/transition several times. Then switch only the tested
setting and label the second condition:
   /aul note condition B - feature disabled

After collecting samples:
   /aul compare

The comparison groups records by the exact note captured when each record was
created. For useful results, keep the character, route, settings, and cache
conditions as consistent as practical.

SAVED DATA
==========
AUL stores recent compact records in the account-wide SavedVariables file:
WTF\Account\<ACCOUNT>\SavedVariables\AnUltraLogger.lua

It retains bounded incident, transition, session, and login-capture histories. The v1.03.000
schema upgrade preserves existing records and settings, saves up to 10 login captures,
and keeps per-addon memory attribution OFF unless explicitly enabled. v1.04.000 keeps
those records intact while removing the bundled personal watchlist; v1.05.000 advances
SavedVariables schema to 5, fills in defaults for new settings without overwriting existing
preferences, and adds the unified Config page and confirmed reset; uncertain legacy
stall markers are hidden from timeline display when their saved relation identifies an
invalid timing anchor. Default snapshot intervals remain lightweight.

IMPORTANT LIMITATIONS
====================
- AUL cannot execute Lua while the WoW Lua thread itself is blocked. It measures
  the frame gap and reads cumulative profiler counters immediately after the
  client resumes. The v1.03 timing-anchor check compares OnUpdate elapsed with
  GetTime; a mismatch deliberately invalidates attribution rather than guessing.
- Addon CPU coverage is a comparison, not a perfect accounting of wall time.
  A low ratio does not prove the remaining time was native client work; profiler
  limitations and addon work not represented by the counters are also possible.
- Positive addon memory deltas indicate measured changes in reported addon memory,
  not proof that an addon caused a stall or allocated every byte during it.
- In WoW 3.3.5a, the event arguments do not reliably distinguish initial login
  from `/reload`. AUL labels these as login/UI initialization rather than guessing.
- Transition event handling order can vary with other addons. AUL labels an
  immediately adjacent stall as correlated, with causality/order uncertain.

ADDON INVENTORY AND PRIVACY
===========================
The Addons view reads the current WoW 3.3.5a addon registry at display time.
It lists addons enabled for the current character or already loaded; disabled
addons are omitted when the client exposes their enable state. The distributed
AUL source contains no personalized addon-name watchlist or bundled suspect
rankings. This inventory does not identify culprits. Use valid runtime CPU
comparisons and repeated controlled A/B tests for diagnosis.

Historical incident, transition, and login-capture records are intentionally
preserved in SavedVariables and can contain addon names observed during prior
sessions. Review exported reports before posting them publicly if you want to
keep your local addon setup private.

TIMING-CORRELATION SAFEGUARD
===========================
When OnUpdate elapsed and GetTime disagree, AUL keeps the raw measurements but
does not place the stall at an exact offset in login or transition timelines.
Such incidents are listed separately with an uncertain timing label; proximity
to a transition is not reported as a confirmed overlap.

PROFILER OVERHEAD
=================
scriptProfile adds overhead to WoW. AUL samples CPU less frequently by default
and records the time spent in each snapshot so its own diagnostic cost is visible.
Per-addon memory scans are more expensive on large addon collections, so they are
disabled by default. Enable them only for targeted investigations with `/aul deep on`;
turn them off again with `/aul deep off`.
After diagnosis, profiling can be disabled:

   /console scriptProfile 0
   /reload
