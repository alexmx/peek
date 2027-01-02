# Peek

## What is Peek?

Peek is a macOS CLI tool and MCP server for inspecting and automating native application windows. It provides accessibility tree inspection, element search, UI interaction (click, type, actions), menu bar control, screenshots, and app lifecycle control (launch/quit).

## Project Structure

```
peek/
├── Package.swift                    # SPM manifest (macOS 15+, Swift 6.4)
├── Sources/Peek/
│   ├── Peek.swift                   # @main entry point, registers all subcommands
│   ├── Commands/                    # One file per CLI command
│   ├── Managers/                    # Core business logic (stateless enum singletons)
│   ├── Models/                      # Data types (AXNode, WindowInfo, PeekError, etc.)
│   ├── MCP/
│   │   └── PeekTools.swift          # MCP tool definitions, mirrors CLI 1:1
│   └── Utilities/                   # AX helpers, key mapping, output formatting
└── Tests/
    ├── PeekTests/                   # Unit tests (Swift Testing), run by `swift test`
    └── Smoke/                       # `peek run` and activation scenarios against a real app (see Verify)
```

## Build & Run

```bash
swift build
swift run peek <command> [options]
```

**Requirements:** macOS 15+ to run; Swift 6.4 (Xcode 27) to build, as CI does.

**Dependencies:**
- `swift-argument-parser` — CLI argument parsing
- `swift-cli-mcp` — MCP server framework

## Version Management & Releases

**Version Source:** `.peek-version` file in repository root

- Single source of truth for version number (e.g., `1.0.0` or `dev`)
- `Sources/Peek/Version.swift` defines `peekVersion` constant (defaults to "dev" for local builds)
- GitHub Actions reads `.peek-version`, generates `Version.swift` with actual version, then builds release binary
- CLI exposes version via `peek --version`

**Release Process:**

1. Update `.peek-version` with new version (e.g., `1.0.0`)
2. Commit and push to main

That's it — pushing a change to `.peek-version` automatically runs the "Release" workflow (`.github/workflows/release.yml`; also runnable manually via `workflow_dispatch`), which:

- Creates the git tag and builds the universal binary (skips if the tag already exists)
- Publishes the GitHub release
- Updates the Homebrew formula in the `homebrew-tools` repository with the new version and SHA256

**Homebrew Distribution:**

Users install via:
```bash
brew tap alexmx/tools
brew install peek
```

Formula location: `alexmx/homebrew-tools/Formula/peek.rb`

## Commands

All commands support `--format json` for JSON output (default: text). Most commands accept window targeting via `--app <name>`, `--pid <pid>`, or positional `<window-id>`.

Window-less UI (Dock, Control Center, status-menu helpers) is addressable by `--app`/`--pid` — `find`/`tree`/`action` scope to the AXApplication root. Not listed by `peek apps`. A Dock item's badge (AXStatusLabel) is reported as its `value` — `find --app Dock --value 3`.

Spotlight on macOS 27 is a panel of `Siri AI.app` (`com.apple.campo`, localized "Siri"), not a Spotlight process: `find --app Siri` / `tree --app Siri` read it while it's open. It dismisses when it loses focus, so open it and read it back to back. Another app is also localized "Siri" (CoreServices/Siri.app); `--app` prefers the one owning a window. For any other unnamed overlay, `move` over it reports the owning app (`owner.pid`).

Xcode Device Hub windows bridge the simulated device's accessibility tree: `find`/`tree`/`action` reach the iOS app's elements, and `action --do Press` works on them. Device Hub reports a landscape device's frames rotated into portrait space; peek maps them back onto the screen (`TouchHost.FrameCorrection`), so frames are clickable. Upside-down portrait frames stay rotated 180° (nothing in the tree reveals that orientation). An app that isn't full screen (a resized window, Stage Manager, side-by-side) is reported relative to its own window with the window's position dropped, in any orientation: frames come back shifted by the window's offset, so maximize the app before coordinate work (`action --do Press` is unaffected). Out-of-process iOS UI (document picker, share sheet) isn't bridged — only its "dismiss popup" backdrop.

