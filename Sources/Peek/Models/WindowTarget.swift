import AppKit
import ArgumentParser
import CoreGraphics

/// Where keystrokes go. Can't be made with a target that doesn't have the keyboard.
struct KeyDestination {
    /// The app the keys are meant for; nil when the caller named none, so any app may get them.
    let target: ElementOwner?
    /// The app that gets the keys (see `KeyboardFocus.receiver`).
    let receiver: ElementOwner?

    init(target: ElementOwner?, receiver: ElementOwner?) throws {
        if let target, receiver?.pid != target.pid {
            throw PeekError.keysOffTarget(target: target, receiver: receiver)
        }
        self.target = target
        self.receiver = receiver
    }
}

struct WindowTarget: ParsableArguments {
    @Argument(help: "The window ID (omit if using --app or --pid)")
    var windowID: UInt32?

    @Option(name: .long, help: "Target app by name (case-insensitive substring)")
    var app: String?

    @Option(name: .long, help: "Target app by process ID")
    var pid: pid_t?

    struct Resolved {
        let windowID: CGWindowID
        let pid: pid_t
    }

    /// Resolve the target to a concrete window ID and PID from a single ScreenCaptureKit query.
    func resolve() async throws -> Resolved {
        try await Self.resolve(windowID: windowID, app: app, pid: pid)
    }

    /// Bring the target to the foreground for input commands. See the static version.
    func activate() async throws {
        try await Self.activate(windowID: windowID, app: app, pid: pid)
    }

    /// Get ready to send keystrokes to the target. See the static version.
    func prepareForKeys(requireFocus: Bool) async throws -> KeyDestination {
        try await Self.prepareForKeys(windowID: windowID, app: app, pid: pid, requireFocus: requireFocus)
    }

    /// Activate the target, then verify each point lands on it. See the static version.
    func activateAndGuard(_ points: [(x: Int, y: Int)]) async throws {
        try await Self.activateAndGuard(points, windowID: windowID, app: app, pid: pid)
    }

    /// Bring the target to the foreground before posting input; a no-op without a target
    /// (a raw-coordinate event). A window ID activates the app and requires that window on
    /// top. App/pid alone only activates the app, without policing which of its windows is
    /// on top — a transient popover (search popup, autocomplete) above the main window would
    /// otherwise falsely fail the topmost check.
    @discardableResult
    static func activate(windowID: UInt32?, app: String?, pid: pid_t?) async throws -> InteractionManager
        .ActivateResult? {
        guard windowID != nil || app != nil || pid != nil else { return nil }
        if windowID != nil {
            let resolved = try await resolve(windowID: windowID, app: app, pid: pid)
            return try await InteractionManager.activate(pid: resolved.pid, windowID: resolved.windowID)
        }
        return try await InteractionManager.activateApp(pid: resolvePID(windowID: nil, app: app, pid: pid))
    }

    /// Get ready to send keystrokes, which go to whatever app has the keyboard: activate the
    /// target, then throw `keysOffTarget` unless it has it. A failed activation alone isn't
    /// fatal: the app can have the keyboard while the order of its windows can't be confirmed,
    /// e.g. with a focused panel.
    ///
    /// With `requireFocus`, nothing is activated: the target must have the keyboard already,
    /// and a target window must be the one its app has focused.
    static func prepareForKeys(
        windowID: UInt32?, app: String?, pid: pid_t?, requireFocus: Bool = false
    ) async throws -> KeyDestination {
        // Without it, macOS drops the keys and says nothing.
        try PermissionManager.requireAccessibility()
        if requireFocus { return try await focusedDestination(windowID: windowID, app: app, pid: pid) }

        let target: ElementOwner?
        do {
            target = try await activate(windowID: windowID, app: app, pid: pid).map { ElementOwner(pid: $0.pid) }
        } catch PeekError.activationFailed(let pid, _) {
            target = ElementOwner(pid: pid)
        }
        return try await activatedDestination(target: target)
    }

    /// The destination of keys meant for `target`, just activated. The keyboard can follow the
    /// app a moment later.
    static func activatedDestination(target: ElementOwner?) async throws -> KeyDestination {
        let deadline = AXDeadline(limit: 0.3)
        while let target, await !KeyboardFocus.isReceiver(target.pid), !deadline.hasPassed {
            try await Delay.milliseconds(20)
        }
        return try await KeyDestination(target: target, receiver: KeyboardFocus.receiver())
    }

