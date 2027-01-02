---
name: use-peek
description: Use the peek CLI to inspect, debug, and interact with native macOS app windows. Use when the user asks to debug a macOS app, inspect UI elements, take screenshots, click buttons, or automate interactions with native apps.
argument-hint: [command]
---

# peek — macOS Window Inspector CLI

`peek` inspects and drives native macOS app windows via Accessibility: tree inspection, element search, UI automation, screenshots, app lifecycle, menu bar.

Requirements: macOS 15+, Accessibility permission (and Screen Recording for `peek capture`). Run `peek doctor --prompt` to grant.

Always pass `--format toon` for LLM workflows (30-50% fewer tokens than JSON).

## Workflow

**Discover → act → verify** in as few calls as possible.

```bash
peek launch --name Calculator --wait-for-window        # → returns pid + windowID + windowTitle
peek find --app Calculator --role Button --title 5 --limit 1
peek action --app Calculator --do Press --role Button --title 5 --verify diff
```

- **Discover** with `peek launch --wait-for-window` (returns windowID) or `peek apps --app X`. Skip `peek apps` after launch — it's already in the result.
- **Inspect** structure with `peek tree` (unfamiliar UI) or `peek find` (known labels, much cheaper — `--limit 1` for existence checks).
- **Act+verify** in one call: `peek action --verify diff` returns just the delta — usually 10x smaller than `--verify tree`.
- **Known sequence**: once you know the labels, `peek run` does all the steps in one call, see below.
- **Shortcuts** (⌘S, Esc, arrows, F-keys): use `peek key`, not menu navigation.
- **Menu items**: `peek menu --click "Save"` for menu BAR, `peek menu --extras --click "Name"` for menu bar icons (status items); `peek action --do Press` only works for items in an already-open menu.

## Window targeting

All UI commands accept one of: `--app NAME` (case-insensitive substring), `--pid PID`, or a positional `<window-id>`. `--app` is simplest. Doesn't apply to `launch` / `quit` (use `--bundle-id` / `--name`).

For coordinate ops (`click`/`drag`/`scroll`) with a target set, peek verifies the point lands on that app/window — it raises an occluded target window, or errors `(x, y) is over '<OtherApp>'` if the coordinates are stale or over another window. On that error, re-read frames with `peek find` (windows move/resize) or pass a specific `<window-id>` for multi-window apps.

**Window-less apps** (Dock, Control Center, status-menu helpers): `--app NAME` or `--pid` scopes `find`/`tree`/`action` to the AXApplication root. An app with no normal window but an open panel or floating window resolves to that one, for `capture` too. Not in plain `peek apps` — go straight to `peek find --app Dock --role AXDockItem` (`peek apps --include-panels` does list the ones owning panels/status items).

**Spotlight (macOS 27)** is a panel of `Siri AI.app` (`com.apple.campo`), not a Spotlight process — `peek find --app Siri` / `peek tree --app Siri` read it while it's open. It closes on focus loss: open it and read it back to back. Any other overlay you can't name: `peek move` over it and use `owner.pid`.

## Commands

### `peek apps` — list running apps + windows

`--app NAME` filters. Always pass it when you know the name (no-arg form lists every running app).

`--include-panels` adds non-standard windows — menu-bar panels, status items, small utility windows — and the accessory apps that own them (menu-bar apps are otherwise listed only when named with `--app` and they have a normal window open). Each window gets a `layer`: 0 = normal, 25 = status item, 101 = menu/panel. Use it to get the window ID of a MenuBarExtra panel for `peek capture`.

### `peek tree` — accessibility tree

`--depth N` to limit output. Bump for deep apps (Xcode, System Settings). Prefer `peek find` for labeled elements.

### `peek find` — search elements (read-only)

Filters: `--role` (exact, without AX prefix), `--title` (case-insensitive substring, matches AXTitle OR AXDescription), `--value`, `--desc`, `--enabled true|false`, `--focused`. Hit-test mode: `--x N --y N` returns the deepest element at coordinates.

Pass `--limit N` to stop after N matches (`--limit 1` for existence checks — big speedup on deep trees).

`--focused` (alone or with other filters) finds the element the app has focused, which gets the keys while the app has the keyboard; `find` and `tree` mark it `focused`. Check it before typing when a wrong field would matter. Some apps report none.

To interact with a match, call `peek action` with the same `--role`/`--title`/`--value`/`--desc` (it takes no `--enabled` or `--focused`) — don't `peek find` then `peek click`.