Device Hub input: keys reach the device only with Device Hub's **Capture Keyboard** toggle on (an AX checkbox — `action --do Press --title "Capture Keyboard"`). `key`/`type`/`click` press modifier keys as separate key events, like a real keyboard, because Device Hub drops ⌘/⇧ sent only as event flags (with Simulate Trackpad on, ⌘-click and shift-click then multi-select on the device). Hover (`move`) reaches the device only with Device > Simulate Trackpad or Mouse on. Back-swipes: start `drag` mid-content, not at a pane's edge.

Sheets, including an alert on a sheet, are reachable by their own window ID and lie in their window's tree; a hit-test tries them before the content under them. macOS 27 draws an alert sheet in an extra on-screen window with no accessibility element, in front: `--app`/`--pid` pass over a window accessibility can't reach for the next one (`WindowTarget.frontmostMatch`), and activation doesn't count it against the target. With no normal window on screen, they take the app's frontmost open panel, or window that floats, before a closed or minimized window, and before the whole app.

Coordinate commands (`click`/`drag`/`scroll`) with a target verify the point lands on that app/window — asking AppKit which window a click there would go to (`windowReceivingClick`), so a floating panel counts and the Dock's click-through overlay doesn't, and a window's own sheets count as that window (`InteractionManager.isAttached`) — raising an occluded target window, or erroring (`coordinateOffTarget`) when the coordinates are stale or over another window. For `drag` only the start point is checked: the press decides what's dragged, and the drop may land anywhere (a window moved or resized outward, a drop onto another app). This guards both the CLI and MCP paths.

### Discovery
- **apps** — List running apps and windows, off-screen ones (minimized, other Space) included with `isOnScreen` false — CLI and MCP alike. `--app` to filter by name; it also lists a matching app without a Dock icon that has a normal window, and when the app is running with none to list, a note says so (on stderr with JSON/TOON, a second text block in MCP). `--include-panels` adds non-standard windows (menu-bar panels, status items, small utility windows) and the accessory apps owning them, with a per-window `layer` (0 = normal, 25 = status item, 101 = menu/panel).

### Inspection
- **tree** — Accessibility tree of a window. `--depth` to limit traversal (CLI default: full tree; MCP default: 5).
- **find** — Search elements by `--role`, `--title`, `--value`, `--desc`, `--enabled`, `--focused`, or hit-test with `--x`/`--y`. `--title` matches AXTitle OR AXDescription. `--focused` (works alone) finds the element the app has focused; `find` and `tree` mark it `focused`, and it's left out elsewhere. It's the app's `AXFocusedUIElement`, read once per walk (`AXReader.isFocused`), not each element's `AXFocused`, which tables set on many cells at once; `text`, `menu` and `action` without `--verify` don't read it. An app in the background has a focused element too, so it says where keys go only while the app has the keyboard (`sentTo`). Some apps name none (Chrome). `--limit N` stops after N matches (use `--limit 1` for existence checks).
- **text** — Read an element's full text, including parameterized text (AXStringForRange) that `find`/`tree` show as empty or a capped preview (SwiftUI/NavigableStaticText). Selects its element like `action`: by `--role`/`--title`/`--value`/`--desc`, an exact label before the first partial match. `--offset`/`--length` page large text. `--bounds` adds the screen rect of the read range (AXBoundsForRange) for click/drag targeting; `--selection` adds the live caret/selection range; `--substring <text>` locates the first occurrence at/after `--offset` (advance `--offset` to page occurrences) — pair with `--bounds` for a clickable rect.
- **menu** — Menu bar structure. `--find` searches items, `--click` triggers an item (first enabled match, exact title preferred; accepts a full path like `File > Open Recent > Clear Menu`, or combine with `--path` to scope — disambiguates titles repeated across menus), `--path` returns just a scoped submenu (e.g. `--path Debug`) to avoid dumping the full menu tree on large apps. `--extras` targets the status-item bar (NSStatusItem / SwiftUI MenuBarExtra `.menu` style) instead of the main menu — inspect it, or `--click` a status item to open its menu (read the opened menu with a follow-up `--extras` call). Each status item carries `visible` and, unless hidden, its `frame` in screen points; menu items carry neither, and an icon with no label is listed as `(no label)`. When the menu bar is full, macOS hides items and gives them all one position that isn't theirs, so `visible` comes from a hit-test (`AXReader.isOnTop`), and is false for a covered item too; it's left out when the hit-test can't tell (some system items, an app that doesn't answer). `--click` leaves the item's app active, even after its panel closes; a real click (`click --x --y` at the frame's centre, without a target, which would activate the app and then refuse the point) doesn't. Status items whose label lives only in AXDescription surface by that label; system extras (Wi-Fi, clock, Control Center) are owned by MenuBarAgent on macOS 27 (`--app MenuBarAgent`; ControlCenter/SystemUIServer before), so target that, not the app. macOS 27 hosts every status item in MenuBarAgent, at most 10 per app; the app's own extras bar holds only the ones showing, and is missing when none is. `AccessibilityManager.statusItems` combines the two, so the app's `--app`/`--pid` finds hidden items too. One that only MenuBarAgent has opens with `--click`, but its opened menu isn't in the tree — only hit-testable — so capture it or click its items by coordinates. The MCP variant soft-caps no-arg responses.

