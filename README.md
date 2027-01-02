# Peek

> See and drive any Mac app — from your terminal or your AI agent.

<p align="center">
  <img width="1000" alt="peek pressing a Calculator button, capturing the UI diff, then snapping a screenshot" src="docs/demos/peek-action-diff.gif" />
</p>

Inspect any UI, click any button, fire any shortcut, drag any tab, type into any field, snap any window, hit-test any pixel. Peek does all of it with structured output — perfect for scripts and AI agents that need to know what just happened.

## See it in action

A complete automation — discover, act, verify, capture — in five calls. Run it yourself with the macOS Calculator.

### 1. Discover — launch the app and get its window handle

```bash
peek launch --name Calculator --wait-for-window --format json
{"pid":12345,"windowID":4977,"windowTitle":"Calculator", ...}
```

`--wait-for-window` blocks until an AX-visible window appears and returns the `windowID` directly. Skip the usual follow-up `peek apps` call.

### 2. Inspect — find the element you want to drive

```bash
peek find --app Calculator --role Button --title 5 --limit 1 --format json
[{"role":"Button","description":"5","frame":{"x":902,"y":422,"width":48,"height":48}}]
```

Read-only check. `--limit 1` stops at the first hit — a cheap existence test before committing to an action. `--title` matches AXTitle OR AXDescription, so labels and accessibility descriptions both resolve.

### 3. Act — press the button and capture what changed, atomically

```bash
peek action --app Calculator --do Press --role Button --title 5 --verify diff --format json
{
  "action": [{"role":"Button","description":"5", ...}],
  "diff": {
    "changed": [{"role":"StaticText","before":{"role":"StaticText","value":"‎0"},"after":{"role":"StaticText","value":"‎5"}}],
    "added":   [{"role":"Button","description":"Clear"}],
    "removed": [{"role":"Button","description":"All Clear"}]
  }
}
```

`--verify diff` snapshots the post-action tree and returns only the delta in the same call that pressed the button. No race window between acting and observing.

### 4. Screenshot the area — just the display

```bash
peek capture --app Calculator --output display.png --x 10 --y 86 --width 210 --height 42
```

`--x --y --width --height` crops in window-relative coordinates, so the same script works no matter where the user dragged the window. Drop straight into a test artifact or a PR comment.

### 5. Screenshot everything — the full window

```bash
peek capture --app Calculator --output calculator.png
```

Omit the crop flags for the whole window. Use the cropped shot for "did the display update?", the full shot for "here's the end state."

## Install

### Homebrew

```bash
brew install alexmx/tools/peek
```

### Mise

```bash
mise use --global github:alexmx/peek
```

## Requirements

- macOS 15.0 or later
- **Accessibility permission** for most commands
- **Screen Recording permission** for `peek capture`

Run `peek doctor --prompt` to check and request permissions.

## More examples

```bash
# Hit-test: what's behind this pixel?
peek find --app Xcode --x 280 --y 50

# Filter by AX attribute, not just title (System Settings stores labels in `value`)
peek find --app "System Settings" --value "General"

# Read text find/tree show as empty (SwiftUI static text), and get a word's clickable rect
peek text --app Notes --role TextArea --substring "Reminder" --bounds

# Read the menu bar and discover shortcuts
peek menu --app Safari --find "New Tab"

# Drive a status item (NSStatusItem / SwiftUI MenuBarExtra) the AX tree hides by default
peek menu --app YourApp --extras            # list status items
peek menu --app YourApp --extras --click "Sync"   # press one to open its menu

# Screenshot a menu-bar (MenuBarExtra) panel — open it once, then capture by window ID
peek apps --app YourApp --include-panels          # → window id (layer 101)
peek capture 5106 --output panel.png              # works even after the panel dismissed

# Fire any shortcut at a specific app — ⌘-combos, F-keys, Escape, arrows
peek key --key s --modifiers cmd --app TextEdit

# Run a known sequence in one call: stops at the first step that fails, with a screenshot
peek run steps.json

# Drag for reorder / drag-and-drop (positions from peek find)
peek drag --app Safari --from-x 420 --from-y 60 --to-x 220 --to-y 60
```

## Command reference

All commands accept `--format json` (default for MCP) or `--format toon` (token-optimised, ~30-50% smaller). Most accept a target via `--app NAME`, `--pid PID`, or a positional `<window-id>` (from `peek apps`).

### Discovery

