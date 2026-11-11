# An Ultra Logger v1.05.001 — CPU profiling controls fix

- Replaced the single state-swapping CPU profiling button with two side-by-side controls: Enable CPU Profiling and Disable CPU Profiling.
- Both actions remain visible; the action matching the current `scriptProfile` CVar state is disabled.
- Each action retains its own confirmation dialog and UI reload behavior.
- The UI refreshes the button availability using the live CVar state.
- No defaults, saved diagnostic records, or other features were changed.
