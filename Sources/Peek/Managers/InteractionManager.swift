import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

enum InteractionManager {
    /// Shared event source for synthesized mouse/scroll events. The 0.15s suppression
    /// interval stops the user's physical mouse from interleaving between our down/up
    /// (which would corrupt a click into a drag) or yanking the cursor off-target.
    /// `nonisolated(unsafe)`: CGEventSource isn't Sendable but this is immutable after init.
    nonisolated(unsafe) static let eventSource: CGEventSource? = {
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.localEventsSuppressionInterval = 0.15
        return source
    }()

    /// Inter-event gesture pause, in milliseconds. Yields the cooperative thread (unlike
    /// usleep) so long gestures don't starve concurrent work; swallows cancellation so an
    /// in-flight gesture still completes and never leaves a button down / scroll phase open.
    private static func pause(_ milliseconds: Double) async {
        try? await Delay.milliseconds(milliseconds)
    }

    /// Create and post a synthesized mouse event through the shared event source.
    private static func postMouseEvent(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left) {
        CGEvent(
            mouseEventSource: eventSource,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: button
        )?.post(tap: .cghidEventTap)
    }

    /// Activate an app and raise its window, selecting its tab first if it's a background tab.
    /// Polls frontmost + z-order after activation; retries once if macOS dropped the request.
    /// Throws `PeekError.activationFailed` if the app is still not frontmost after the budget,
    /// and `windowNotBroughtForward` if accessibility can't reach the window.
    static func activate(pid: pid_t, windowID: CGWindowID) async throws -> ActivateResult {
        // Windowless apps (Dock, Control Center, status-menu helpers) — there's no
        // AXWindow to raise. Activate the app only; skip the window-topmost check.
        if windowID == 0 {
            return try await activateApp(pid: pid)
        }

        // Activation can change which windows are on-screen / on the current Space, so the
        // cached window list (apps/find/resolve) is stale afterward — refresh on exit.
        defer { WindowManager.invalidateCache() }

        try PermissionManager.requireAccessibility()

        guard let app = AppManager.application(pid: pid) else {
            throw AXBridge.hasExited(pid) ? PeekError.appQuit(pid) : PeekError.windowNotFound(windowID)
        }

        let name = app.localizedName ?? "Unknown"

        // Skip activation only when the window is verifiably on top — a window missing from
        // the on-screen list (background tab, minimized, other Space) still needs the full path.
        // Read only when another of the app's windows is above the target, and only once.
        lazy var appWindows = AXBridge.topLevelWindowIDs(pid: pid)
        if await isFrontmost(app), isWindowTopmost(windowID, appWindows: { appWindows }, requireOnScreen: true) {
            return ActivateResult(pid: pid, windowID: windowID, app: name)
        }

        try await WindowTabs.select(pid: pid, windowID: windowID)
        let window: AXUIElement
        do {
            window = try AccessibilityManager.resolveWindow(pid: pid, windowID: windowID)
        } catch PeekError.windowNotAccessible {
            // That activated the app, which can switch Space and bring the window's tab into view.
            try await WindowTabs.select(pid: pid, windowID: windowID)
            guard let tab = try AXBridge.window(pid: pid, windowID: windowID) else {
                throw PeekError.windowNotBroughtForward(windowID, .noTab)
            }
            window = tab
        }
        try await requestActivation(
            pid: pid, name: name,
            request: {
                app.activate()
                AXBridge.raise(window)
            },
            until: { await isFrontmost(app) && isWindowTopmost(windowID, appWindows: { appWindows }) }
        )

        return ActivateResult(pid: pid, windowID: windowID, app: name)
    }

    /// Activate an app without raising a specific window. Useful for apps that have no
    /// windows (e.g. Finder when no Finder windows are open) — the menu bar still
    /// belongs to a running app and we need to bring it to the front to interact.
    static func activateApp(pid: pid_t) async throws -> ActivateResult {
        // See activate(_:): a fronted app may surface windows that were off-screen /
        // on another Space, so the window-list cache is stale after activation.
        defer { WindowManager.invalidateCache() }

        try PermissionManager.requireAccessibility()

        guard let app = AppManager.application(pid: pid) else {
            throw AXBridge.hasExited(pid) ? PeekError.appQuit(pid) : PeekError.appNotFound("pid \(pid)")
        }
        let name = app.localizedName ?? "Unknown"

        if await isFrontmost(app) {
            return ActivateResult(pid: pid, windowID: 0, app: name)
        }

        try await requestActivation(
            pid: pid, name: name,
            request: { app.activate() },
            until: { await isFrontmost(app) }
        )

        return ActivateResult(pid: pid, windowID: 0, app: name)
    }

    private static let tickMs: Double = 25
    private static let settleMs: Double = 20

