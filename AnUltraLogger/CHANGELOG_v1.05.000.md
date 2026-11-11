# An Ultra Logger v1.05.000 — unified configuration and UI overhaul

## Interface
- Centered the addon title/version in the main window header.
- Moved the selectable-report helper to the former title position and replaced its old location with a blue Config button.
- CPU profiling state is shown in the top-right corner; OFF is red and ON is green, based on the live `scriptProfile` CVar.
- Added a single scrollable Config page, with general settings, diagnostics, thresholds/retention, and system actions.
- Added consistent separator lines to status, incident, transition, and login reports without removing diagnostic fields.

## Configuration and safety
- Added a soft-disable setting that pauses diagnostic recording without unloading AUL; `/aul` and Config remain available for re-enabling it.
- Added independent controls for chat warnings, stall incidents, transitions, login captures, deep memory diagnostics, rolling CPU history, and header helper visibility.
- Added validated numeric settings for existing thresholds, intervals, observation windows, report row counts, and retention limits.
- Added confirmed Reset to Defaults. It restores settings only, preserves diagnostic history, and does not modify `scriptProfile`.
- Added confirmation dialogs for Clear, Reload UI, and CPU profiling changes. Profiling changes explain their performance impact and reload requirement.
- Added `/aul config`, `/aul active on|off`, `/aul chat on|off`, and `/aul reset`.

## Compatibility and defaults
- Preserves the existing defaults: stall threshold 1.00s, chat warning threshold 2.00s, CPU interval 3.00s, deep memory OFF, memory interval 15.00s, transition window 15.00s, login capture 120.00s, chat warnings ON, and existing retention limits.
- Newly added behavior switches default ON to preserve current recording behavior; rolling CPU history and the header helper also default ON.
- SavedVariables schema is now 5; existing SavedVariables and historical records are preserved during upgrade and configuration reset.
- Dynamic addon inventory remains live and contains no bundled personal addon list.
- WoW 3.3.5a / Interface 30300.