### `peek text` — read an element's full text content

Reads text behind parameterized AX attributes (AXStringForRange), so it returns content `peek find`/`peek tree` show as empty or a 2000-char capped preview (SwiftUI / NavigableStaticText — watch for `valueTruncated`/`valueLength` in their output). Selects the first match by `--role`/`--title`/`--value`/`--desc`.

- `--offset N` / `--length N` — page large text. Result is `{length, offset, text, truncated}`; when `truncated`, advance `--offset` by what you read.
- `--bounds` — add the screen rect of the read range. Pair with a small `--offset`/`--length` to get a clickable rect for `peek click` / `peek drag`.
- `--selection` — add the live caret/selection range (`length 0` = caret position).
- `--substring "text"` — locate the first occurrence at/after `--offset` (case-sensitive); advance `--offset` past a match to page occurrences. Combine with `--bounds` to click a specific word. Excludes `--length`.

```bash
peek text --app Notes --role TextArea --substring "Reminder" --bounds   # → offset + clickable rect
```

### `peek action` — perform AX actions

Finds + acts in one call. Filters: `--role`, `--title`, `--value`, `--desc`. `--all` to act on every match.

Actions:
- **Press** — buttons, popup buttons, checkboxes, items in an already-open menu
- **Confirm** — text fields
- **Cancel** — dialogs/sheets exposing AXCancel (Esc equivalent)
- **ShowMenu** — rare; try Press first and read `unsupportedAction` errors
- **Increment / Decrement** — sliders, steppers
- **Raise** — windows
- **Select** — rows/items in NSOutlineView/NSTableView/source lists (sidebars) that expose no Press. Sets AXSelected; match the row's **label** (e.g. `--value "History"`) and it climbs to the selectable row. Prefer this over coordinate clicks for sidebar/list selection, and `--verify diff` to confirm.

Verification: `--verify diff` (default delay 0.15s) returns just what changed — the recommended check for "did this update?". `--verify tree` returns the full post-action tree. `--depth N` and `--delay N` tune the snapshot; bump delay for apps that lazy-paint values. If the action closes its window, a target given by `--app`/`--pid` is followed to the window now in front (or the bare app, when none is left); one given by window ID is an error.

"General failure, but it may have worked": some apps answer so to a press that ran. Don't press again; look at the screen first. With `--verify diff|tree` you get the snapshot and a `warning` instead of an error; in `peek run` the `press` passes with a note, so follow it with an `expect`.

For menu BAR items, use `peek menu --click` instead; for menu bar icons (status items), `peek menu --extras --click`.

### `peek menu` — read or click menu items

Modes:
- `--find TITLE` — search across all menus, returns matches with paths
- `--path "Menu > Submenu"` — return just that submenu
- `--click TITLE` — trigger an item (activates the app). Presses the first enabled match, preferring an exact title; prints the clicked item's full path. When a title repeats across menus (`Clear Menu` under Apple › Recent Items and File › Open Recent), pass the full path as `find` returns it (`--click "File > Open Recent > Clear Menu"`) or scope with `--path "File > Open Recent" --click "Clear Menu"`
- `--extras` — operate on the status-item bar (NSStatusItem / SwiftUI MenuBarExtra `.menu` style) instead of the main menu. Combine with any mode: no-arg lists the status items, `--click "Sync"` presses one to open its menu (read the opened menu with a follow-up `--extras` call). Each status item is listed with its screen position, or as hidden; an icon with no label shows as `(no label)`. This is the fix for "peek can't see the menu bar status item" — it lives on a separate AX bar the tree/find don't cover. Clicking a `.window`-style extra opens a panel instead of a menu — inspect it with `find`/`tree` on the app, screenshot it via the panel flow under `peek capture`.

**Click a status item like a user.** `--extras --click` presses it through accessibility and leaves its app active, even after its panel closes, so keys meant for the previous app don't reach it. To test how the app really behaves, click its position instead, with no `--app`/`--pid` (a target would be activated first, and then refuse the point):

```bash
peek menu --app MyApp --extras --format json     # "visible": true, "frame": {"x": 890, "y": 4, "width": 24, "height": 24}
peek click --x 902 --y 16                        # its centre
peek key --key c --modifiers cmd --app MyApp --require-focus   # the panel has the keyboard; the app in front stays there
```