    /// Run `request`, then poll until `isDone` holds (plus a short settle), retrying once —
    /// cooperative activation occasionally drops the first request, and refuses it outright
    /// for some apps, so the retry also asks the app itself through accessibility. Throws
    /// `activationFailed` if both attempts (0.5s each) time out.
    private static func requestActivation(
        pid: pid_t,
        name: String,
        request: () -> Void,
        until isDone: () async -> Bool
    ) async throws {
        for (attempt, timeout) in [0.5, 0.5].enumerated() {
            request()
            if attempt > 0 { AXBridge.bringToFront(pid: pid) }
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if await isDone() {
                    try await Delay.milliseconds(settleMs)
                    return
                }
                try await Delay.milliseconds(tickMs)
            }
            if await isDone() { return }
        }
        throw PeekError.activationFailed(pid, name)
    }

    /// True if `app` is the workspace-frontmost application.
    private static func isFrontmost(_ app: NSRunningApplication) async -> Bool {
        await frontmostApp()?.pid == app.processIdentifier
    }

    /// The app in front. Another app's panel may have the keyboard: see `KeyboardFocus`.
    ///
    /// `NSWorkspace.frontmostApplication` reflects window-server-acknowledged state more
    /// reliably than `NSRunningApplication.isActive`, which can flip true while the actual
    /// z-order reorder is still in flight. But like the rest of NSWorkspace it only refreshes
    /// on the main thread (see `AppManager.runningApps`), as the run loop turns: read from a
    /// background thread, it stays what it was first.
    @MainActor
    static func frontmostApp() -> ElementOwner? {
        RunLoop.main.run(mode: .default, before: .now)
        return NSWorkspace.shared.frontmostApplication.map(ElementOwner.init)
    }

    /// True if `windowID` is the front-most window *within its own CG window layer*.
    ///
    /// Normal app windows live at layer 0, so for them this reads as "is our window the
    /// front-most user window on screen." But panels, non-activating panels, and SwiftUI
    /// MenuBarExtra windows float at higher layers; scoping the comparison to the target's
    /// own layer keeps the check meaningful for them. Comparing a layer-3 panel against the
    /// front-most layer-0 window never matches, so a frontmost, focused panel would look
    /// permanently "not topmost" — stalling activation until it throws `activationFailed`
    /// even though the app is frontmost and the field focused. If the window isn't in the
    /// on-screen list at all (minimized, on another Space, or a kind CGWindowList doesn't
    /// report), we can't verify z-order — don't block, unless `requireOnScreen` is set.
    /// `appWindows`: see `isTopmostInLayer`.
    private static func isWindowTopmost(
        _ windowID: CGWindowID,
        appWindows: () -> Set<CGWindowID>?,
        requireOnScreen: Bool = false
    ) -> Bool {
        isTopmostInLayer(
            windowID: windowID,
            windows: WindowManager.windowRecords([.optionOnScreenOnly, .excludeDesktopElements]),
            appWindows: appWindows,
            requireOnScreen: requireOnScreen
        )
    }

    /// Pure z-order check: is `windowID` the front-most window within its own CG window
    /// layer, given a front-to-back `windows` list (an on-screen
    /// `WindowManager.windowRecords` query)? Factored out of
    /// `isWindowTopmost` so the layer-scoping logic is deterministically testable without
    /// a live window server.
    ///
    /// `appWindows` gives the target app's top-level window IDs, asked only when another
    /// window of the app is above the target. When known, that window blocks only if it's one
    /// of them: the target's sheets, and windows with no accessibility element (macOS 27 draws
    /// an alert sheet in one), sit above it while it is as far forward as it goes. Nil: every
    /// window above blocks.
    static func isTopmostInLayer(
        windowID: CGWindowID,
        windows: [WindowRecord],
        appWindows: () -> Set<CGWindowID>? = { nil },
        requireOnScreen: Bool = false
    ) -> Bool {
        guard let target = windows.first(where: { $0.windowID == windowID }) else {
            return !requireOnScreen
        }
        let frontmostInLayer = windows.first { window in
            guard window.layer == target.layer else { return false }
            guard window.windowID != windowID, window.pid == target.pid else { return true }
            return appWindows()?.contains(window.windowID) ?? true
        }
        return frontmostInLayer?.windowID == windowID
    }

    struct ActivateResult: Encodable {
        let pid: Int32
        let windowID: UInt32
        let app: String
    }

    // MARK: - Coordinate targeting

    /// The window a click at `point` would go to, whatever its layer: a floating panel, not the
    /// window under it, but not an overlay that lets clicks through, like the Dock's
    /// full-screen window. Nil when there is none that CGWindowList knows.
    @MainActor
    private static func windowReceivingClick(at point: CGPoint) -> WindowRecord? {
        _ = NSApplication.shared // Without it, windowNumber(at:) finds nothing.
        // AppKit measures up from the bottom of the main display.
        let flipped = NSPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
        let number = NSWindow.windowNumber(at: flipped, belowWindowWithWindowNumber: 0)
        return WindowManager.windowRecords([.optionOnScreenOnly]).first { Int($0.windowID) == number }
    }

    private static func appName(of pid: pid_t) -> String {
        AppManager.application(pid: pid)?.localizedName ?? "pid \(pid)"
    }

    /// Verify each screen point lands on the intended app/window before a coordinate
    /// event fires. After activation the app is frontmost, but a point may still be over
    /// another window — stale coordinates, an always-on-top panel, or an occluded sibling.
    /// Self-heals by raising the target window under the point; throws when a point isn't
    /// over the target at all. `windowID == nil` checks app ownership only; non-nil
    /// requires that window, or one attached to it, on top. Callers pass it only when a target was given.
    static func ensureOnTarget(points: [(x: Int, y: Int)], pid: pid_t, windowID: CGWindowID?) async throws {
        for p in points {
            try await ensurePointOnTarget(x: p.x, y: p.y, pid: pid, windowID: windowID)
        }
    }

    private static func ensurePointOnTarget(x: Int, y: Int, pid: pid_t, windowID: CGWindowID?) async throws {
        let point = CGPoint(x: Double(x), y: Double(y))
        func isTarget(_ window: WindowRecord) -> Bool {
            window.pid == pid && (windowID == nil || window.windowID == windowID)
        }
        func isOnTarget(_ top: WindowRecord) -> Bool {
            if isTarget(top) { return true }
            guard let windowID, top.pid == pid, let appWindows = AXBridge.topLevelWindowIDs(pid: pid) else {
                return false
            }
            return isAttached(
                top.windowID, to: windowID,
                windows: WindowManager.windowRecords([.optionOnScreenOnly]), appWindows: appWindows
            )
        }
        if let top = await windowReceivingClick(at: point), isOnTarget(top) { return }
        // Self-heal: a target window is under the point but occluded — raise it.
        let occluded = WindowManager.windowRecords([.optionOnScreenOnly, .excludeDesktopElements])
            .filter { $0.bounds.contains(point) && isTarget($0) }
        for window in occluded {
            guard let element = try AXBridge.window(pid: pid, windowID: window.windowID) else { continue }
            AXBridge.raise(element)
            try await Delay.milliseconds(120) // let the window-server reorder
            break
        }
        let top = await windowReceivingClick(at: point)
        if let top, isOnTarget(top) { return }
        throw PeekError.coordinateOffTarget(
            x: x, y: y, target: appName(of: pid), targetWindow: windowID,
            actual: top.map { appName(of: $0.pid) }, actualWindow: top?.windowID
        )
    }

    /// Whether `window` is attached to `target`: a sheet on it, or the window without an
    /// accessibility element that macOS 27 draws an alert sheet in. Such a window isn't one of
    /// the app's top-level `appWindows`, and stays in front of the one it belongs to, so that is
    /// the first of them behind it in `windows` (front to back). `target` is that one, or a
    /// sheet between the two.
    static func isAttached(
        _ window: CGWindowID,
        to target: CGWindowID,
        windows: [WindowRecord],
        appWindows: Set<CGWindowID>
    ) -> Bool {
        guard !appWindows.contains(window), let front = windows.first(where: { $0.windowID == window }) else {
            return false
        }
        let behind = windows
            .filter { $0.pid == front.pid && $0.layer == front.layer }
            .drop { $0.windowID != window }
            .dropFirst()
        guard let owner = behind.firstIndex(where: { appWindows.contains($0.windowID) }) else { return false }
        return behind[...owner].contains { $0.windowID == target }
    }

    enum MouseButton: String, LenientStringEnum {
        case left, right
    }

    /// Longest press hold `click`/`drag` accept, in ms. A long-press needs ~0.6s; the cap
    /// keeps a mistyped value from holding the mouse button down for minutes.
    private static let maxHoldMs = 5000

    /// How long `drag` holds the press still before moving, unless the caller says otherwise.
    static let defaultDragHoldMs = 100

    /// Clamp a caller-supplied hold to 0...maxHoldMs.
    static func clampHoldMs(_ ms: Int) -> Int {
        max(0, min(ms, maxHoldMs))
    }

    /// Longest `drag`, `scroll` or `move` pacing accepted, in ms, so a mistyped value can't
    /// tie up the mouse for minutes.
    private static let maxDurationMs = 30000

    /// Clamp a caller-supplied gesture duration or dwell to 0...maxDurationMs.
    static func clampDurationMs(_ ms: Int) -> UInt32 {
        UInt32(max(0, min(ms, maxDurationMs)))
    }

    /// Clamp a caller-supplied step count to at least 1 and at most what fits in
    /// `maxDurationMs` at the default 10ms per step.
    static func clampSteps(_ steps: Int) -> Int {
        max(1, min(steps, maxDurationMs / 10))
    }

    /// Click at screen coordinates. `count` posts that many consecutive click pairs
    /// with the `clickState` field set (1, 2, or 3) so AppKit treats them as a single
    /// click, double-click, or triple-click — used for word/line selection in text views.
    /// `button` picks the mouse button (left or right). `holdMs` keeps the last press down
    /// that long before releasing: a long-press (iOS context menus, Dock icon menus).
    static func click(
        x: Double,
        y: Double,
        count: Int = 1,
        button: MouseButton = .left,
        flags: CGEventFlags = [],
        holdMs: Double = 0
    ) async {
        let point = CGPoint(x: x, y: y)
        let clamped = max(1, min(count, 3))
        let (downType, upType, btn): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        }

        // Prime the target's hover/tracking state before pressing. A synthetic mouseDown
        // with no preceding .mouseMoved can silently no-op on controls that gate on
        // mouseEntered/cursorUpdate (NSOutlineView/NSTableView rows especially) — the
        // reason a manual peek_move then peek_click works where a bare click doesn't.
        postMouseEvent(.mouseMoved, at: point)
        await pause(15)

        // Modifier keys are held around the click (Device Hub forwards only those to the
        // device) and also set on the mouse events, which is where Mac apps read them.
        await withModifiers(flags) {
            for i in 1...clamped {
                let down = CGEvent(
                    mouseEventSource: eventSource,
                    mouseType: downType,
                    mouseCursorPosition: point,
                    mouseButton: btn
                )
                let up = CGEvent(
                    mouseEventSource: eventSource,
                    mouseType: upType,
                    mouseCursorPosition: point,
                    mouseButton: btn
                )
                down?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                up?.setIntegerValueField(.mouseEventClickState, value: Int64(i))

                // Set explicitly even when empty, so a plain click never inherits modifiers
                // the session believes are held.
                down?.flags = flags
                up?.flags = flags

                down?.post(tap: .cghidEventTap)
                await pause(i == clamped ? max(30, holdMs) : 30)
                up?.post(tap: .cghidEventTap)
                if i < clamped {
                    await pause(50) // inter-click gap, well under macOS's ~500ms double-click threshold
                }
            }
        }
        guard !flags.isEmpty else { return }
        // A flag-free mouse event resets the session's modifier state. The modifier key-ups
        // normally do, but Device Hub's Capture Keyboard swallows keyboard events, which left
        // the Shift a shift-click's mouse events carried held on the Mac.
        let reset = CGEvent(
            mouseEventSource: eventSource,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: btn
        )
        reset?.flags = []
        reset?.post(tap: .cghidEventTap)
    }

    /// Press at the start point, move to the end point, release. `pressHoldMs` keeps the
    /// button still at the start before moving (~500ms+ is a long-press, which iOS
    /// drag-and-drop needs to lift an item). `steps`/`durationMs` pace the move (default:
    /// 10–40 moves, 10ms apart; `durationMs` 0 = default). `easeInOut` accelerates then
    /// slows to a stop instead of moving at constant speed, and `endHoldMs` keeps the button
    /// down at the end point first — both so a touch host sees the finger stop (see
    /// `scroll`'s drag mode).
    static func drag(
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        pressHoldMs: Double = Double(defaultDragHoldMs),
        steps: Int? = nil,
        durationMs: UInt32 = 0,
        easeInOut: Bool = false,
        endHoldMs: Double = 0
    ) async {
        let dx = toX - fromX
        let dy = toY - fromY
        let distance = (dx * dx + dy * dy).squareRoot()
        let end = CGPoint(x: toX, y: toY)

        postMouseEvent(.leftMouseDown, at: CGPoint(x: fromX, y: fromY))
        await pause(pressHoldMs)

        let moveSteps = max(1, steps ?? max(10, min(40, Int(distance / 5))))
        let stepMs = durationMs > 0 ? Double(durationMs) / Double(moveSteps) : 10
        let dragInitThreshold = 6.0
        for i in 1...moveSteps {
            var t = Double(i) / Double(moveSteps)
            if easeInOut { t = t * t * (3 - 2 * t) } // smoothstep: zero speed at both ends
            if i == 1, distance > 0 {
                t = max(t, min(1.0, dragInitThreshold / distance))
            }
            postMouseEvent(.leftMouseDragged, at: CGPoint(x: fromX + dx * t, y: fromY + dy * t))
            await pause(stepMs)
        }

        for _ in 0..<Int(endHoldMs / 16) {
            postMouseEvent(.leftMouseDragged, at: end)
            await pause(16)
        }

        postMouseEvent(.leftMouseUp, at: end)
    }

    /// Move the cursor to a screen point by posting `.mouseMoved` events — no buttons pressed.
    /// Used to drive hover-state UI (NSTrackingArea: mouseEntered/mouseMoved/mouseExited, cursorUpdate).
    ///
    /// - Parameters:
    ///   - fromX/fromY: optional start point. When provided alongside `steps > 1`, intermediate
    ///     `.mouseMoved` events are interpolated from (fromX, fromY) to (toX, toY) — useful for
    ///     apps whose tracking logic requires continuous motion rather than a single jump.
    ///   - toX/toY: destination screen coordinates.
    ///   - steps: number of intermediate moves to post (clamped to >= 1). 1 = single jump.
    ///   - dwellMs: milliseconds to sleep after the final move so the caller can capture the
    ///     hover state before something else perturbs the cursor.
    ///
    /// Posts via `.cghidEventTap` with `mouseEventSource: eventSource` — the same path `scroll` already
    /// uses to seed cursor position, which routes through NSTrackingArea correctly.
    static func move(
        fromX: Double? = nil,
        fromY: Double? = nil,
        toX: Double,
        toY: Double,
        steps: Int = 1,
        dwellMs: UInt32 = 0
    ) async {
        let clampedSteps = max(1, steps)
        let startX = fromX ?? toX
        let startY = fromY ?? toY

        if clampedSteps == 1 || (fromX == nil && fromY == nil) {
            postMouseEvent(.mouseMoved, at: CGPoint(x: toX, y: toY))
        } else {
            let dx = toX - startX
            let dy = toY - startY
            for i in 1...clampedSteps {
                let t = Double(i) / Double(clampedSteps)
                let point = CGPoint(x: startX + dx * t, y: startY + dy * t)
                postMouseEvent(.mouseMoved, at: point)
                if i < clampedSteps {
                    await pause(10) // between moves, matches drag()'s cadence
                }
            }
        }

        // Flush: synthetic .mouseMoved events dispatch asynchronously, so an immediate
        // AX/cursor readback races them. A floor sleep ensures the move applied first.
        let totalSleepMs = max(dwellMs, 15)
        await pause(Double(totalSleepMs))
    }

    struct CursorPoint: Encodable {
        let x: Int
        let y: Int
    }

    /// The OS-reported cursor position, rounded, the system-wide AX element under it (nil
    /// over empty desktop) and its owner. Read after `move` to confirm where the hover landed.
    static func cursorReadback() -> (cursor: CursorPoint?, element: AXNode?, owner: ElementOwner?) {
        guard let location = CGEvent(source: nil)?.location else { return (nil, nil, nil) }
        let cursor = CursorPoint(x: Int(location.x.rounded()), y: Int(location.y.rounded()))
        let hit = try? AccessibilityManager.elementAtScreenPoint(x: location.x, y: location.y)
        return (cursor, hit?.node, hit?.pid.map(ElementOwner.init(pid:)))
    }

    /// How long a drag-mode scroll holds the finger still before lifting, so iOS sees zero
    /// velocity and adds no momentum.
    private static let swipeHoldMs: Double = 120

    enum ScrollMode: String, Encodable {
        case wheel, drag
    }

    /// The mode the caller picked with `drag`; without one, `.drag` when the window under
    /// the point belongs to a touch host, `.wheel` otherwise.
    static func scrollMode(drag: Bool? = nil, x: Int, y: Int) async -> ScrollMode {
        if let drag { return drag ? .drag : .wheel }
        let top = await windowReceivingClick(at: CGPoint(x: Double(x), y: Double(y)))
        return scrollMode(
            forBundleID: top
                .flatMap { AppManager.application(pid: $0.pid)?.bundleIdentifier }
        )
    }

    /// `.drag` for touch hosts (Device Hub, Simulator), `.wheel` for any other app or none.
    /// Device Hub ignores wheel scrolls unless Device > "Simulate Trackpad or Mouse" is on,
    /// and then reverses them; Simulator.app ignores them too. A finger drag works in both.
    static func scrollMode(forBundleID bundleID: String?) -> ScrollMode {
        guard let bundleID, TouchHost.bundleIDs.contains(bundleID) else { return .wheel }
        return .drag
    }

    /// Scroll at screen coordinates with the given mode. `.drag` swipes opposite the delta
    /// (dragging up scrolls content down), paced by steps/duration when given. It eases to a
    /// stop and holds the finger still before lifting: a touch that ends mid-motion makes iOS
    /// add momentum, so the content keeps going (often to its end) instead of following the
    /// finger.
    static func scroll(
        x: Int,
        y: Int,
        deltaX: Int32,
        deltaY: Int32,
        mode: ScrollMode,
        steps: Int = 1,
        durationMs: UInt32 = 0
    ) async {
        switch mode {
        case .drag:
            // Default to a calm swipe (~5ms per point, 0.3–1s): a fast one reads as a flick.
            let distance = (Double(deltaX) * Double(deltaX) + Double(deltaY) * Double(deltaY)).squareRoot()
            let duration = durationMs > 0 ? durationMs : UInt32(min(1000, max(300, distance * 5)))
            await drag(
                fromX: Double(x), fromY: Double(y),
                toX: Double(x) - Double(deltaX), toY: Double(y) - Double(deltaY),
                steps: steps > 1 ? steps : max(2, Int(duration) / 16),
                durationMs: duration,
                easeInOut: true,
                endHoldMs: swipeHoldMs
            )
        case .wheel:
            await scroll(
                x: Double(x), y: Double(y),
                deltaX: deltaX, deltaY: deltaY,
                steps: steps, durationMs: durationMs
            )
        }
    }

    /// Scroll-wheel at screen coordinates. Positive deltaY/deltaX scroll down/right.
    /// steps == 1 posts one instant event; steps > 1 (or durationMs) spreads the delta
    /// across a phased ease-in-out stream for smooth motion, preserving the total delta.
    private static func scroll(
        x: Double,
        y: Double,
        deltaX: Int32,
        deltaY: Int32,
        steps: Int = 1,
        durationMs: UInt32 = 0
    ) async {
        let point = CGPoint(x: x, y: y)

        // Move cursor to target so scroll event reaches the correct view
        postMouseEvent(.mouseMoved, at: point)
        await pause(50)

        let smooth = steps > 1 || durationMs > 0
        if !smooth {
            // Single-shot: positive wheel1 = scroll up, so negate for our convention
            // (positive = down). Marked continuous (trackpad-style) for broad compatibility.
            postScrollEvent(deltaX: deltaX, deltaY: deltaY)
            return
        }

        // Resolve the step/duration pair, filling in whichever the caller omitted.
        let resolvedSteps = steps > 1 ? steps : max(2, Int(durationMs) / 16)
        let resolvedDuration = durationMs > 0 ? durationMs : clampDurationMs(resolvedSteps * 16)
        let sleepPerStepMs = Double(resolvedDuration) / Double(resolvedSteps)

        // Ease-in-out weights (∝ t·(1−t)): small at the ends, large in the middle.
        let weights = (1...resolvedSteps).map { i -> Double in
            let t = (Double(i) - 0.5) / Double(resolvedSteps)
            return t * (1 - t)
        }
        let dys = distributeDelta(deltaY, across: weights)
        let dxs = distributeDelta(deltaX, across: weights)

        for i in 0..<resolvedSteps {
            postScrollEvent(deltaX: dxs[i], deltaY: dys[i], phase: i == 0 ? .began : .changed)
            await pause(sleepPerStepMs)
        }
        // Terminate the gesture so the view settles (zero delta).
        postScrollEvent(deltaX: 0, deltaY: 0, phase: .ended)
        // Then end the momentum a real trackpad sends after lifting. Without it AppKit keeps
        // waiting for momentum and swallows the next scroll event, so an instant scroll right
        // after a smooth one did nothing.
        await pause(16)
        postScrollEvent(deltaX: 0, deltaY: 0, momentumPhase: .ended)
    }

    /// `kCGScrollWheelEventScrollPhase` values: the stages of a trackpad scroll gesture.
    private enum ScrollPhase: Int64 {
        case began = 1, changed = 2, ended = 4
    }

    /// `kCGScrollWheelEventMomentumPhase` values: the coasting a trackpad adds after lifting.
    private enum MomentumPhase: Int64 {
        case ended = 3
    }

    /// Post one continuous (pixel-unit) scroll-wheel event. A `phase` makes it part of a
    /// gesture, so apps render the scroll as a smooth stream; without one it's a lone event.
    private static func postScrollEvent(
        deltaX: Int32,
        deltaY: Int32,
        phase: ScrollPhase? = nil,
        momentumPhase: MomentumPhase? = nil
    ) {
        let event = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: -deltaY,
            wheel2: -deltaX,
            wheel3: 0
        )
        event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        if let phase {
            event?.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        }
        if let momentumPhase {
            event?.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase.rawValue)
        }
        event?.post(tap: .cghidEventTap)
    }

    /// Split an integer `total` across `weights` so the per-step values sum back to
    /// exactly `total`. Uses cumulative rounding: each step gets the difference between
    /// the running rounded target and what's been assigned, absorbing the remainder.
    static func distributeDelta(_ total: Int32, across weights: [Double]) -> [Int32] {
        let sum = weights.reduce(0, +)
        guard sum > 0 else { return weights.map { _ in 0 } }
        var out = [Int32]()
        out.reserveCapacity(weights.count)
        var assigned: Int32 = 0
        var acc = 0.0
        for w in weights {
            acc += w / sum * Double(total)
            let target = Int32(acc.rounded())
            out.append(target - assigned)
            assigned = target
        }
        return out
    }

    /// Type `text` key by key. Shift is held once across each run of characters that need
    /// it, like a typist, rather than pressed per capital (each press costs two modifier gaps).
    ///
    /// Throws `typingInterrupted` once `target`, if any, loses the keyboard: a long text takes
    /// seconds, and the rest would go to whichever app has it. A key sent just as that happens
    /// can still land there.
    static func type(text: String, delayMs: UInt32 = 5, into target: ElementOwner?) async throws {
        var typed = 0
        for run in shiftRuns(text) {
            let flags: CGEventFlags = run.shift ? .maskShift : []
            var interruption: PeekError?
            // Reported after `withModifiers`, which has to release Shift first.
            await withModifiers(flags) {
                for char in run.characters {
                    if let target, await !KeyboardFocus.isReceiver(target.pid) {
                        interruption = await .typingInterrupted(
                            typed: typed, of: text.count, target: target, receiver: KeyboardFocus.receiver()
                        )
                        return
                    }
                    typed += 1
                    postKeyPress(KeyMapping.lookup(char).keyCode, flags: flags, text: String(char))
                    await pause(Double(delayMs))
                }
            }
            if let interruption { throw interruption }
        }
    }

    static func sendKey(keyCode: CGKeyCode, flags: CGEventFlags) async {
        await withModifiers(flags) {
            postKeyPress(keyCode, flags: flags)
        }
    }

    /// `text` split into consecutive runs of characters that all need Shift or all don't.
    static func shiftRuns(_ text: String) -> [(shift: Bool, characters: [Character])] {
        var runs: [(shift: Bool, characters: [Character])] = []
        for char in text {
            let shift = KeyMapping.lookup(char).shift
            if runs.last?.shift == shift {
                runs[runs.count - 1].characters.append(char)
            } else {
                runs.append((shift, [char]))
            }
        }
        return runs
    }

    /// One synthesized key event.
    struct KeyEvent: Equatable {
        let keyCode: CGKeyCode
        let isDown: Bool
        let flags: CGEventFlags
    }

    /// Modifier keys and their virtual key codes, in the order a hand presses them.
    private static let modifierKeys: [(flag: CGEventFlags, keyCode: CGKeyCode)] = [
        (.maskControl, 59), (.maskAlternate, 58), (.maskShift, 56), (.maskCommand, 55), (.maskSecondaryFn, 63)
    ]

    /// Key-downs for the modifier keys in `flags`, in press order, each carrying the
    /// modifiers held so far.
    static func modifierPresses(for flags: CGEventFlags) -> [KeyEvent] {
        var held: CGEventFlags = []
        return modifierKeys.filter { flags.contains($0.flag) }.map {
            held.insert($0.flag)
            return KeyEvent(keyCode: $0.keyCode, isDown: true, flags: held)
        }
    }

    /// Key-ups for the modifier keys in `flags`, in reverse press order. The last carries no
    /// flags, which releases the session's modifier state: a posted event that carries
    /// modifiers leaves the session believing they're held, so later synthetic keys and
    /// clicks would inherit them (shortcuts instead of text, cmd-clicks instead of clicks).
    static func modifierReleases(for flags: CGEventFlags) -> [KeyEvent] {
        var held = flags
        return modifierKeys.filter { flags.contains($0.flag) }.reversed().map {
            held.remove($0.flag)
            return KeyEvent(keyCode: $0.keyCode, isDown: false, flags: held)
        }
    }

    /// Hold the modifier keys in `flags` down around `body`, the way a real keyboard does.
    /// Flags on the key events alone aren't enough: Xcode's Device Hub forwards modifiers to
    /// the iOS device only from the modifier keys' own events, so ⌘A arrived as a plain "a".
    private static func withModifiers(_ flags: CGEventFlags, _ body: () async -> Void) async {
        for event in modifierPresses(for: flags) {
            post(event)
            await pause(modifierKeyGapMs)
        }
        await body()
        for event in modifierReleases(for: flags) {
            await pause(modifierKeyGapMs)
            post(event)
        }
    }

    /// Pause between a modifier key's event and the key's. Device Hub misses a modifier
    /// release posted in the same instant as the key-up, leaving ⌘ held on the iOS device
    /// (the next "x" became ⌘X).
    private static let modifierKeyGapMs: Double = 15

    /// Post a key's down and up. `text` is the character it types, independent of the
    /// keyboard layout.
    private static func postKeyPress(_ keyCode: CGKeyCode, flags: CGEventFlags, text: String? = nil) {
        post(KeyEvent(keyCode: keyCode, isDown: true, flags: flags), text: text)
        post(KeyEvent(keyCode: keyCode, isDown: false, flags: flags), text: text)
    }

    /// Post a single key event. Flags are set explicitly even when empty: inheriting a held
    /// cmd/option/control from the session would turn text into shortcuts.
    private static func post(_ key: KeyEvent, text: String? = nil) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key.keyCode, keyDown: key.isDown)
        if let text {
            let utf16 = Array(text.utf16)
            event?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        }
        event?.flags = key.flags
        event?.post(tap: .cghidEventTap)
    }

    /// AX actions that only take visible effect when the target app is frontmost.
    /// `Press` works on backgrounded buttons because AX dispatches directly, but
    /// `ShowMenu` needs the app's event loop to render the popover.
    private static let focusRequiringActions: Set<String> = ["ShowMenu"]

    /// Returns true if the given AX action requires the target app to be FG to work.
    /// Accepts both `Press` and `AXPress` style names.
    private static func actionNeedsFocus(_ action: String) -> Bool {
        focusRequiringActions.contains(AXBridge.stripAXPrefix(action))
    }

    /// Perform an AX action on the element matching the given filters — an exact label
    /// before the first partial one (`AccessibilityManager.candidates`) — or on every match
    /// when `all` is set. Returns the matched nodes and how many of them answered with a
    /// general failure, which doesn't stop the rest; throws `elementNotFound` if none matched.
    /// Auto-activates the target app only if the action is in `focusRequiringActions`.
    static func performAction(
        pid: pid_t,
        windowID: CGWindowID,
        action: String,
        filter: ElementFilter,
        all: Bool
    ) async throws -> (nodes: [AXNode], unconfirmedCount: Int) {
        try PermissionManager.requireAccessibility()

        let window = try AccessibilityManager.resolveWindow(pid: pid, windowID: windowID)
        let matches = all
            ? try AccessibilityManager.findAll(in: window, filter: filter)
            : try Array(AccessibilityManager.candidates(in: window, filter: filter).prefix(1))

        guard !matches.isEmpty else {
            throw PeekError.elementNotFound
        }

        if actionNeedsFocus(action) {
            _ = try await activate(pid: pid, windowID: windowID)
        }

        let unconfirmedCount = try sendAction(action, to: matches) {
            try AXBridge.performAction(action, on: $0.ref)
        }
        return (matches.map(\.node), unconfirmedCount)
    }

    /// Send an action to each of `targets` and count the unconfirmed replies. An error after the
    /// first says how many were done: on its own it would look like none was.
    static func sendAction<Target>(
        _ action: String, to targets: [Target], send: (Target) throws -> AXBridge.ActionReply
    ) throws -> Int {
        var unconfirmedCount = 0
        for (index, target) in targets.enumerated() {
            do {
                let reply = try send(target)
                if reply == .unconfirmed { unconfirmedCount += 1 }
            } catch where index > 0 {
                throw PeekError.actionStopped(
                    action, done: index, total: targets.count, reason: error.localizedDescription
                )
            }
        }
        return unconfirmedCount
    }

    /// Whether accessibility reaches the window, or it stands for the whole app (0).
    private static func isReadable(_ windowID: CGWindowID, of pid: pid_t) throws -> Bool {
        try windowID == 0 || AXBridge.window(pid: pid, windowID: windowID) != nil
    }

    /// The tree of the app's front window, without activating the app. When there is none to
    /// read, just the app and its top level: what was in the window is gone.
    private static func inspectFrontWindow(of pid: pid_t, maxDepth: Int?) async throws -> AXNode {
        WindowManager.invalidateCache()
        let front = try await WindowTarget.resolve(pid: pid).windowID
        if front != 0, try isReadable(front, of: pid) {
            return try AccessibilityManager.inspect(pid: pid, windowID: front, maxDepth: maxDepth)
        }
        return try AccessibilityManager.inspect(pid: pid, windowID: 0, maxDepth: min(maxDepth ?? 1, 1))
    }

    /// `performAction`, then capture the result per `verify`: the post-action tree, or a
    /// before/after diff, taken `settleDelay` seconds after the action. Snapshots use
    /// `depth` or the full tree — a control's updated value (e.g. Calculator's display)
    /// often lives deeper than a shallow default would reach.
    ///
    /// An action can close its window. With `followsFrontWindow` (the caller named only the app),
    /// the snapshot after it is then of the window now in front.
    ///
    /// When the app answers with a general failure, the snapshot is what tells whether the
    /// action worked: it comes back with a warning. Without one, that's an error.
    static func performAndVerify(
        pid: pid_t,
        windowID: CGWindowID,
        action: String,
        filter: ElementFilter,
        all: Bool,
        verify: ActionVerifyMode,
        depth: Int?,
        settleDelay: TimeInterval,
        followsFrontWindow: Bool
    ) async throws -> ActionOutcome {
        let before = verify == .diff
            ? try AccessibilityManager.inspect(pid: pid, windowID: windowID, maxDepth: depth).flattened
            : []
        let (nodes, unconfirmedCount) = try await performAction(
            pid: pid, windowID: windowID, action: action, filter: filter, all: all
        )
        func unconfirmed(unreadable: String? = nil) -> PeekError? {
            guard unconfirmedCount > 0 else { return nil }
            return .actionUnconfirmed(action, count: unconfirmedCount, total: nodes.count, unreadable: unreadable)
        }
        // The action was sent by now. A bare read error would look like it hadn't been.
        func snapshotAfterAction() async throws -> AXNode {
            do {
                if followsFrontWindow, try !isReadable(windowID, of: pid) {
                    return try await inspectFrontWindow(of: pid, maxDepth: depth)
                }
                return try AccessibilityManager.inspect(pid: pid, windowID: windowID, maxDepth: depth)
            } catch {
                let reason = error.localizedDescription
                throw unconfirmed(unreadable: reason) ?? PeekError.actionNotVerified(action, reason)
            }
        }

        switch verify {
        case .none:
            if let error = unconfirmed() { throw error }
            return .performed(nodes, all: all)
        case .tree:
            try await Delay.seconds(settleDelay)
            return try await .tree(ActionTreeResult(
                action: nodes, warning: unconfirmed()?.localizedDescription, resultTree: snapshotAfterAction()
            ))
        case .diff:
            try await Delay.seconds(settleDelay)
            let after = try await snapshotAfterAction().flattened
            return .diff(ActionDiffResult(
                action: nodes,
                warning: unconfirmed()?.localizedDescription,
                diff: TreeDiff(before: before, after: after)
            ))
        }
    }
}
