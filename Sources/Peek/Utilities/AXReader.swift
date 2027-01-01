import ApplicationServices

/// Reads elements for one walk over an accessibility tree, deciding what an unanswered read
/// means for it. The walk stops at its deadline, or when the app it reads doesn't respond.
///
/// An element that doesn't answer in a responding app reads as unknown, unmatched or childless
/// and the walk goes on. So do the elements of another process that doesn't respond: a tree
/// can hold some (macOS 27's MenuBarAgent hosts other apps' status items). Such a process
/// isn't waited for, nor asked again, since every unanswered read takes ~1.5s.
final class AXReader {
    let target: pid_t
    private(set) var deadline: AXDeadline
    private var silentProcesses: Set<pid_t> = []
    /// Whether anything was passed over, so a search that found nothing may have missed it.
    private(set) var skippedAny = false
    /// The target's focused element, read once, when first needed. Nil until then.
    private var focus: AXUIElement??

    /// `target` is the app whose silence ends the walk.
    init(target: pid_t, deadline: AXDeadline = AXDeadline()) {
        self.target = target
        self.deadline = deadline
    }

    /// Bring the deadline forward to `seconds` from now, unless it's sooner already.
    func shortenDeadline(to seconds: TimeInterval) {
        if seconds < deadline.remaining { deadline = AXDeadline(limit: seconds) }
    }

    /// For a walk starting at `root`, whose app is the target.
    convenience init(root: AXUIElement, deadline: AXDeadline) {
        self.init(target: AXBridge.pid(of: root) ?? 0, deadline: deadline)
    }

    func node(of element: AXUIElement, correcting correction: TouchHost.FrameCorrection? = nil) throws -> AXNode {
        var node = try read(element, otherwise: AXBridge.unansweredNode) {
            try AXBridge.nodeFromElement(element, correcting: correction, patience: $0)
        }
        node.focused = try isFocused(element)
        return node
    }

    /// Whether `element` is the one the target has focused.
    func isFocused(_ element: AXUIElement) throws -> Bool {
        if focus == nil {
            let app = AXBridge.application(pid: target)
            focus = try .some(read(app, otherwise: nil) { try AXBridge.focusedElement(of: app, patience: $0) })
        }
        guard case let focused?? = focus else { return false }
        return CFEqual(focused, element)
    }

    /// The element's role and frame alone, for a hit-test passing it.
    func placement(
        of element: AXUIElement, correcting correction: TouchHost.FrameCorrection? = nil
    ) throws -> AccessibilityManager.Placement {
        try read(element, otherwise: AccessibilityManager.Placement(role: "unknown", frame: nil)) {
            try AXBridge.placement(of: element, correcting: correction, patience: $0)
        }
    }

    func children(of element: AXUIElement) throws -> [AXUIElement] {
        try read(element, otherwise: []) { try AXBridge.children(of: element, patience: $0) ?? [] }
    }

    func matches(_ element: AXUIElement, _ filter: ElementFilter) throws -> Bool {
        try read(element, otherwise: false) {
            try AXBridge.elementMatches(element, filter, isFocused: { try isFocused(element) }, patience: $0)
        }
    }

    func menuShortcut(of element: AXUIElement) throws -> String? {
        try read(element, otherwise: nil) { try AXBridge.menuShortcut(of: element, patience: $0) }
    }

    /// Whether `element` is what's on screen at the centre of `frame`, itself or through
    /// something inside it. False when it's hidden or covered, nil when that can't be told.
    func isOnTop(_ element: AXUIElement, in frame: CGRect) throws -> Bool? {
        try deadline.check()
        let hit: AXUIElement?
        do {
            hit = try AXBridge.elementAtSystemWide(x: frame.midX, y: frame.midY)
        } catch PeekError.elementNotResponding {
            return nil
        }
        guard let hit else { return false }
        return try read(hit, otherwise: nil) { try AXBridge.contains(element, hit: hit, patience: $0) }
    }

    /// Run `body`, which reads `element` and gets the patience to have with its app. Returns
    /// `fallback` if the element, or another process owning it, doesn't answer; throws
    /// `appNotResponding` or `appQuit` if the target doesn't, and `timeout` past the deadline.
    func read<T>(
        _ element: AXUIElement,
        otherwise fallback: @autoclosure () -> T,
        _ body: (_ patience: TimeInterval) throws -> T
    ) throws -> T {
        try deadline.check()
        let owner = AXBridge.pid(of: element)
        if let owner, silentProcesses.contains(owner) { return fallback() } // Counted when it fell silent.
        do {
            return try body(owner == target ? AXBridge.defaultPatience : 0)
        } catch PeekError.appNotResponding(let pid, _) where pid != target,
           PeekError.appQuit(let pid) where pid != target {
            silentProcesses.insert(pid)
            skippedAny = true
            return fallback()
        } catch PeekError.elementNotResponding {
            skippedAny = true
            return fallback()
        }
    }
}