`"visible": false` (`(hidden)` in text) means the item is hidden, usually because the menu bar is full, or covered. Reveal hidden ones with `peek menu --app MenuBarAgent --extras --click "Show Hidden Menu Bar Items"`, then read the position again.

No-arg form dumps the full menu bar — avoid on large apps. Items hidden via `NSMenuItem.isHidden=true` (e.g. Safari's per-tab ⌘1-9) aren't visible to AX — send the shortcut via `peek key`. If `--extras` reports no status menu, the app's item uses a custom view with no accessibility — locate it visually and click its coordinates.

### `peek key` — send a key chord

`--key NAME` is a single character (`'1'`, `'/'`) or a named key (escape, tab, return, delete, up/down/left/right, home, end, pageup, pagedown, f1-f12, space). `--modifiers cmd,shift,option,control,fn` (comma-separated). Always pass `--app`/`--pid`: it activates the app and sends nothing if another app has the keyboard. Without a target, keys go to whatever has it (`sentTo` in the JSON result).

`--require-focus` (also on `peek type`, and `"require_focus": true` on `type`/`key` steps of `peek run`) never activates anything: it sends only if the target already has the keyboard, else it exits 1 and names the app that does. Use it for a panel that takes keys while another app stays in front (launchers, clipboard managers), which activating its app would disturb.

```bash
peek key --key s --modifiers cmd --app TextEdit       # ⌘S
peek key --key escape --app Calculator
```

### `peek type` — type literal text

`--text "..."`. Always pass `--app`/`--pid`, as for `peek key`; typing also stops, saying how much was typed, if the app loses the keyboard meanwhile. `--delay-ms N` per-character delay (default 5) — bump to 10-20 if a lazy text field drops or duplicates characters. Use `peek key` for chords / non-character keys.

### `peek click` — click at screen coordinates

`--x N --y N`. `--count 2`/`3` for double/triple click (word/line selection in text views). `--button right` opens context menus on canvases / web views. `--modifiers cmd shift option control fn` (space/comma-separated) holds keys during the click — shift-click extends a selection (range select), cmd-click toggles / opens in background. For labeled elements, use `peek action --do Press` instead. For drag gestures, use `peek drag`.

### `peek move` — move the cursor without clicking

`--x N --y N`. Drives hover state, tooltips, Dock magnification. `--from-x --from-y --steps N` interpolates for apps needing continuous motion. `--dwell-ms N` holds the cursor so hover renders. Returns `cursor` (OS-reported position — verifies the event landed) and `element` (system-wide hit-test under cursor; null over empty desktop), plus `owner` (`pid`/`app`/`bundleID` owning that element — pass its pid to `find`/`tree` for UI no listing names) — use these to verify hover without a follow-up `peek find` / `peek capture`.

### `peek drag` — drag between two screen points

`--from-x --from-y --to-x --to-y`. For drag-reorder, drag-and-drop, marquee selection.

### `peek scroll` — scroll at screen coordinates

`--x --y --delta-y N` (positive scrolls **DOWN**, negative UP). `--delta-x` for horizontal. Default is an instant jump; `--steps N` (and/or `--duration-ms`) gives smooth animated motion (total delta unchanged). Over Xcode Device Hub / Simulator windows it swipes like a finger automatically (they ignore wheel scrolls); `--drag` / `--no-drag` force either mode. Output shows the mode used. A swipe's delta is finger travel in **Mac screen points**: the device is drawn scaled down (Device Hub ~0.46x), so the app's content moves about delta / scale, minus a few points of touch slop. Swipes ease to a stop with no momentum; `--duration-ms` sets their speed (default 0.3–1s).

Negative values work as-is (no `=` needed): `peek scroll --x 700 --y 400 --delta-y -600 --steps 30`. Same for negative screen coordinates on displays left of / above the main one.

### `peek run` — several steps in one call

JSON steps from a file or stdin. Stops at the first failure (exit 1) with the reason, similar elements on screen (role plus the field holding the text, e.g. `{"role": "StaticText", "value": "Idle"}`: if that field isn't the one you searched, search by it) and a screenshot path; later steps are not run.

```bash
peek run --format toon <<'EOF'
{ "app": "TextEdit", "steps": [
  { "do": "press",   "title": "New Document" },
  { "do": "click",   "role": "TextArea" },
  { "do": "type",    "text": "Hello" },
  { "do": "expect",  "role": "TextArea", "value": "Hello" },
  { "do": "expect",  "title": "Open", "absent": true },
  { "do": "capture", "output": "/tmp/result.png" } ] }
EOF
```

- Target: exactly one of `app`, `pid` or `window_id`. Element filters: `role`, `title`, `value`, `desc`, as in `peek find`.
- Steps that name an element wait for it (`timeout`, default 2s), so a `press` needs no `expect` before it.
- `press`, `expect` (`absent: true` waits until none of the app's windows has it; background tabs and windows on another Space can't be read, and an app's last window closed but kept in memory fails the step as "window not fully read"; `focused: true`, alone or with other filters, waits for the focus to be there, e.g. before a `type`), `click` and `scroll` (an element plus `dx`/`dy`, or `x`/`y`; scroll needs `delta_y` or `delta_x`), `type` (`text`), `key` (`key`, `modifiers`), `capture` (`output`).
- Scroll the `ScrollArea`, not its content: the centre of long content is usually off screen.
- `type` and `key` stop the run if the app can't be brought to the front or doesn't have the keyboard, rather than type into another app.
- Each step shows the label that matched, and "first of N matches" when there were several: titles match as substrings ("Round 2" also matches "Round 20"), and two rows can share a label, so check it's the one you meant.
- "never matched earlier in this run" on an `absent` step means the label may be misspelled.
- No launch, menu or drag steps: run those separately.

### `peek activate` — bring an app to the foreground

Most read-only commands and `peek action --do Press` work on backgrounded apps. Use `activate` before `peek type` or for UI requiring the app's event loop (popovers, sheets).

With a window ID it also selects a background tab, and so do `click`, `move`, `drag`, `scroll`, `type` and `key` (not with `--require-focus`) when given one. `find`, `tree` and `action` don't: run `activate` first. Tabs are matched by title, so if another tab has the same title, or a tab in that window is named differently from its window, it selects nothing and says so: click the right tab yourself.

### `peek launch` / `peek quit` — app lifecycle

`peek launch` resolves by `--bundle-id` (preferred), `--name`, or `--path`. Pass `--wait-for-window` when the next call needs a window ID (10s timeout) — the result then includes `windowID` and `windowTitle`, so you can skip a follow-up `peek apps`. Pass `--documents <path-or-url> ...` to open files in the launched app via `application:openURLs:` — single deterministic call instead of launch → File → Open dialog → navigate → click.

`peek quit` resolves by `--pid` (preferred), `--bundle-id`, or `--name`. `--force` for forceTerminate.

Many apps persist state across launches — plan an explicit reset (clear button, fresh document) when you need a known starting state.

### `peek capture` — screenshot a window

`-o PATH` for output (default `/tmp/peek/window_<id>.png`). Crop with `--x --y --width --height` in **window-relative** points (subtract the window's frame origin from screen coords).

**Menu-bar panels (MenuBarExtra):** `--app`/`--pid` captures a panel only while it's open. To capture it at any time, open it once, get its window ID from `peek apps --include-panels` (layer 101), and capture by that explicit ID. The panel's backing store persists after it dismisses, so the capture works even once it's closed (no racing the dismiss; content reflects the last open state). A `noCapturableWindow` error on `--app`/`--pid` means the app has no standard window, and no open panel accessibility reaches: use this panel flow, or if a panel is open, check `peek doctor`.

### `peek doctor` — check permissions

`peek doctor` checks Accessibility + Screen Recording. `--prompt` opens System Settings for missing ones.

## Element discovery tips

- **Don't dump the tree** when you can `peek find` by role/title/desc.
- **`--title` matches AXTitle OR AXDescription** — start with that, fall back to `--value` (System Settings stores labels in `value`).
- **Wrong role guesses**: tabs are often `RadioButton`, toggles are `CheckBox`, "popup" buttons usually take `Press` not `ShowMenu`.
- **Hit-test** with `peek find --x --y` when you know coordinates but not role/title.

Common roles (no AX prefix): `Window`, `Group`, `SplitGroup`, `ScrollArea`, `TabGroup`, `Sheet`, `Toolbar`, `Button`, `CheckBox`, `RadioButton`, `PopUpButton`, `MenuButton`, `Slider`, `Stepper`, `StaticText`, `TextField`, `TextArea`, `Link`, `Table`, `Row`, `Cell`, `Outline`, `OutlineRow`, `MenuBar`, `MenuBarItem`, `Menu`, `MenuItem`, `Image`, `WebArea`.