    private static func focusedDestination(
        windowID: UInt32?, app: String?, pid: pid_t?
    ) async throws -> KeyDestination {
        guard windowID != nil || app != nil || pid != nil else {
            throw ValidationError("Requiring focus needs a target: an app, a pid or a window ID.")
        }
        let target = try await ElementOwner(pid: resolvePID(windowID: windowID, app: app, pid: pid))
        if AXBridge.hasExited(target.pid) { throw PeekError.appQuit(target.pid) }
        // Read first: it can take a while, and who has the keyboard must hold when the keys are sent.
        let focused = try windowID.flatMap { _ in try AXBridge.focusedWindowID(pid: target.pid) }
        // Not `receiver`: the app in front is only a guess at who has the keyboard.
        guard let ownerPID = KeyboardFocus.ownerPID else { throw PeekError.keyboardOwnerUnknown }
        let destination = try KeyDestination(target: target, receiver: ElementOwner(pid: ownerPID))
        if let windowID, focused != windowID {
            throw PeekError.windowNotFocused(windowID, target: target, focused: focused)
        }
        return destination
    }

    /// For coordinate gestures (click/drag/scroll): activate the target, then verify each
    /// point lands on it — raising an occluded target window, or throwing
    /// `coordinateOffTarget` (see `InteractionManager.ensureOnTarget`). No-op without a target.
    static func activateAndGuard(
        _ points: [(x: Int, y: Int)],
        windowID: UInt32?,
        app: String?,
        pid: pid_t?
    ) async throws {
        guard windowID != nil || app != nil || pid != nil else { return }
        try await activate(windowID: windowID, app: app, pid: pid)
        let targetPID = try await resolvePID(windowID: windowID, app: app, pid: pid)
        try await InteractionManager.ensureOnTarget(points: points, pid: targetPID, windowID: windowID)
    }

    /// Resolve just the target PID, without requiring the app to have a window — for
    /// per-app targets like the menu bar. An explicit window ID still goes through
    /// `resolve`, so an invalid one gets a useful error.
    func resolvePID() async throws -> pid_t {
        try await Self.resolvePID(windowID: windowID, app: app, pid: pid)
    }

    static func resolvePID(windowID: UInt32?, app: String?, pid: pid_t?) async throws -> pid_t {
        if let pid { return pid }
        if let app {
            guard let running = await AppManager.runningApp(named: app, windowOwners: WindowManager.windowOwnerPIDs())
            else { throw PeekError.appNotFound(app) }
            return running.pid
        }
        return try await resolve(windowID: windowID).pid
    }

    /// Core resolution logic shared by CLI commands and MCP tools.
    static func resolve(windowID: UInt32? = nil, app: String? = nil, pid: pid_t? = nil) async throws -> Resolved {
        let windows = try await WindowManager.listWindows()
        let runningApps = app == nil ? [] : await AppManager.runningApps()
        do {
            return try findWindow(
                in: windows,
                runningApps: runningApps,
                windowOwners: WindowManager.windowOwnerPIDs(),
                onScreen: WindowManager.onScreenWindows(),
                reachable: { AXBridge.reaches(pid: $0.pid, windowID: $0.windowID) },
                windowID: windowID,
                app: app,
                pid: pid
            )
        } catch let error as ValidationError {
            // The listing drops non-standard windows (menu-bar panels, status items, small
            // utility windows), but an explicit ID is the caller saying "this window exists" —
            // trust it and look the ID up directly before failing. Capture in particular works
            // on such windows: a MenuBarExtra panel stays capturable by ID even after dismissal.
            if let windowID, let info = WindowManager.windowInfo(byID: windowID) {
                return Resolved(windowID: info.windowID, pid: info.pid)
            }
            throw error
        }
    }