| Command | Description | Key options |
|---|---|---|
| `apps` | List running applications and their windows | `--app NAME` filter (also finds apps without a Dock icon that have a normal window open); `--include-panels` adds non-standard windows (menu-bar panels, status items, small utility windows) and the accessory apps owning them, each with a `layer` (0 = normal, 25 = status item, 101 = menu/panel) |
| `launch` | Launch an app by bundle ID, name, or path | `--bundle-id` (preferred), `--name`, `--path`; `--wait-for-window` blocks until a window appears and returns `windowID`/`windowTitle`; `--documents <path-or-url> ...` opens files in the app via `application:openURLs:` |
| `quit` | Terminate a running app | `--pid` (preferred), `--bundle-id`, `--name`; `--force` |

### Inspection

| Command | Description | Key options |
|---|---|---|
| `tree` | Accessibility tree of a window | `--depth N` |
| `find` | Search elements by AX attributes or hit-test | `--role`, `--title` (matches AXTitle OR AXDescription), `--value`, `--desc`, `--enabled true\|false`, `--focused` (the element the app has focused); `--x --y` for hit-test; `--limit N` (use `--limit 1` for existence checks) |
| `text` | Read an element's full text, incl. parameterized (NavigableStaticText) text `find`/`tree` show as empty | `--role`/`--title`/`--value`/`--desc` to select; `--offset --length` to page; `--bounds` (screen rect of the range), `--selection` (caret/selection range), `--substring TEXT` (locate by content, pairs with `--bounds`) |
| `menu` | Inspect or click menu bar items | `--find QUERY`, `--path "Menu > Submenu"`, `--click TITLE` or `--click "Menu > Item"` (combine with `--path` to scope), `--extras` (status-item / menu bar extra bar; lists each item's screen position, or that it's hidden) |

### Interaction

