import CoreGraphics
import Foundation

extension RunActions {
    /// Time after a step for the app to show its effect, as `action --verify` waits.
    private static let settleDelay: TimeInterval = 0.15

    /// Actions on the app `plan` names. The app is looked up once, so a run can't move on to
    /// another one with a similar name; its window is looked up each time, because a step can
    /// open a sheet or a new window. With a `window_id` it's always that window.
    static func live(for plan: RunPlan) async throws -> RunActions {
        let pid = try await WindowTarget.resolve(windowID: plan.windowID, app: plan.app, pid: plan.pid).pid
        let windowID = plan.windowID
        // Keeps this run's screenshots apart from those of another run on the same app.
        let runID = UUID().uuidString.prefix(8)

        func frontWindow() async throws -> CGWindowID {
            try await WindowTarget.resolve(windowID: windowID, pid: pid).windowID
        }
        func matches(_ filter: ElementFilter, _ deadline: AXDeadline) async throws
            -> [AccessibilityManager.ElementMatch] {
            do {
                let window = try await AccessibilityManager.resolveWindow(pid: pid, windowID: frontWindow())
                return try AccessibilityManager.candidates(in: window, filter: filter, deadline: deadline)
            } catch PeekError.windowNotAccessible where windowID == nil {
                // Closing, or just opened: not read, so not "nothing there". Waiting retries.
                throw PeekError.elementNotResponding
            }
        }

        // Stricter than the `type` and `key` commands, which only need the app to have the keyboard: a run
        // also stops if the app, or the target window if there is one, can't be brought to the front.
        func prepareForKeys(requireFocus: Bool) async throws -> ElementOwner? {
            if requireFocus {
                return try await WindowTarget.prepareForKeys(
                    windowID: windowID, app: nil, pid: pid, requireFocus: true
                ).target
            }
            try await WindowTarget.activate(windowID: windowID, app: nil, pid: pid)
            return try await WindowTarget.activatedDestination(target: ElementOwner(pid: pid)).target
        }

        return RunActions(
            find: { try await Found(matches($0, $1)) },
            press: { try AXBridge.performAction("Press", on: $0) },
            findInAnyWindow: { filter, deadline in
                try AccessibilityManager.findInAnyWindow(filter, pid: pid, windowID: windowID, deadline: deadline)
            },
            click: { x, y, click in
                try await WindowTarget.activateAndGuard([(x, y)], windowID: windowID, app: nil, pid: pid)
                await InteractionManager.click(
                    x: Double(x), y: Double(y), count: click.count, button: click.button, flags: click.flags
                )
            },
            scroll: { x, y, deltaX, deltaY in
                try await WindowTarget.activateAndGuard([(x, y)], windowID: windowID, app: nil, pid: pid)
                await InteractionManager.scroll(
                    x: x, y: y, deltaX: Int32(clamping: deltaX), deltaY: Int32(clamping: deltaY),
                    mode: InteractionManager.scrollMode(x: x, y: y)
                )
            },
            type: { text, requireFocus in
                let target = try await prepareForKeys(requireFocus: requireFocus)
                try await InteractionManager.type(text: text, into: target)
            },
            key: { code, flags, requireFocus in
                _ = try await prepareForKeys(requireFocus: requireFocus)
                await InteractionManager.sendKey(keyCode: code, flags: flags)
            },
            capture: { output, label in
                let window = try await frontWindow()
                let path = try output ?? ScreenCaptureManager.defaultPath(named: "run_\(pid)_\(runID)_\(label)")
                return try await ScreenCaptureManager.capture(windowID: window, outputPath: path).path
            },
            settle: {
                try? await Delay.seconds(settleDelay)
                WindowManager.invalidateCache()
            },
            elements: {
                let window = try await AccessibilityManager.resolveWindow(pid: pid, windowID: frontWindow())
                return try AccessibilityManager.buildTree(from: window).flattened
            }
        )
    }
}

extension RunActions.Found {
    /// Nil when there are no matches.
    init?(_ matches: [AccessibilityManager.ElementMatch]) {
        guard let first = matches.first else { return nil }
        let others = Self.otherMatches(matches.map(\.node))
        self.init(node: first.node, element: first.ref, alsoMatched: others.map { $0.label ?? $0.role })
    }

    /// The matches after the first that are elements of their own. One inside an earlier match
    /// isn't: a button and the text inside it usually share a label. Two rows' "Delete" buttons
    /// are, and are exactly the case where the first may not be the one meant.
    static func otherMatches(_ nodes: [AXNode]) -> [AXNode] {
        var kept: [AXNode] = []
        for (index, node) in nodes.enumerated().dropFirst() {
            let inside = nodes[..<index].contains { outer in
                guard let inner = node.frame.map(CGRect.init), let outer = outer.frame.map(CGRect.init) else {
                    return false
                }
                return !inner.isEmpty && outer.contains(inner)
            }
            if !inside { kept.append(node) }
        }
        return kept
    }
}

private extension CGRect {
    init(_ frame: AXNode.FrameInfo) {
        self.init(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }
}
