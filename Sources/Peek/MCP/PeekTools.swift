import AppKit
import CoreGraphics
import Foundation
import SwiftMCP

enum PeekTools {
    // MARK: - Helpers

    private static let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static func json(_ value: some Encodable) throws -> MCPToolResult {
        try .text(jsonText(value))
    }

    private static func jsonText(_ value: some Encodable) throws -> String {
        let data = try jsonEncoder.encode(value)
        guard let string = String(data: data, encoding: .utf8) else {
            throw PeekError.encodingFailed
        }
        return string
    }

    /// Soft-cap on the menu tree response when called without `find`/`path`/`click`.
    /// Big apps (Safari, Xcode) produce 10k+ token dumps that blow up context.
    private static let menuSoftCapBytes = 4000

    private static func cappedMenuTree(_ tree: MenuNode) throws -> MCPToolResult {
        let full = try jsonEncoder.encode(tree)
        if full.count <= menuSoftCapBytes {
            return .text(String(decoding: full, as: UTF8.self))
        }
        let pruned = tree.pruned(toDepth: 1)
        struct Capped: Encodable {
            let tree: MenuNode
            let truncated: Bool
            let hint: String
        }
        return try json(Capped(
            tree: pruned,
            truncated: true,
            hint: "Menu tree exceeded \(menuSoftCapBytes) bytes; only the top-level menu bar items are returned. Re-call peek_menu with `find=<title>` (case-insensitive substring) or `path=<Menu>` / `path=<Menu > Submenu>` to drill in."
        ))
    }

    private static func resolveWindow(
        windowID: Int?,
        app: String?,
        pid: Int?
    ) async throws -> (windowID: CGWindowID, pid: pid_t) {
        let resolved = try await WindowTarget.resolve(
            windowID: windowID.map { UInt32($0) },
            app: app,
            pid: pid.map { pid_t($0) }
        )
        return (resolved.windowID, resolved.pid)
    }

    /// Resolve just the target PID, without requiring the app to have a window — tools
    /// that only touch the menu bar or the app as a whole. See `WindowTarget.resolvePID`.
    private static func resolvePID(windowID: Int?, app: String?, pid: Int?) async throws -> pid_t {
        try await WindowTarget.resolvePID(windowID: windowID.map { UInt32($0) }, app: app, pid: pid.map { pid_t($0) })
    }

    /// Activate the target before posting input. See `WindowTarget.activate`.
    private static func activateTarget(windowID: Int?, app: String?, pid: Int?) async throws {
        try await WindowTarget.activate(windowID: windowID.map { UInt32($0) }, app: app, pid: pid.map { pid_t($0) })
    }

    /// Get ready to send keys to the target. See `WindowTarget.prepareForKeys`.
    private static func prepareForKeys(
        windowID: Int?, app: String?, pid: Int?, requireFocus: Bool?
    ) async throws -> KeyDestination {
        try await WindowTarget.prepareForKeys(
            windowID: windowID.map { UInt32($0) }, app: app, pid: pid.map { pid_t($0) },
            requireFocus: requireFocus ?? false
        )
    }

    /// Activate the target, then verify the points land on it. See `WindowTarget.activateAndGuard`.
    private static func activateAndGuard(
        _ points: [(x: Int, y: Int)], windowID: Int?, app: String?, pid: Int?
    ) async throws {
        try await WindowTarget.activateAndGuard(
            points, windowID: windowID.map { UInt32($0) }, app: app, pid: pid.map { pid_t($0) }
        )
    }

    /// Default tree depth when `args.depth` is not provided. Caps the response size
    /// so a tree from a deeply-nested app (Xcode, System Settings) doesn't blow out
    /// the MCP context window. Callers who need to drill deeper pass an explicit value.
    private static let defaultTreeDepth = 5

    /// Run `body`, cancelling it and throwing `PeekError.timeout` if it takes longer than
    /// `seconds`. Only for work that stops when cancelled, such as waiting for macOS to
    /// report a launch: the task group waits for `body` to return either way. Accessibility
    /// reads don't stop when cancelled; they're limited by `AXDeadline`.
    private static func withTimeout<T: Sendable>(
        _ operation: String,
        seconds: TimeInterval,
        body: @Sendable @escaping () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Delay.seconds(seconds)
                throw PeekError.timeout(operation, seconds)
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    // MARK: - Argument Types

    struct WindowArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
    }

    struct AppsArgs: MCPInput {
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty(
            "Include non-standard windows — menu-bar panels (MenuBarExtra), status items, small utility windows — and the accessory apps that own them; each window reports its layer (0 = normal, 25 = status item, 101 = menu/panel). A dismissed panel is off-screen yet still capturable by window ID. Noisy without an app filter."
        )
        var include_panels: Bool?
    }