| Command | Description | Key options |
|---|---|---|
| `action` | Find an element and perform an AX action | `--do Press\|Confirm\|Cancel\|ShowMenu\|Increment\|Decrement\|Raise\|Select` (`Select` sets AXSelected for outline/table rows that lack Press — match the row's label, it climbs to the row); `--role`, `--title`, `--value`, `--desc` as in `find`; `--all`; `--verify none\|tree\|diff` (default `none`), `--depth`, `--delay` (default 0.15s). When the app answers with a general failure the action may still have worked: that exits 1, or with `--verify` returns the snapshot with a `warning` |
| `click` | Click at screen coordinates | `--x --y`; `--count 1\|2\|3` (double = word, triple = line); `--button left\|right` (right opens context menus); `--modifiers cmd\|shift\|option\|control\|fn` (held during click — shift-click = range select, cmd-click = toggle / open in background); `--app` to auto-activate |
| `move` | Move the cursor without clicking — drives hover state, tooltips, cursor updates | `--x --y`; `--from-x --from-y` + `--steps N` for smoothed motion; `--dwell-ms N`; returns `cursor` + `element` for hover verification, and `owner` (pid/app/bundle ID) of the element — the `--pid` for UI `peek apps` doesn't name |
| `drag` | Drag between two screen points | `--from-x --from-y --to-x --to-y` |
| `scroll` | Scroll at coordinates | `--x --y --delta-y` (positive = DOWN); `--delta-x`; `--steps N` / `--duration-ms` for smooth accel/decel motion (default: instant jump); auto finger-swipe over Device Hub / Simulator (`--drag` / `--no-drag` to force; a swipe's delta is finger travel in Mac screen points) |
| `type` | Type literal text via key events | `--text`; `--delay-ms` per-character delay (default 5); `--app` / `--pid` to target an app — sends nothing if it doesn't get the keyboard, and stops if it loses it; `--require-focus` to never activate it |
| `key` | Send a single key chord | `--key` (character or named: escape, tab, return, delete, arrows, home, end, pageup, pagedown, f1-f12, space); `--modifiers cmd,shift,option,control,fn`; `--app` / `--pid` to target an app — sends nothing if it doesn't get the keyboard; `--require-focus` to never activate it |
| `activate` | Bring an app to the foreground | `--app`, `--pid`, or a window ID, which also selects a background tab (matched by title; an error if two share it) |
| `run` | Run several steps in order, stopping at the first that fails | JSON from a file or stdin, see [Run several steps](#run-several-steps) |

Window-less system UI (Dock, Control Center, status-menu helpers) is addressable too — pass `--app` or `--pid` and `find`/`tree`/`action`/`move` scope to the app's AX root. If the app has a panel or floating window open, they target that instead. A Dock item's badge is reported as its `value` (`peek find --app Dock --value 3`). These processes don't appear in plain `peek apps` (`--include-panels` lists the ones owning panels or status items). An app's own status items (NSStatusItem / SwiftUI MenuBarExtra) live on a separate AX bar — reach them with `peek menu --extras` rather than `tree`/`find`. On macOS 27 the system extras (Wi-Fi, Sound, Clock, Control Center) belong to MenuBarAgent: `peek menu --extras --app MenuBarAgent`.

Spotlight on macOS 27 is a panel of `Siri AI.app` (`com.apple.campo`), not a Spotlight process: open it, then read it right away with `peek find --app Siri` or `peek tree --app Siri` (it closes when it loses focus). For other overlays no listing names, `peek move` over them reports the owning process in `owner`.

`click`, `drag`, and `scroll` with a target (`--app`/`--pid`/`<window-id>`) verify the point actually lands on that app/window, its sheets included — raising an occluded target window, or erroring if the coordinates are stale or over another window (so a background app doesn't silently receive the event). Re-read frames with `peek find` on that error, or pass a `<window-id>` for multi-window apps.

### Run several steps

```json
{ "app": "TextEdit",
  "steps": [
    { "do": "press",   "title": "New Document" },
    { "do": "expect",  "title": "Untitled", "timeout": 5 },
    { "do": "click",   "role": "TextArea" },
    { "do": "type",    "text": "Hello" },
    { "do": "expect",  "title": "Open", "absent": true },
    { "do": "capture", "output": "result.png" } ] }
```

The target is exactly one of `app`, `pid` or `window_id`. Elements are matched by `role`, `title`, `value` and `desc`, as in `find`; when several match, an exact label wins over an earlier partial one, and among equal matches one on an open sheet wins over the content under it. Every step that names an element waits for it (`timeout` in seconds, default 2).

| Step | Does | Fields |
|---|---|---|
| `expect` | Waits for an element, or with `absent: true` until none of the app's windows has it (background tabs and windows on another Space can't be read; a window macOS lists but can't read fails the step, including an app's last window closed but kept in memory). `focused: true` asks for the element the app has focused | element, `absent`, `focused` |
| `press` | Presses the element. If the app answers with a general failure, which it can when the press worked, the step passes with a note: follow it with an `expect` | element |
| `click` | Clicks the element's centre, or a screen point | element with optional `dx`, `dy`; or `x`, `y`; `button`, `count`, `modifiers` |
| `scroll` | Scrolls there. Use the `ScrollArea`: the centre of long content is usually off screen | element or point as for `click`; `delta_y` and/or `delta_x` |
| `type` | Types into the focused field | `text` |
| `key` | Sends one key chord | `key`, `modifiers` |
| `capture` | Screenshots the window | `output` (default `/tmp/peek/`; inline over MCP) |

A failed step stops the run and exits 1, saying what it looked for, why it failed and which elements on screen have similar text, naming the field that holds it (`StaticText value "Idle"`: search by `value`, not `title`), with a screenshot. A mistake in any step is reported before the first one runs. `type` and `key` fail rather than type into another app if yours can't be brought to the front. Nothing acts on the app after two minutes.

### Monitoring & System

| Command | Description | Key options |
|---|---|---|
| `capture` | Screenshot a window | `--output PATH`; `--x --y --width --height` for window-relative crop. Menu-bar panels (MenuBarExtra): get the window ID from `apps --include-panels` and capture by that explicit ID — a panel's backing store persists after it dismisses, so the capture works even once it's closed |
| `doctor` | Check Accessibility + Screen Recording permissions | `--prompt` to open System Settings |
| `mcp` | Start the MCP server | `--setup` for client config snippets |

## MCP server

Peek runs as a stdio MCP server. Every CLI command is exposed as a `peek_*` tool (`peek_click`, `peek_find`, …) mirroring the CLI 1:1. Plus `peek_wait` (MCP-only) — polls for an element to appear, useful when waiting on UI you don't trigger directly (a dialog opens, a spinner vanishes).

`peek_run` starts its result with a one-line summary (`OK, 2 step(s)` or `FAILED at step 2: element not found. …`), returns captures inline, and a failed run as a normal result with `"ok": false` and a screenshot, not as an MCP error: check `ok`.

```bash
peek mcp --setup   # prints config for Claude Code, Cursor, Codex CLI, etc.
```

Manual configuration:

```json
{
  "mcpServers": {
    "peek": { "command": "peek", "args": ["mcp"] }
  }
}
```

## Use with AI agents

A skill guide for agents driving peek via the CLI lives at [`skills/use-peek/SKILL.md`](skills/use-peek/SKILL.md). Install it with [Skillman](https://github.com/alexmx/skillman):

```bash
skillman install github.com/alexmx/peek
```

## License

Released under the [MIT License](LICENSE).
