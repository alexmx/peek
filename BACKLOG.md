# Backlog

Ideas and known problems outside the change in progress.

- **`key`/`type` type into whatever app is in front** when they can't bring the target forward (`WindowTarget.activate(strict: false)`). Running steps with `peek run` stops instead. Make the standalone commands stop too, keeping a way for floating panels whose app never comes to the front.
- **`window_id` and an open sheet:** with a `window_id`, `click`/`scroll`/`type`/`key` likely refuse while the window shows a sheet, which is a window of its own in front (`isTopmostInLayer`, `ensureOnTarget`). Accept the window's own sheets as being in front. Unverified: needs real input to test.
- **Lint depends on the home folder:** `swiftformat --lint .` passes only with `--test-case-name-format standard-identifiers` from `~/.swiftformat`. Elsewhere 23 files fail `swiftTestingTestCaseNames`. Put the option in the repo's `.swiftformat`. CI only runs `swift test`, so it doesn't notice.