    struct TreeArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("Max tree depth (default: 5). Bump to 10+ for deep apps like Xcode or System Settings.")
        var depth: Int?
    }

    struct FindArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("Filter by role (exact match, e.g. Button)")
        var role: String?
        @InputProperty(
            "Filter by label — matches AXTitle OR AXDescription (case-insensitive substring). If empty, fall back to `value` — some apps (System Settings) store labels in AXStaticText.value."
        )
        var title: String?
        @InputProperty(
            "Filter by value (case-insensitive substring). App formatting (separators, currency, percent) may not match a literal — use a short partial substring or pre-read with peek_find."
        )
        var value: String?
        @InputProperty(
            "Description-only filter (case-insensitive substring). Prefer `title` — it already includes description."
        )
        var desc: String?
        @InputProperty("Filter by enabled state. true = only enabled, false = only disabled. Omit for both.")
        var enabled: Bool?
        @InputProperty(
            "true = only the element the app has focused, where its keys go while it has the keyboard; false = all others. Works alone"
        )
        var focused: Bool?
        @InputProperty("Hit-test X screen coordinate (use with y instead of filters)")
        var x: Int?
        @InputProperty("Hit-test Y screen coordinate (use with x instead of filters)")
        var y: Int?
        @InputProperty("Stop after N matches (1 = first; omit = all). Big speedup on deep trees for existence checks.")
        var limit: Int?
    }

    struct TextArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("Filter by role (exact match, e.g. StaticText, TextArea)")
        var role: String?
        @InputProperty("Filter by label — matches AXTitle OR AXDescription (case-insensitive substring)")
        var title: String?
        @InputProperty("Filter by value (case-insensitive substring)")
        var value: String?
        @InputProperty("Description-only filter (case-insensitive substring)")
        var desc: String?
        @InputProperty("Start character offset (default 0)")
        var offset: Int?
        @InputProperty("Max characters to read (default 20000). Page large text by advancing offset.")
        var length: Int?
        @InputProperty(
            "Also return the screen rect (x/y/width/height) of the read range. Pair with a small offset/length to locate a word/phrase, then feed peek_click/peek_drag."
        )
        var bounds: Bool?
        @InputProperty(
            "Also return the element's current caret/selection range {offset, length} (length 0 = caret). Independent of offset/length."
        )
        var selection: Bool?
        @InputProperty(
            "Locate the first occurrence of this exact (case-sensitive) text at or after offset; returns its range as offset + text. Advance offset past a match to page occurrences. Combine with bounds to get its screen rect. Ignores length."
        )
        var substring: String?
    }

    struct ClickArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("X coordinate")
        var x: Int
        @InputProperty("Y coordinate")
        var y: Int
        @InputProperty(
            "Click count: 1 (single, default), 2 (double — selects word in text views), 3 (triple — selects line)."
        )
        var count: Int?
        @InputProperty(
            "Mouse button (default left). Right-click opens context menus on canvases / web views."
        )
        var button: InteractionManager.MouseButton?
        @InputProperty(
            "Modifier keys held during the click: any subset of cmd, shift, option, control, fn. E.g. ['shift'] for range select, ['cmd'] to toggle / open in background."
        )
        var modifiers: [String]?
        @InputProperty(
            "Hold the press this many ms before releasing (long-press; max 5000). ~600 opens iOS context menus and Dock icon menus; much longer puts iOS Home Screen icons into edit mode. With count, holds the last press."
        )
        var hold_ms: Int?
    }

    struct DragArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("Source X screen coordinate")
        var from_x: Int
        @InputProperty("Source Y screen coordinate")
        var from_y: Int
        @InputProperty("Destination X screen coordinate")
        var to_x: Int
        @InputProperty("Destination Y screen coordinate")
        var to_y: Int
        @InputProperty(
            "Hold the press still this many ms before moving (default 100, max 5000). ~500+ is a long-press, which iOS drag-and-drop needs to lift an item."
        )
        var hold_ms: Int?
        @InputProperty("Number of intermediate moves along the path (default 10-40, by distance; max 3000).")
        var steps: Int?
        @InputProperty("Duration in ms of the move (default 10ms per step, max 30000); pairs with steps.")
        var duration_ms: Int?
    }

    struct MoveArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("Destination X screen coordinate")
        var x: Int
        @InputProperty("Destination Y screen coordinate")
        var y: Int
        @InputProperty("Smoothed-motion start X. Pair with from_y + steps>1.")
        var from_x: Int?
        @InputProperty("Smoothed-motion start Y. Pair with from_x + steps>1.")
        var from_y: Int?
        @InputProperty(
            "Interpolated moves between (from_x, from_y) and (x, y). Default 1 (single jump), max 3000; needs from_x/from_y."
        )
        var steps: Int?
        @InputProperty("Sleep after the final move so hover renders. Default 0, max 30000.")
        var dwell_ms: Int?
    }

    struct ScrollArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("X coordinate")
        var x: Int
        @InputProperty("Y coordinate")
        var y: Int
        @InputProperty(
            "Vertical scroll in points. Positive = DOWN, negative = UP. For a swipe: finger travel in Mac screen points."
        )
        var delta_y: Int
        @InputProperty("Horizontal scroll in points. Positive = RIGHT, negative = LEFT.")
        var delta_x: Int?
        @InputProperty(
            "true = finger swipe, false = scroll wheel. Omit to auto-pick: drag over Xcode Device Hub / Simulator windows (they ignore wheel scrolls), wheel elsewhere."
        )
        var drag: Bool?
        @InputProperty(
            "Spread scroll across N events for smooth animated motion (wheel default 1 = instant jump; swipes are always paced; max 3000)."
        )
        var steps: Int?
        @InputProperty(
            "Duration in ms of the scroll (wheel: implies smooth; swipe default 300-1000; max 30000); pairs with steps."
        )
        var duration_ms: Int?
    }

    struct TypeArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("The text to type")
        var text: String
        @InputProperty(
            "Per-character delay in ms (default: 5). Bump to 10-20 if a lazy field drops/duplicates characters."
        )
        var delay_ms: Int?
        @InputProperty(
            "Send only if the target already has the keyboard, and never activate it (default: false). For a non-activating panel (launcher, clipboard manager) that takes keys while another app stays in front."
        )
        var require_focus: Bool?
    }

    struct KeyArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty(
            "Single character ('1', 'a', '/') or named key (escape, tab, return, delete, up/down/left/right, home, end, pageup, pagedown, f1-f12, space)."
        )
        var key: String
        @InputProperty("Modifier keys: any subset of cmd, shift, option, control, fn")
        var modifiers: [String]?
        @InputProperty(
            "Send only if the target already has the keyboard, and never activate it (default: false). For a non-activating panel (launcher, clipboard manager) that takes keys while another app stays in front."
        )
        var require_focus: Bool?
    }

    struct ActionArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty(
            "AX action: Press, Confirm, Cancel, ShowMenu, Increment, Decrement, Raise, Select. Select sets AXSelected — use it for NSOutlineView/NSTableView/source-list rows (which have no Press); match the row's label (it climbs to the selectable row)."
        )
        var action: String

        @InputProperty("Filter by role")
        var role: String?
        @InputProperty(
            "Filter by label — matches AXTitle OR AXDescription (case-insensitive substring). If empty, fall back to `value`."
        )
        var title: String?
        @InputProperty(
            "Filter by value (case-insensitive substring). App-formatted text may not match a literal — use a short partial."
        )
        var value: String?
        @InputProperty("Strict description-only filter (case-insensitive substring).")
        var desc: String?
        @InputProperty("Perform on all matches (default: first only)")
        var all: Bool?
        @InputProperty(
            "Verification (default none): tree = post-action tree, diff = before+after delta — prefer diff for 'did this update?'."
        )
        var verify: ActionVerifyMode?
        @InputProperty("Depth for verify=tree/diff (default: full). Shallow depth can hide deep changes.")
        var depth: Int?
        @InputProperty(
            "Seconds before post-action snapshot for verify=tree/diff (default 0.15). Bump to 0.5+ for lazy-paint apps."
        )
        var delay: Double?
    }

    struct CaptureArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("Output file path. If omitted, the image is returned inline")
        var output: String?
        @InputProperty("Crop X offset (window-relative points).")
        var x: Int?
        @InputProperty("Crop Y offset (window-relative points).")
        var y: Int?
        @InputProperty("Crop region width")
        var width: Int?
        @InputProperty("Crop region height")
        var height: Int?
    }

    struct MenuArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty(
            "Menu item to click: title (case-insensitive substring, exact match preferred) or full path as find returns it ('File > Open Recent > Clear Menu'). Use a path when the title appears in several menus."
        )
        var click: String?
        @InputProperty("Search menu items by title (case-insensitive substring) — returns matches with path.")
        var find: String?
        @InputProperty(
            "Return only the submenu at this path ('Debug' or 'Edit > Find'). With click, scopes the click to this submenu."
        )
        var path: String?
        @InputProperty(
            "Operate on the status-item / menu bar extra bar (NSStatusItem, SwiftUI MenuBarExtra) instead of the main menu bar. Combine with find/path to inspect, or click to press a status item (opens its menu — read it with a follow-up extras call). On macOS 27 an item hosted by MenuBarAgent (an app with no extras bar of its own) is still found and clicked through its app, but its opened menu isn't in the tree — capture it or click its items by coordinates."
        )
        var extras: Bool?
    }

    struct LaunchArgs: MCPInput {
        @InputProperty("Bundle identifier (com.apple.calculator). Most reliable resolver — prefer when known.")
        var bundle_id: String?
        @InputProperty(
            "App display name ('Calculator'). Searches /Applications, /System/Applications, /System/Applications/Utilities."
        )
        var name: String?
        @InputProperty("Absolute path to a .app bundle (/Applications/Notes.app).")
        var path: String?
        @InputProperty(
            "Wait until an AX-visible window appears before returning (default: false). Result includes windowID/windowTitle so you can skip a follow-up peek_apps."
        )
        var wait_for_window: Bool?
        @InputProperty(
            "Paths or URLs to open in the app via application:openURLs:. Collapses launch→menu→file-dialog into one call for document-based apps. Accepts absolute paths, ~/-paths, or URLs (file://, http://, custom schemes)."
        )
        var documents: [String]?
    }

    struct QuitArgs: MCPInput {
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("Bundle identifier (e.g. com.apple.calculator)")
        var bundle_id: String?
        @InputProperty("App display name (case-insensitive substring; first match wins)")
        var name: String?
        @InputProperty("Force-terminate (default: false). Use only when graceful quit failed.")
        var force: Bool?
    }

    struct WaitArgs: MCPInput {
        @InputProperty("Window ID (from peek_apps)")
        var window_id: Int?
        @InputProperty("App name (case-insensitive substring)")
        var app: String?
        @InputProperty("Process ID")
        var pid: Int?
        @InputProperty("Filter by role (exact match, e.g. Button)")
        var role: String?
        @InputProperty(
            "Filter by label — matches AXTitle OR AXDescription (case-insensitive substring). If empty, fall back to `value`."
        )
        var title: String?
        @InputProperty(
            "Filter by value (case-insensitive substring). Use a short partial — app formatting may not match a literal."
        )
        var value: String?
        @InputProperty("Description-only filter (case-insensitive substring).")
        var desc: String?
        @InputProperty("Filter by enabled state. true = only enabled, false = only disabled. Omit for both.")
        var enabled: Bool?
        @InputProperty("true = wait for the focus to be on an element matching the other filters, or on any")
        var focused: Bool?
        @InputProperty("Max seconds to wait (default: 30).")
        var timeout: Double?
        @InputProperty("Seconds between AX polls (default: 0.2, minimum 0.05)")
        var poll: Double?
    }

    struct DoctorArgs: MCPInput {
        @InputProperty("Prompt for missing permissions via System Settings")
        var prompt: Bool?
    }

    // MARK: - All Tools

    static var all: [MCPTool] {
        [
            apps,
            tree,
            find,
            text,
            click,
            move,
            drag,
            scroll,
            type,
            key,
            action,
            activate,
            launch,
            quit,
            capture,
            menu,
            wait,
            run,
            doctor
        ]
    }

    static let apps = MCPTool(
        name: "peek_apps",
        description: "List running apps and their windows with IDs and frames. Pass `app=X` when known — no-arg form lists every running app and is for discovery only. If peek_launch with wait_for_window=true was just called, the windowID/title are in its result — skip this call. Off-screen windows (minimized, on another Space) are listed too, with isOnScreen=false; peek_activate brings them forward. An app without a Dock icon is listed only when named with `app` and it has a normal window. Menu-bar panels / status items are invisible by default; include_panels=true to list them (e.g. to capture a MenuBarExtra panel by window ID)."
    ) { (args: AppsArgs) in
        let listing = try await AppManager.listing(named: args.app, includePanels: args.include_panels ?? false)
        guard let note = listing.note else { return try json(listing.apps) }
        return try .content([.text(jsonText(listing.apps)), .text(note)])
    }

    static let tree = MCPTool(
        name: "peek_tree",
        description: "Inspect a window's accessibility tree (default depth 5). Prefer peek_find for labeled elements — peek_tree is for learning unfamiliar structure. Bump depth for deeply-nested apps (Xcode, System Settings). focused=true marks the element the app has focused, if it's within the depth; peek_find focused=true finds it at any depth."
    ) { (args: TreeArgs) in
        let (windowID, pid) = try await resolveWindow(windowID: args.window_id, app: args.app, pid: args.pid)
        let depth = args.depth ?? defaultTreeDepth
        let tree = try AccessibilityManager.inspect(pid: pid, windowID: windowID, maxDepth: depth)
        return try json(tree)
    }

    static let find = MCPTool(
        name: "peek_find",
        description: "Search UI elements by role/title/value/description (read-only). Pass limit=1 for existence checks. title matches AXTitle OR AXDescription. Xcode Device Hub windows include the simulated iOS app's elements, with on-screen frames (except upside-down portrait). Each match is a flat node (no subtree); focused=true marks the one the app has focused, and is the filter to find it. To interact with a match, call peek_action with the same role/title/value/desc (it takes no enabled or focused) — do NOT peek_find then peek_click. Use to pre-read state before peek_wait/peek_click/peek_action so you target labels that actually exist."
    ) { (args: FindArgs) in
        let (windowID, pid) = try await resolveWindow(windowID: args.window_id, app: args.app, pid: args.pid)
        if let x = args.x, let y = args.y {
            guard let node = try AccessibilityManager.elementAt(pid: pid, windowID: windowID, x: x, y: y) else {
                return .text("null")
            }
            return try json(node)
        } else {
            let results = try AccessibilityManager.find(
                pid: pid, windowID: windowID,
                filter: ElementFilter(
                    role: args.role, title: args.title, value: args.value,
                    description: args.desc, enabled: args.enabled, focused: args.focused
                ),
                limit: args.limit
            )
            return try json(results)
        }
    }

    static let text = MCPTool(
        name: "peek_text",
        description: "Read full text content from the element matching role/title/value/description (an exact label before the first partial match; among equal ones, an open sheet's before the content under it). Reads parameterized AXStringForRange, so it returns text that peek_find/peek_tree show as empty or truncated (SwiftUI/NavigableStaticText). Returns {length, offset, text, truncated, bounds?, selection?}; page large text by advancing offset. Set bounds=true with a small offset/length to also get the screen rect of that range for peek_click/peek_drag. Set selection=true to also get the live caret/selection range. Pass substring=\"word\" to locate text by content (with bounds for a clickable rect) instead of by offset."
    ) { (args: TextArgs) in
        let (windowID, pid) = try await resolveWindow(windowID: args.window_id, app: args.app, pid: args.pid)
        let result = try AccessibilityManager.readText(
            pid: pid, windowID: windowID,
            filter: ElementFilter(role: args.role, title: args.title, value: args.value, description: args.desc),
            offset: args.offset ?? 0, length: args.length,
            bounds: args.bounds ?? false,
            selection: args.selection ?? false,
            substring: args.substring
        )
        return try json(result)
    }

    static let click = MCPTool(
        name: "peek_click",
        description: "Click at screen coordinates. For labeled elements, use peek_action (finds+clicks in one call). For drag gestures, use peek_drag (two clicks won't synthesize a drag). Pass count=2 for double-click (selects word in text views) or count=3 for triple-click (selects line). Pass button='right' for context menus on canvases / web views. Pass modifiers=['shift'|'cmd'|'option'|'control'|'fn'] to hold keys during the click (shift-click = range select, cmd-click = toggle / open in background). Pass hold_ms (~600) for a long-press: iOS context menus in Xcode Device Hub / Simulator, Dock icon menus on the Mac (much longer puts iOS Home Screen icons into edit mode). Pass app/pid/window_id to auto-activate — peek then verifies the point lands on that target (raises an occluded target window, or errors if it's over another window). Re-read frames after activate/ShowMenu/menu click — windows can move."
    ) { (args: ClickArgs) in
        try await activateAndGuard([(args.x, args.y)], windowID: args.window_id, app: args.app, pid: args.pid)
        let count = max(1, min(args.count ?? 1, 3))
        let button = args.button ?? .left
        let mods = KeyMapping.modifierTokens(args.modifiers ?? [])
        let flags = try KeyMapping.parseModifiers(mods)
        let hold = InteractionManager.clampHoldMs(args.hold_ms ?? 0)
        await InteractionManager.click(
            x: Double(args.x), y: Double(args.y), count: count, button: button, flags: flags,
            holdMs: Double(hold)
        )
        return try json(ClickResult(
            x: args.x, y: args.y, count: count, button: button.rawValue, modifiers: mods,
            holdMs: hold > 0 ? hold : nil
        ))
    }

    static let move = MCPTool(
        name: "peek_move",
        description: "Move the cursor (no click) to drive hover state, tooltips, Dock magnification. Pass from_x/from_y + steps for smoothed motion when an app needs continuous movement. dwell_ms holds the cursor so hover renders. Returns OS-reported cursor position and system-wide AX hit-test under it — use these to verify the hover landed (no follow-up peek_find/peek_capture needed). owner (pid/app/bundleID) names the process owning that element: pass its pid to peek_find/peek_tree to read UI peek_apps doesn't name (on macOS 27 the Spotlight panel belongs to 'Siri', com.apple.campo). Pass app/pid/window_id to auto-activate."
    ) { (args: MoveArgs) in
        try await activateTarget(windowID: args.window_id, app: args.app, pid: args.pid)
        let steps = InteractionManager.clampSteps(args.steps ?? 1)
        let dwell = InteractionManager.clampDurationMs(args.dwell_ms ?? 0)
        await InteractionManager.move(
            fromX: args.from_x.map(Double.init),
            fromY: args.from_y.map(Double.init),
            toX: Double(args.x),
            toY: Double(args.y),
            steps: steps,
            dwellMs: dwell
        )
        let (cursor, element, owner) = InteractionManager.cursorReadback()
        return try json(MoveResult(
            x: args.x, y: args.y,
            fromX: args.from_x, fromY: args.from_y,
            steps: steps, dwellMs: Int(dwell),
            cursor: cursor, element: element, owner: owner
        ))
    }

    static let drag = MCPTool(
        name: "peek_drag",
        description: "Drag from one screen point to another. Use for drag-reorder, drag-and-drop, marquee selection, window resizing. Pass hold_ms (~500+) to long-press before moving (iOS drag-and-drop needs it to lift an item); steps/duration_ms pace the move (more steps or a longer duration = slower, smoother path). Both points are absolute screen coordinates (read from peek_find frames). Pass app/pid/window_id to auto-activate — peek then verifies the start point lands on that target, raising an occluded target window or erroring if it's over another window (so a background app no longer gets the drag). The end point may be anywhere: a window moved or resized outward, or dropped onto another app. For touch-style scroll swipes (Xcode Device Hub / Simulator), use peek_scroll — it swipes there automatically."
    ) { (args: DragArgs) in
        // Only the press point decides what gets dragged; the drop point can be anywhere.
        try await activateAndGuard(
            [(args.from_x, args.from_y)],
            windowID: args.window_id,
            app: args.app,
            pid: args.pid
        )
        await InteractionManager.drag(
            fromX: Double(args.from_x), fromY: Double(args.from_y),
            toX: Double(args.to_x), toY: Double(args.to_y),
            pressHoldMs: Double(InteractionManager.clampHoldMs(
                args.hold_ms ?? InteractionManager.defaultDragHoldMs
            )),
            steps: args.steps.map(InteractionManager.clampSteps),
            durationMs: InteractionManager.clampDurationMs(args.duration_ms ?? 0)
        )
        return try json(DragResult(fromX: args.from_x, fromY: args.from_y, toX: args.to_x, toY: args.to_y))
    }

    static let scroll = MCPTool(
        name: "peek_scroll",
        description: "Scroll at screen coordinates. delta_y: positive scrolls DOWN, negative UP. delta_x: positive scrolls RIGHT. Default is an instant jump; set steps>1 (optionally duration_ms) for smooth animated scrolling (total delta unchanged). Over Xcode Device Hub / Simulator windows it swipes like a finger instead (they ignore wheel scrolls); set drag to override. A swipe's delta is finger travel in Mac screen points: the device is drawn scaled down, so its content moves about delta / scale (e.g. ~2x at 0.46x), minus a few points of touch slop. Swipes ease to a stop without momentum. The result's mode says which was used. For drag-reorder/drag-and-drop, use peek_drag. Pass app/pid/window_id to auto-activate — peek then verifies the point lands on that target (raises an occluded target window, or errors if it's over another window)."
    ) { (args: ScrollArgs) in
        try await activateAndGuard([(args.x, args.y)], windowID: args.window_id, app: args.app, pid: args.pid)
        let dx = Int32(clamping: args.delta_x ?? 0)
        let dy = Int32(clamping: args.delta_y)
        let mode = await InteractionManager.scrollMode(drag: args.drag, x: args.x, y: args.y)
        await InteractionManager.scroll(
            x: args.x, y: args.y,
            deltaX: dx, deltaY: dy,
            mode: mode,
            steps: InteractionManager.clampSteps(args.steps ?? 1),
            durationMs: InteractionManager.clampDurationMs(args.duration_ms ?? 0)
        )
        return try json(ScrollResult(x: args.x, y: args.y, deltaX: Int(dx), deltaY: Int(dy), mode: mode))
    }

    static let type = MCPTool(
        name: "peek_type",
        description: "Type literal text via keyboard events. With a target, stops with an error saying how much was typed if another app takes the keyboard. Prefer one peek_type over many peek_action Press calls for character/digit sequences. For modifier chords (⌘S, ⇧⌘T) or non-character keys (Esc, Tab, arrows, F-keys), use peek_key. Focus a specific text field first via peek_click/peek_action when needed. Always pass app/pid/window_id: it auto-activates the target and sends nothing if another app has the keyboard; without one, keys go to whatever has it. Pass require_focus=true to send without activating anything, only if the target already has the keyboard. sentTo in the result names the app that got the keys. In Xcode Device Hub, keys reach the iOS device only with its Capture Keyboard checkbox on (peek_action Press)."
    ) { (args: TypeArgs) in
        let delayMs = UInt32(max(0, args.delay_ms ?? 5))
        let destination = try await prepareForKeys(
            windowID: args.window_id, app: args.app, pid: args.pid, requireFocus: args.require_focus
        )
        try await InteractionManager.type(text: args.text, delayMs: delayMs, into: destination.target)
        return try json(TypeResult(characters: args.text.count, sentTo: destination.receiver))
    }

    static let key = MCPTool(
        name: "peek_key",
        description: "Send a single key chord — routes by virtual key code so it triggers app shortcuts (⌘S, ⇧⌘T) or non-character keys (Esc, Tab, arrows, F-keys). Key is a single character or named key (escape, tab, return, delete, up/down/left/right, home, end, pageup, pagedown, f1-f12, space). Modifiers: any of cmd, shift, option, control, fn. Always pass app/pid/window_id: it auto-activates the target and sends nothing if another app has the keyboard; without one, keys go to whatever has it. Pass require_focus=true to send without activating anything, only if the target already has the keyboard. sentTo in the result names the app that got the keys. In Xcode Device Hub, keys reach the iOS device only with its Capture Keyboard checkbox on (peek_action Press)."
    ) { (args: KeyArgs) in
        let mods = KeyMapping.modifierTokens(args.modifiers ?? [])
        let flags = try KeyMapping.parseModifiers(mods)
        guard let code = KeyMapping.keyCode(named: args.key) else {
            throw PeekError.invalidArgument(name: "key", value: args.key, valid: KeyMapping.allKeyNames)
        }
        let receiver = try await prepareForKeys(
            windowID: args.window_id, app: args.app, pid: args.pid, requireFocus: args.require_focus
        ).receiver
        await InteractionManager.sendKey(keyCode: code, flags: flags)
        return try json(KeyResult(key: args.key, modifiers: mods, keyCode: Int(code), sentTo: receiver))
    }

    static let action = MCPTool(
        name: "peek_action",
        description: "Find an element by role/title/desc and act on it in one call — an exact title/value/desc wins over an earlier partial match (title='Remove' presses 'Remove', not 'Remove check…'), and among equal matches one on an open sheet wins over the content under it. Actions: Press (buttons, checkboxes, items in an ALREADY-OPEN menu — for the menu BAR use peek_menu click, and for menu bar ICONS (status items) peek_menu extras=true with click), Confirm (text fields), ShowMenu (rare; try Press first and read unsupportedAction errors), Increment/Decrement (sliders), Select (rows/items in NSOutlineView/NSTableView/source lists that expose no Press — sets AXSelected; use this instead of coordinate clicks for sidebar/list selection, and verify='diff' to confirm). For shortcuts (⌘S, ⌘W, Esc, F-keys), prefer peek_key. Verification: default to verify='diff' for 'did this update?' checks — much smaller than verify='tree'. Bump delay for apps that lazy-paint values. If the app answers with a general failure the action may still have worked: don't repeat it before checking; verify='diff' or 'tree' then returns the snapshot with a warning instead of an error."
    ) { (args: ActionArgs) in
        let settleDelay = args.delay ?? 0.15
        let (windowID, pid) = try await resolveWindow(windowID: args.window_id, app: args.app, pid: args.pid)
        let outcome = try await InteractionManager.performAndVerify(
            pid: pid, windowID: windowID, action: args.action,
            filter: ElementFilter(role: args.role, title: args.title, value: args.value, description: args.desc),
            all: args.all ?? false, verify: args.verify ?? ActionVerifyMode.none, depth: args.depth,
            settleDelay: settleDelay, followsFrontWindow: args.window_id == nil
        )
        return try json(outcome)
    }

    static let activate = MCPTool(
        name: "peek_activate",
        description: "Bring an app to the foreground and raise its window. With window_id, also selects a background tab (matched by title; fails without switching if two share it). Read-only tools (peek_tree/peek_find/peek_capture/peek_menu --find) and peek_action Press work on backgrounded apps — no need to activate first. Use before peek_type or to surface UI that needs the app's event loop (popovers, sheets)."
    ) { (args: WindowArgs) in
        let (windowID, pid) = try await resolveWindow(windowID: args.window_id, app: args.app, pid: args.pid)
        let result = try await InteractionManager.activate(pid: pid, windowID: windowID)
        return try json(result)
    }

    static let capture = MCPTool(
        name: "peek_capture",
        description: "Screenshot a window. Returns image inline unless output path given. Crop x/y/w/h is WINDOW-relative (subtract window frame origin from screen coords). Menu-bar panels (MenuBarExtra): find the window_id via peek_apps include_panels=true and capture by that explicit ID — works even after the panel dismisses (its backing store persists), so no need to race the panel closing. If capture fails, run peek_doctor — Screen Recording permission is binary-signature-bound and can revoke after rebuilds."
    ) { (args: CaptureArgs) in
        let (windowID, _) = try await resolveWindow(windowID: args.window_id, app: args.app, pid: args.pid)
        let crop: CGRect? = if let x = args.x, let y = args.y,
                               let w = args.width, let h = args.height {
            CGRect(x: x, y: y, width: w, height: h)
        } else {
            nil
        }

        if let path = args.output {
            let result = try await ScreenCaptureManager.capture(windowID: windowID, outputPath: path, crop: crop)
            return try json(result)
        } else {
            let data = try await ScreenCaptureManager.capturePNGData(windowID: windowID, crop: crop)
            return .content([.image(data: data, mimeType: "image/png")])
        }
    }

    static let menu = MCPTool(
        name: "peek_menu",
        description: "Read or click an app's menu bar. Modes: 'find' (read-only, returns matches with paths like 'Edit > Copy'); 'path' (read-only, scoped submenu — 'Debug' or 'Edit > Find'); 'click' (triggers an item, activates the app first; returns the clicked item's full path). Click presses the first enabled match, preferring an exact title — when a title repeats across menus ('Clear Menu' under Apple > Recent Items and File > Open Recent), pass the full path as click or combine click with path. Pass extras=true to target the status-item / menu bar extra bar (NSStatusItem, SwiftUI MenuBarExtra) instead of the main menu — inspect it, or click a status item to open its menu (read the opened menu with a follow-up extras call). With extras, each status item has visible and, unless hidden or covered (usually a full menu bar; reveal with app='MenuBarAgent' click='Show Hidden Menu Bar Items'), its frame in screen points. If click reports a general failure it may still have worked: check before repeating. click leaves the item's app active; for a click like a user's, peek_click the frame's centre WITHOUT app/pid/window_id. System extras (Wi-Fi, Sound, Clock, Control Center) belong to app 'MenuBarAgent' on macOS 27; an item MenuBarAgent hosts for another app opens on click but its menu isn't readable through extras. No-arg form truncates on large menus — pass find or path. Items hidden via NSMenuItem.isHidden=true (e.g. Safari's per-tab ⌘1-9) aren't visible to AX — send the shortcut via peek_key."
    ) { (args: MenuArgs) in
        // The menu bar is per-app, not per-window — resolving a window would
        // wrongly fail for apps that are running but have no windows (Finder
        // with no Finder windows open, background-mode utilities, etc.).
        let pid = try await resolvePID(windowID: args.window_id, app: args.app, pid: args.pid)
        let extras = args.extras ?? false
        if let clickTitle = args.click {
            let clicked = try await MenuBarManager.clickMenuItem(
                pid: pid, title: clickTitle, path: args.path, extras: extras
            )
            return try json(["title": clicked.title, "path": clicked.path])
        } else if let findTitle = args.find {
            // Read-only menu search — works on backgrounded apps via AX.
            let items = try MenuBarManager.findMenuItems(pid: pid, title: findTitle, extras: extras)
            return try json(items)
        } else if let scopedPath = args.path {
            // Read-only scoped submenu — avoids dumping the full menu tree.
            let subtree = try MenuBarManager.menuSubtree(pid: pid, path: scopedPath, extras: extras)
            return try json(subtree)
        } else {
            let tree = try MenuBarManager.menuBar(pid: pid, extras: extras)
            return try cappedMenuTree(tree)
        }
    }

    static let launch = MCPTool(
        name: "peek_launch",
        description: "Launch an app by bundle_id, name, or path. Pass wait_for_window=true when the next call needs a window_id — returns once a window appears (windowID/windowTitle in result, skip follow-up peek_apps), errors on 10s timeout. Pass documents=[paths/URLs] to open files in the app via application:openURLs: — one deterministic call instead of launch→menu→file-dialog. Prefer bundle_id when known. Many apps persist state across launches — plan an explicit reset (clear button, fresh document) when you need a known starting state."
    ) { (args: LaunchArgs) in
        try await withTimeout("peek_launch", seconds: 15) {
            let url = try AppLifecycleManager.resolveAppURL(
                bundleID: args.bundle_id, name: args.name, path: args.path
            )
            let result = try await AppLifecycleManager.launch(
                url: url, documents: args.documents ?? [], waitForWindow: args.wait_for_window ?? false
            )
            return try json(result)
        }
    }

    static let quit = MCPTool(
        name: "peek_quit",
        description: "Terminate an app (force=true uses forceTerminate). Resolve by pid (preferred), bundle_id, or name. Returns immediately; shutdown may continue async."
    ) { (args: QuitArgs) in
        let result = try await AppLifecycleManager.quit(
            pid: args.pid.map { pid_t($0) },
            bundleID: args.bundle_id,
            name: args.name,
            force: args.force ?? false
        )
        return try json(result)
    }

    static let wait = MCPTool(
        name: "peek_wait",
        description: "Poll for a UI element to appear (returns at first match). Use for changes you DON'T trigger (Done after save, dialog opens, spinner vanishes). For changes you DO trigger, peek_action verify='diff' is more direct. Same filters as peek_find. Pre-read with peek_find to confirm the label exists — waiting on a missing label burns the full timeout."
    ) { (args: WaitArgs, context: MCPContext) in
        let timeout = args.timeout ?? 30.0
        let poll = max(args.poll ?? 0.2, 0.05)
        let (windowID, pid) = try await resolveWindow(windowID: args.window_id, app: args.app, pid: args.pid)
        let filter = ElementFilter(
            role: args.role, title: args.title, value: args.value,
            description: args.desc, enabled: args.enabled, focused: args.focused
        )
        // Progress is elapsed seconds out of the timeout, sent once per whole
        // second rather than every poll. A no-op unless the client asked for it.
        var reportedSeconds = 0
        var isFirstRead = true
        let match = try await AccessibilityManager.waitFor(
            "peek_wait", timeout: timeout, interval: poll,
            onPoll: { elapsed in
                guard Int(elapsed) > reportedSeconds else { return }
                reportedSeconds = Int(elapsed)
                await context.reportProgress(Double(reportedSeconds), total: timeout)
            },
            read: { deadline -> AXNode? in
                defer { isFirstRead = false }
                var window = windowID
                if args.window_id == nil, !isFirstRead {
                    // What's waited for can be in another window than the one in front at the start.
                    if AXBridge.hasExited(pid) { throw PeekError.appQuit(pid) }
                    window = try await WindowTarget.resolve(pid: pid).windowID
                    // Closing, or just opened: not yet. `find` would activate the app to look for it.
                    guard try window == 0 || AXBridge.window(pid: pid, windowID: window) != nil else { return nil }
                }
                return try AccessibilityManager.find(
                    pid: pid, windowID: window, filter: filter, limit: 1, deadline: deadline
                ).first
            }
        )
        return try json(match)
    }

    /// Decoded by `RunPlan`, so a run is checked exactly as `peek run` checks it. The library
    /// asks for Codable but only ever decodes arguments.
    struct RunArgs: Codable {
        let plan: RunPlan

        init(from decoder: Decoder) throws {
            self.plan = try RunPlan(from: decoder)
        }

        func encode(to _: Encoder) throws {
            throw PeekError.encodingFailed
        }
    }

    private static let runSchema = MCPSchema(
        properties: [
            "app": .string("App name (case-insensitive substring). Give exactly one of app, pid or window_id"),
            "pid": .integer("Process ID"),
            "window_id": .integer("Window ID (from peek_apps). Keeps every step on this window"),
            "steps": .array("Steps, run in order", items: .object(
                properties: [
                    "do": .string(
                        "expect: wait for an element. press: AX Press. click/scroll: at an element's centre or x/y (scroll a ScrollArea: its content's centre is usually off screen). type: text into the focused field. key: one chord. capture: screenshot",
                        enum: RunStep.Kind.allCases.map(\.rawValue)
                    ),
                    "role": .string(
                        "Element filter: role, exact (e.g. Button). Filters apply to expect, press, click, scroll; when several elements match, an exact label wins over an earlier partial one, then an open sheet's element over the content under it"
                    ),
                    "title": .string("Element filter: title or description (case-insensitive substring)"),
                    "value": .string("Element filter: value (case-insensitive substring)"),
                    "desc": .string("Element filter: description (case-insensitive substring)"),
                    "timeout": .number("Seconds to wait for the element (default 2)"),
                    "absent": .boolean(
                        "expect: wait until none of the app's windows has the element. Background tabs and windows on another Space can't be read; a window macOS lists but can't read (an app's last window closed but kept) fails the step"
                    ),
                    "focused": .boolean(
                        "expect: true = the element must be the one the app has focused, false = must not be. true works alone"
                    ),
                    "x": .integer("click/scroll: screen X, instead of an element"),
                    "y": .integer("click/scroll: screen Y, instead of an element"),
                    "dx": .integer("click/scroll: offset from the element's centre"),
                    "dy": .integer("click/scroll: offset from the element's centre"),
                    "button": .string("click: mouse button (default left)", enum: ["left", "right"]),
                    "count": .integer("click: 1, 2 or 3 (default 1)"),
                    "modifiers": .array("click/key: cmd, shift, option, control, fn", items: .string()),
                    "delta_y": .integer("scroll: points, positive = down"),
                    "delta_x": .integer("scroll: points, positive = right"),
                    "text": .string("type: the text"),
                    "key": .string("key: one character or a name (return, escape, tab, delete, up, f1…)"),
                    "require_focus": .boolean(
                        "type/key: send only if the app already has the keyboard, without activating it"
                    ),
                    "output": .string("capture: file path. Without it the image is returned inline")
                ],
                required: ["do"]
            ))
        ],
        required: ["steps"]
    )

    static let run = MCPTool(
        name: "peek_run",
        description: "Run several UI steps in one call, stopping at the first that fails. Use it instead of separate calls once you know the labels: press, check the result, capture. Steps naming an element wait for it, so no expect is needed before a press. Returns a one-line summary (OK, or FAILED at step N and why), then an entry per step with the label it matched. A failed run is NOT a tool error: check `ok`, then `failure` for the step, the reason, similar elements on screen and a screenshot. Each similar element is its role and the field holding the text (`{\"role\": \"StaticText\", \"value\": \"Idle\"}`); a field other than the one searched means search by that one. Steps after the failure are not run. All steps are validated before the first one runs.",
        schema: runSchema
    ) { (args: RunArgs) in
        // One at a time: runs share the keyboard and the front app, so another run's typing
        // would land in this one's app.
        let report = try await runTurns.withTurn {
            try await StepRunner.run(args.plan.steps, actions: .live(for: args.plan))
        }
        return try runResult(report, steps: args.plan.steps)
    }

    private static let runTurns = Turns()

    /// The outcome in one line, so it's read first; the report; then the images the caller
    /// didn't ask to have in a file, each after a line saying which step it's from.
    static func runResult(_ report: RunReport, steps: [RunStep]) throws -> MCPToolResult {
        var content = try [MCPContent.text(report.summary), .text(jsonText(report))]
        func attach(_ path: String, as title: String) {
            guard let data = FileManager.default.contents(atPath: path) else {
                content.append(.text("\(title): couldn't read \(path)"))
                return
            }
            content.append(.text("\(title):"))
            content.append(.image(data: data, mimeType: "image/png"))
        }
        for (result, step) in zip(report.steps, steps) {
            if case .capture(output: nil) = step.action, let path = result.capture {
                attach(path, as: "Step \(result.step) capture")
            }
        }
        if let failure = report.failure, let path = failure.screenshot {
            attach(path, as: "Window after step \(failure.step) failed")
        }
        return .content(content)
    }

    static let doctor = MCPTool(
        name: "peek_doctor",
        description: "Check if required permissions (Accessibility, Screen Recording) are granted."
    ) { (args: DoctorArgs) in
        let prompt = args.prompt ?? false
        let status = await PermissionManager.checkAll(prompt: prompt)
        return try json(status)
    }
}
