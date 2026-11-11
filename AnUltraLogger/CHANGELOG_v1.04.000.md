# An Ultra Logger v1.04.000 — dynamic addon inventory and safer timing links

## Fixed
- Removed the bundled static audit watchlist, including personalized addon names, ranks, and setup-specific A/B-test notes. The file is no longer shipped or loaded.
- Replaced the old suspect view with a dynamic inventory read from the WoW 3.3.5a addon registry when opened. It reports current loaded/enabled state and omits addons disabled for the current character.
- Removed static-audit badges and diagnosis wording from CPU reports. Runtime measurements and timing validity now stand on their own.
- Uncertain-timing stalls are no longer inserted into login/transition timelines at an estimated exact offset. They remain in separate related-incident lists with timestamps and an explicit uncertainty label.
- Transition links for uncertain stalls report proximity only and explicitly do not assert overlap.
- Nearby addon-load evidence for uncertain stalls is anchored to the detection/resume time, not the unreliable estimated stall start.
- Replaced the personalized A/B-test example in the README with generic labels and added a reminder to review exported diagnostic data before public posting.

## Compatibility
- World of Warcraft 3.3.5a / Interface 30300.
- CPU profiling and deep memory attribution remain optional; deep memory attribution is OFF by default.
