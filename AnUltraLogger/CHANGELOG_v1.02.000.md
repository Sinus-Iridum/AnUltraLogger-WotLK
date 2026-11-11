# An Ultra Logger v1.02.000 — lightweight diagnostics

## Changed
- Disabled per-addon memory attribution by default.
- Kept ordinary stall timing, event compression, CPU profiling, transition timelines, incident correlation, and A/B test notes active without per-addon memory scans.
- Added `/aul deep on|off` and `/aul deep status` (with `/aul memory` alias) for explicit opt-in memory diagnostics.
- Enabling deep diagnostics takes a measured baseline and warns about potential UI pauses.
- Reports distinguish intentionally skipped memory attribution from unavailable data and from a measured zero delta.
- Reports show known baseline/final memory snapshot overhead separately and total it when possible.
- Existing SavedVariables are retained; the new setting defaults to OFF.

## Compatibility
- World of Warcraft 3.3.5a / Interface 30300.
- Author / maintainer: `Sinus_Iridum`.
- No upstream fork-source version is claimed: An Ultra Logger is a new addon project rather than a fork of a separately versioned upstream addon.
