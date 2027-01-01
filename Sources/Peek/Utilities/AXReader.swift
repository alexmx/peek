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
    private var focus: Result<AXUIElement?, PeekError>?
    private let readNode: NodeRead
    private let readFocus: FocusRead

    typealias NodeRead = (AXUIElement, TouchHost.FrameCorrection?, _ patience: TimeInterval) throws -> AXNode
    typealias FocusRead = (_ app: AXUIElement, _ patience: TimeInterval) throws -> AXUIElement?

    /// `target` is the app whose silence ends the walk. `readNode` and
    /// `readFocus` are replaced in tests.
    init(
        target: pid_t, deadline: AXDeadline = AXDeadline(),
        readNode: @escaping NodeRead = { try AXBridge.nodeFromElement($0, correcting: $1, patience: $2) },
        readFocus: @escaping FocusRead = { try AXBridge.focusedElement(of: $0, patience: $1) }
    ) {
        self.target = target
        self.deadline = deadline
        self.readNode = readNode
        self.readFocus = readFocus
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
        try read(element, otherwise: AXBridge.unansweredNode) {
            try readNode(element, correction, $0)
        }
    }

    /// `node`, read from `element`, marked if that's the focused element. For nodes that are
    /// reported; when the focus goes unanswered, none is marked.
    func markingFocus(_ node: AXNode, of element: AXUIElement) throws -> AXNode {
        var node = node
        do {
            node.focused = try isFocused(element)
        } catch PeekError.elementNotResponding {
            node.focused = false
        }
        return node
    }

    /// Read the target's focus, unless it was already. A search that marks the focus only in what
    /// it found does so before it starts, so running out of time then can't lose what it found.
    func loadFocus() throws {
        guard focus == nil else { return }
        try deadline.check()
        do {
            focus = try .success(readFocus(AXBridge.application(pid: target), AXBridge.defaultPatience))
        } catch PeekError.elementNotResponding {
            focus = .failure(.elementNotResponding)
        }
    }

    /// Whether `element` is the one the target has focused. Throws `elementNotResponding` when
    /// the app doesn't say, so an unknown focus isn't taken for being elsewhere.
    private func isFocused(_ element: AXUIElement) throws -> Bool {
        try loadFocus()
        guard let focused = try focus?.get() else { return false }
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

    /// Throws `elementNotResponding` when `filter` asks about the focus and the app doesn't say.
    func matches(_ element: AXUIElement, _ filter: ElementFilter) throws -> Bool {
        // First, and outside `read`, which would take an unknown focus for a mismatch.
        if let focused = filter.focused, try isFocused(element) != focused { return false }
        return try read(element, otherwise: false) { try AXBridge.elementMatches(element, filter, patience: $0) }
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