### Interaction
- **click** — Click at `--x`/`--y` screen coordinates. `--count 2`/`3` for double/triple click (word/line selection in text views). `--button right` for right-click (opens context menus). `--modifiers` holds keys during the click (cmd, shift, option, control, fn; space/comma-separated) — shift-click for range select, cmd-click to toggle / open in background. `--hold-ms N` keeps the press down N ms (max 5000) for a long-press (~600) — iOS context menus in Device Hub / Simulator, Dock icon menus on the Mac (much longer puts iOS Home Screen icons into edit mode); with `--count`, holds the last press.
- **move** — Move cursor to `--x`/`--y` (no click). Drives hover state, tooltips, Dock magnification. `--from-x`/`--from-y` + `--steps N` for smoothed motion; `--dwell-ms` holds at destination so hover renders (max 30000). Returns `cursor` (OS-reported position) and `element` (system-wide AX hit-test under cursor; null over empty desktop, role `unknown` if it doesn't answer), plus `owner` (`pid`/`app`/`bundleID` of the process owning that element — the `--pid` for UI no window listing names).
- **drag** — Drag between two screen points with `--from-x`/`--from-y`/`--to-x`/`--to-y`. For drag-reorder, drag-and-drop, marquee selection, window resizing. `--hold-ms N` holds still before moving (default 100; ~500+ is a long-press, which iOS drag-and-drop needs to lift an item). `--steps`/`--duration-ms` pace the move, like scroll (max 3000 steps, 30000 ms for drag, scroll and move).
- **scroll** — Scroll at `--x`/`--y` screen coordinates with `--delta-y` (required) and `--delta-x` (optional). Default is an instant jump; `--steps N` (and/or `--duration-ms`) spreads it across phased events for smooth animated motion (total delta unchanged). Over Xcode Device Hub / Simulator windows it swipes like a finger instead (they ignore wheel scrolls unless Device Hub's Device > Simulate Trackpad or Mouse is on, which also reverses them); `--drag` / `--no-drag` override. The result's `mode` (`wheel`/`drag`) says which ran. Wheel deltas are points scrolled in the app; a swipe's delta is finger travel in Mac screen points (content moves ~delta / device scale, minus touch slop). Swipes ease in/out, hold before lifting (no momentum fling), and are paced by `--steps`/`--duration-ms` (default 0.3–1s).
- **type** — Type `--text` via keyboard events. `--delay-ms` per-character delay (default 5). With a target, `type` and `key` activate it, then send nothing and fail (`keysOffTarget`) unless its app has the keyboard; without one, keys go to whatever has it. A non-activating panel (Spotlight, a clipboard manager) can have the keyboard while another app is in front, so the check is `KeyboardFocus`, not the front app. `--require-focus` (`require_focus` in MCP and on `run`'s `type`/`key` steps) never activates: it sends only if the target already has the keyboard, and a target window must be its app's focused one. `type`, in a `run` too, stops with the number typed (`typingInterrupted`) if the target loses the keyboard; a key sent at that very moment can still land elsewhere. The result's `sentTo` names the app that had the keyboard.
- **key** — Send a single key chord. `--key` is a single character or named key (escape, tab, return, delete, arrows, home, end, pageup, pagedown, f1-f12, space). `--modifiers` accepts cmd, shift, option, control, fn.
- **action** — Perform an AX action (`--do Press|Confirm|Cancel|ShowMenu|Increment|Decrement|Raise|Select`) on elements matched by `--role`/`--title`/`--value`/`--desc` — an exact label before the first partial match, and among equal ones the front sheet's before the content under it (`AccessibilityManager.candidates`, shared with `text` and every `run` step that names an element; `find`, `tree` and `--all` keep tree order). `--all` for all matches. `Select` sets AXSelected for rows/items (NSOutlineView/NSTableView/source lists) that have no AXPress — match the row's label and it climbs to the selectable row. `--verify tree|diff|none` (default `none`) atomically captures post-action state; a focus move is a change in the diff, except between elements with the same role, label and position, of which the diff compares only the first. An app that doesn't give its focus in one of the snapshots shows as a move too. Tune via `--depth` and `--delay` (default 0.15s). When the action closes its window, an `--app`/`--pid` target's snapshot is of the window then in front, without activating the app, or of the bare app when none can be read; with a window ID it's an error. An app can answer a press that worked with a general failure (`AXError.failure`; SwiftUI does when a button leaves the window in its own press beside a `TextEditor`), so that answer is `ActionReply.unconfirmed`, not a failed action: without `--verify` it's an error saying to check before repeating, with it the snapshot comes back with a `warning`, `--all` goes on to the other matches, and a `run`'s `press` passes with a note for a later `expect` to settle. `menu --click` reports it as `action` does. Text output shows the snapshot only with that warning; otherwise use `--format json`. If `--all` fails partway, the error says how many were done.
- **activate** — Bring app to foreground. When macOS refuses the request (it does for a bare executable outside an app bundle), the retry sets the app's `AXFrontmost`, which the app honours; every command that brings a target forward goes through this. A target window counts as in front with its own sheets above it (and windows with no AX element, as macOS 27 draws for an alert sheet), but not another of the app's top-level windows. A background tab, given by window ID, is selected first (`WindowTabs`), for every command that activates its target by window ID except `action --do ShowMenu`, which looks the window up before activating: accessibility doesn't expose its window, only the tab bar in front of it, whose tabs carry no window ID, so the tab is matched by title. When another tab or unreachable window has the same title, nothing is pressed and it's an error. An in-app tab view looks the same as a tab bar, and its selected tab can have the window's title too (settings windows), so a tab bar is one where every tab also has the title of one of the app's windows; a bar with a custom-named tab isn't recognised. If no tab matches, it looks again after activating the app, which can switch Space and bring the tab into view.
- **launch** — Launch an app by `--bundle-id`, `--name`, or `--path`. `--wait-for-window` blocks until an AX-visible window appears (10s budget) and includes `windowID`/`windowTitle` in the result — skip a follow-up `apps` call. `--documents` opens files in the app via `application:openURLs:` — one call instead of launch → File → Open dialog. Accepts paths (absolute or `~/`) and URLs (`file://`, `http://`, custom schemes).
- **quit** — Terminate a running app by `--pid`, `--bundle-id`, or `--name`. `--force` uses forceTerminate.
- **run** — Run several steps from JSON (a file or stdin; MCP: `peek_run`), stopping at the first that fails: exit 1, the reason, similar elements on screen (role plus the field holding the text, `{"role": "StaticText", "value": "Idle"}` — a field other than the one searched means search by that one), a screenshot, and the later steps reported as not run. Target: exactly one of `app`, `pid` or `window_id`. Steps: `expect` (or `absent: true`; `focused: true`, alone or with other fields, for the element the app has focused), `press`, `click`, `scroll`, `type`, `key`, `capture`. Steps naming an element (`role`/`title`/`value`/`desc`) wait for it (`timeout`, default 2s); `click`/`scroll` go to its centre plus `dx`/`dy`, or to `x`/`y`. A typo in any step fails before the first one runs (`RunPlan` decodes strictly). `absent` looks in all the app's windows macOS exposes (not background tabs, nor windows on another Space while the app has one here), and never passes because the app quit, froze or only partly answered. A window macOS lists but doesn't expose fails the step rather than pass: with `window_id`, that window as a background tab or on another Space; without, an app whose every window is on another Space or closed but kept in memory (so checking that an app's last window closed fails for apps that keep it). It never activates the app. `type`/`key` fail if the app, or with `window_id` that window, can't be brought to the front; the standalone commands only require the app to have the keyboard. No step starts or acts on the app after 120s or cancellation; a step already typing finishes unless the app loses the keyboard, and a failure then adds a screenshot. `peek_run` calls take turns (`Turns`), since they share the keyboard. `StepRunner` holds the rules and reaches the app only through `RunActions`, so they're tested without one. A failed `peek_run` isn't an MCP error (those can't carry an image): its first block is a one-line summary, then the report; read `ok`.

### Monitoring
- **capture** — Screenshot to PNG. `--output` path, `--x`/`--y`/`--width`/`--height` to crop (window-relative points). Menu-bar panels (MenuBarExtra): get the id from `apps --include-panels` and capture by explicit window id — a panel's backing store persists after it dismisses, so the capture works even once it's closed (no racing the dismiss; content reflects the last open state).

### System
- **doctor** — Check Accessibility/Screen Recording permissions. `--prompt` to open System Settings.
- **mcp** — Start MCP server. `--setup` for integration instructions.

## Swift Style

- Swift 6.4 with modern concurrency

## Adding a New Command

1. Create `Sources/Peek/Commands/NewCommand.swift` implementing `AsyncParsableCommand`
2. Add it as a subcommand in `Peek.swift`
3. Put business logic in an existing or new manager under `Managers/`
4. Add the corresponding MCP tool in `MCP/PeekTools.swift`
5. Add any new model types under `Models/`

## App state

`NSWorkspace` only refreshes on the main thread, and commands and MCP tools run off it: read there, it stays what it was first, which had the MCP server typing into the wrong app. Get the app in front from `InteractionManager.frontmostApp`, the one that has the keyboard from `KeyboardFocus` (private API; accessibility's system-wide focused app always fails on macOS 27), the running apps from `AppManager.runningApps`, and an app by process ID from `AppManager.application(pid:)`.

## Screen Capture

Never call ScreenCaptureKit or `CGWindowListCreateImage` from peek's own process. Both go through the system's `replayd`, which identifies clients by executable path: two long-running peek processes from the same binary (MCP servers for two Claude sessions) knock each other's connection out in a loop, pinning `replayd` at ~90% CPU and hanging every capture from that binary. Run such work in a short-lived child via `ChildProcess` — window capture uses `/usr/sbin/screencapture`, the Screen Recording probe the hidden `peek screen-capture-probe` subcommand.

## Time limits

An accessibility read can't be interrupted: racing it against a timer still waits for it. Limit work made of many reads from the inside — walk a tree through an `AXReader`, which checks an `AXDeadline` between reads, throws `appNotResponding` when the app being read doesn't answer (`appQuit` when it's gone), and passes over single elements and other processes that don't (a tree can contain both; `skippedAny` says whether it did, so "not found" isn't taken for "not there"). How long an app may stay silent is decided only in `AXBridge.answer`. The exception proves it: a quick check that only helps choose or confirm a window (`AXBridge.reaches`, `topLevelWindowIDs`) gives up after 0.25s and says "don't know", never "not responding" — the command's own read reports a silent app, so a full wait there would double the time to say so. Use `withTimeout` in `PeekTools.swift` only for work that stops when cancelled.

## Verify

```bash
swiftformat --lint . && swift test
```

After changing `run`/`peek_run`, the window and element search, targeting or activation, also run the smoke scenarios against a real app:

```bash
Tests/Smoke/smoke.py            # or name scenarios; --peek PATH tests another build
```

It builds peek, `Tests/Smoke/SmokeApp.swift` and `Tests/Smoke/PanelApp.swift` (status items and a non-activating panel), and takes over the mouse and keyboard for a minute or two, so it isn't part of `swift test` or CI. It needs Accessibility and Screen Recording for the terminal. Keystrokes go only to those apps, which have no menus.

## Formatting

```bash
swiftformat .
```