    /// Find a window from a list based on search criteria.
    ///
    /// If no normal window matches, it's the app's `frontmostPanel`, e.g. a window that floats.
    /// If the app exists but has none either (Dock, Control Center, Notification Center,
    /// menu-bar apps with no panel open), returns a sentinel
    /// `Resolved(windowID: 0, pid:)` so the caller can scope to the AXApplication
    /// root — see `AccessibilityManager.resolveWindow` for the read side of this
    /// contract. Explicit `windowID` lookups never fall back to that sentinel; only
    /// `--app`/`--pid`. (`resolve` gives explicit IDs a different fallback: a direct
    /// CGWindowList lookup for windows the filtered listing drops.) `runningApps` is what an
    /// `--app` name falls back to when no window matches, preferring `windowOwners` — read
    /// only on that fallback. `onScreen`, `frontToBack` and `reachable`: see
    /// `frontmostMatch`.
    static func findWindow(
        in windows: [WindowInfo],
        runningApps: [AppManager.RunningApp] = [],
        windowOwners: @autoclosure () -> Set<pid_t> = [],
        onScreen: @autoclosure () -> [WindowInfo] = [],
        frontToBack: @autoclosure () -> [CGWindowID] = WindowManager.onScreenWindowIDsFrontToBack(),
        reachable: (WindowInfo) -> Bool? = { _ in true },
        windowID: UInt32? = nil,
        app: String? = nil,
        pid: pid_t? = nil
    ) throws -> Resolved {
        if let windowID {
            guard let window = windows.first(where: { $0.windowID == windowID }) else {
                throw ValidationError("No window found with ID \(windowID). Run 'peek apps' to see available windows.")
            }
            return Resolved(windowID: window.windowID, pid: window.pid)
        }
        if let app {
            let matching = windows.filter { $0.ownerName.localizedCaseInsensitiveContains(app) }
            if let window = frontmostMatch(
                matching, onScreen: onScreen, frontToBack: frontToBack(), reachable: reachable
            ) {
                return Resolved(windowID: window.windowID, pid: window.pid)
            }
            if let running = AppManager.bestMatch(app, in: runningApps, windowOwners: windowOwners()) {
                let panel = frontmostPanel(
                    of: running.pid, onScreen: onScreen(), frontToBack: frontToBack(), reachable: reachable
                )
                return Resolved(windowID: panel?.windowID ?? 0, pid: running.pid)
            }
            throw ValidationError("No window found for app '\(app)'. Run 'peek apps' to see available apps.")
        }
        if let pid {
            let matching = windows.filter { $0.pid == pid }
            if let window = frontmostMatch(
                matching, onScreen: onScreen, frontToBack: frontToBack(), reachable: reachable
            ) {
                return Resolved(windowID: window.windowID, pid: window.pid)
            }
            if let panel = frontmostPanel(
                of: pid, onScreen: onScreen(), frontToBack: frontToBack(), reachable: reachable
            ) {
                return Resolved(windowID: panel.windowID, pid: pid)
            }
            if AppManager.application(pid: pid) != nil {
                return Resolved(windowID: 0, pid: pid)
            }
            throw ValidationError("No window found for PID \(pid). Run 'peek apps' to see available apps.")
        }
        throw ValidationError("Provide a window ID, --app, or --pid.")
    }

    /// Among windows matching `--app`/`--pid`, pick the frontmost on-screen one — the window
    /// highest in CGWindowList z-order. Activation and keyboard input target the app's key
    /// window, so a multi-window app must resolve to its frontmost window; enumeration order
    /// (SCShareableContent) is unrelated to z-order and unstable across calls, which would
    /// otherwise route input into an arbitrary background window. `frontToBack` is that z-order
    /// (on-screen window IDs).
    ///
    /// With no match on screen, the first one can be a window the app closed but kept in
    /// memory, so the same app's `frontmostPanel` comes before it.
    ///
    /// A window `reachable` says accessibility can't reach is passed over for the next one:
    /// macOS 27 draws an alert sheet in an on-screen window with no accessibility element, in
    /// front of the sheet it's attached to. When none is reachable, or `reachable` can't tell
    /// (nil: the app doesn't answer), it's the frontmost after all, so the command says why it
    /// can't be read.
    private static func frontmostMatch(
        _ matching: [WindowInfo],
        onScreen: () -> [WindowInfo],
        frontToBack: [CGWindowID],
        reachable: (WindowInfo) -> Bool?
    ) -> WindowInfo? {
        guard let fallback = matching.first(where: { $0.isOnScreen }) ?? matching.first else { return nil }
        let normal = ordered(matching, frontToBack: frontToBack)
        if let front = normal.first {
            return firstReachable(normal, reachable: reachable) ?? front
        }
        return frontmostPanel(
            of: fallback.pid, onScreen: onScreen(), frontToBack: frontToBack, reachable: reachable
        ) ?? fallback
    }

    /// The app's frontmost window among those the listing drops (panels, small windows, windows
    /// that float), all in `onScreen`. It must be one accessibility reaches, which a status item
    /// isn't. Its layer doesn't tell: a launcher's panel can share it.
    private static func frontmostPanel(
        of pid: pid_t,
        onScreen: [WindowInfo],
        frontToBack: [CGWindowID],
        reachable: (WindowInfo) -> Bool?
    ) -> WindowInfo? {
        firstReachable(ordered(onScreen.filter { $0.pid == pid }, frontToBack: frontToBack), reachable: reachable)
    }

    private static func ordered(_ windows: [WindowInfo], frontToBack: [CGWindowID]) -> [WindowInfo] {
        let byID = Dictionary(windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        return frontToBack.compactMap { byID[$0] }
    }

    /// Nil when there is none, or `reachable` can't tell before one is found.
    private static func firstReachable(_ windows: [WindowInfo], reachable: (WindowInfo) -> Bool?) -> WindowInfo? {
        for window in windows {
            switch reachable(window) {
            case true: return window
            case false: continue
            case nil: return nil
            }
        }
        return nil
    }
}
