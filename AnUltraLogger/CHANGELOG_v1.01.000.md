# An Ultra Logger v1.01.000 — diagnostics timeline

## Changed
- Added stall-to-transition correlation with explicit overlap/adjacency labels.
- Added relative transition timeline and linked stall markers.
- Compressed bursts of identical events and surfaced nearby `ADDON_LOADED` events.
- Added baseline-freshness validation for incident CPU/memory comparisons.
- Separated wall-stall duration from measured addon CPU and unaccounted difference.
- Made capture-time scriptProfile state explicit and stopped printing unavailable CPU deltas as zero.
- Added `/aul note <label>`, `/aul note clear`, and `/aul compare` for A/B testing.
- Added `/aul sample <1-10>` so users can trade profiler precision against overhead.
- Reduced default periodic CPU/memory snapshot frequency and cached addon index/load state.
- Added last-known-zone fallback and late-transition-finalization warnings.
- Preserved v1.00.000 saved records and migrated only unchanged default sampling intervals.

## Compatibility
- Target remains World of Warcraft 3.3.5a / Interface 30300.
- Public author/maintainer remains `Sinus_Iridum`.
- This is a new AUL project, not an upstream addon fork; no `Forked-from` version is claimed.
