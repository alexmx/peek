import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Low-level bridge to the macOS Accessibility API.
enum AXBridge {
    // MARK: - Role Helpers

    /// Strip the "AX" prefix from a role name for display (e.g. "AXButton" → "Button").
    static func stripAXPrefix(_ role: String) -> String {
        role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
    }

    /// Ensure a role has the "AX" prefix for AX API comparison (e.g. "Button" → "AXButton").
    static func ensureAXPrefix(_ role: String) -> String {
        role.hasPrefix("AX") ? role : "AX\(role)"
    }

    // MARK: - Attribute Helpers

    static func title(of element: AXUIElement) -> String? {
        string(of: element, key: kAXTitleAttribute)
    }

    static func subrole(of element: AXUIElement) -> String? {
        string(of: element, key: kAXSubroleAttribute)
    }

    /// The element's role without the "AX" prefix ("Button", "StaticText").
    static func role(of element: AXUIElement) -> String? {
        string(of: element, key: kAXRoleAttribute).map(stripAXPrefix)
    }

    private static func string(of element: AXUIElement, key: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &ref) == .success,
              let value = ref else { return nil }
        return stringValue(value)
    }

    private static func bool(of element: AXUIElement, key: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &ref) == .success,
              let value = ref else { return nil }
        if let num = value as? NSNumber { return num.boolValue }
        return nil
    }

    /// Nil when the element has no children. Throws like `answer`, so an app that doesn't
    /// answer isn't taken for an empty one.
    static func children(
        of element: AXUIElement,
        patience: TimeInterval = defaultPatience
    ) throws -> [AXUIElement]? {
        try attribute(kAXChildrenAttribute, of: element, patience: patience) as? [AXUIElement]
    }

    /// An attribute whose value is another element, such as an app's menu bar. Nil when
    /// there is none; throws like `answer`.
    static func elementAttribute(
        _ key: String, of element: AXUIElement, patience: TimeInterval = defaultPatience
    ) throws -> AXUIElement? {
        guard let value = try attribute(key, of: element, patience: patience),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        // swiftlint:disable:next force_cast
        return (value as! AXUIElement)
    }

    private static func attribute(
        _ key: String,
        of element: AXUIElement,
        patience: TimeInterval = defaultPatience
    ) throws -> CFTypeRef? {
        var ref: CFTypeRef?
        let result = try answer(from: pid(of: element), patience: patience) {
            AXUIElementCopyAttributeValue(element, key as CFString, &ref)
        }
        return result == .success ? ref : nil
    }

    /// The process that owns an element — not always the app whose tree it was reached
    /// through (macOS 27's MenuBarAgent hosts other apps' status items in its window).
    static func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    /// Extract a CGRect from an AXValue ref, if it is one.
    private static func cgRect(from raw: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(raw as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        var frameRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXFrame" as CFString, &frameRef) == .success,
           let frameRef, let rect = cgRect(from: frameRef) {
            return rect
        }

        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              CFGetTypeID(posRef!) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef!) == AXValueGetTypeID()
        else { return nil }

        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        else { return nil }

        return CGRect(origin: point, size: size)
    }

    // MARK: - Application

    static func application(pid: pid_t) -> AXUIElement {
        AXUIElementCreateApplication(pid)
    }

    /// System-wide hit-test: returns the topmost AX element at a screen point regardless of
    /// owning process. Used to identify what's under the cursor across any app or layer
    /// (Dock, menu bar, status items, popovers) without scoping to a known window or pid.
    /// Nil when there is none; throws `elementNotResponding` when the hit-test goes unanswered.
    static func elementAtSystemWide(x: CGFloat, y: CGFloat) throws -> AXUIElement? {
        let sysWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        switch AXUIElementCopyElementAtPosition(sysWide, Float(x), Float(y), &element) {
        case .success: return element
        case .cannotComplete: throw PeekError.elementNotResponding
        default: return nil
        }
    }

    /// Whether `element` is what a hit-test found (`hit`), or contains it. False when something
    /// else is there. Nil when that can't be told: `hit` is only a window of the element's own
    /// process (some elements on screen can't be hit, like macOS's own pill-shaped status item),
    /// or what contains it can't be followed up to its app. Throws like `answer`.
    static func contains(_ element: AXUIElement, hit: AXUIElement, patience: TimeInterval) throws -> Bool? {
        var current = hit
        for _ in 0..<maxHitAncestors {
            if CFEqual(current, element) { return true }
            guard let parent = try elementAttribute(kAXParentAttribute, of: current, patience: patience) else {
                guard role(of: current) == "Application" else { return nil }
                return role(of: hit) == "Window" && pid(of: hit) == pid(of: element) ? nil : false
            }
            current = parent
        }
        return nil
    }

    /// How deep in its app's tree a hit-test may land. Web pages nest far deeper than this.
    private static let maxHitAncestors = 25

    /// Whether an app answers accessibility requests. False for one that is frozen or too
    /// busy to reply (after the ~1.5s the system waits), or that has no accessibility support.
    static func isResponding(pid: pid_t) -> Bool {
        var ref: CFTypeRef?
        return AXUIElementCopyAttributeValue(application(pid: pid), kAXRoleAttribute as CFString, &ref)
            != .cannotComplete
    }

    /// How long an app may stay silent before it counts as not responding. Long enough for one
    /// that is starting up or busy for a moment. A frozen app fails after about 4.6s: the
    /// read and each check that the app answers take 1.5s to fail.
    static let defaultPatience: TimeInterval = 4

    /// Run `read`, which reads an element owned by `pid`, and return its result. If it goes
    /// unanswered, wait for the app to answer again and repeat it once. Throws
    /// `appNotResponding` if the app stays silent for `patience` seconds, or
    /// `elementNotResponding` if it answers but this read still doesn't. An app that quits
    /// meanwhile goes unanswered too: throws `appQuit` as soon as its process is gone.
    static func answer(
        from pid: pid_t?,
        patience: TimeInterval = defaultPatience,
        isResponding: (pid_t) -> Bool = isResponding(pid:),
        _ read: () -> AXError
    ) throws -> AXError {
        let silence = AXDeadline(limit: patience)
        let first = read()
        guard first == .cannotComplete, let pid else { return first }
        if hasExited(pid) { throw PeekError.appQuit(pid) }
        while !isResponding(pid) {
            if hasExited(pid) { throw PeekError.appQuit(pid) }
            if silence.hasPassed {
                let name = AppManager.application(pid: pid)?.localizedName ?? "Unknown"
                throw PeekError.appNotResponding(pid, name)
            }
            Delay.blockingMilliseconds(100)
        }
        let second = read()
        if second == .cannotComplete {
            throw hasExited(pid) ? PeekError.appQuit(pid) : PeekError.elementNotResponding
        }
        return second
    }

    /// Whether the process is gone, or a zombie: exited, but not yet waited for by whatever
    /// launched it. Asks the kernel rather than NSWorkspace, which doesn't know every process
    /// that owns elements.
    static func hasExited(_ pid: pid_t) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0 else { return false }
        return size == 0 || Int32(info.kp_proc.p_stat) == SZOMB
    }

    static func prewarm(pid: pid_t) {
        var ref: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(application(pid: pid), kAXWindowsAttribute as CFString, &ref)
    }

    /// An app's top-level windows, minimized ones included but not those on another Space.
    /// Throws like `answer`.
    static func windows(pid: pid_t) throws -> [AXUIElement] {
        try attribute(kAXWindowsAttribute, of: application(pid: pid)) as? [AXUIElement] ?? []
    }

    /// Get the AXUIElement for a specific window by CGWindowID: a top-level window, or a
    /// sheet attached to one or to another sheet (an alert on an edit sheet). Nil when
    /// nothing matches — AX doesn't expose background tabs or windows on another Space, and
    /// another window must never stand in for the one asked for. Exception: if the app
    /// reports no window IDs at all (the private bridge is unsupported) and has exactly one
    /// window, that window is returned. Throws like `answer`.
    static func window(pid: pid_t, windowID: CGWindowID) throws -> AXUIElement? {
        try window(windowID, in: windows(pid: pid))
    }

    /// `window(pid:windowID:)` among an app's top-level `windows`, already read.
    private static func window(_ windowID: CGWindowID, in windows: [AXUIElement]) throws -> AXUIElement? {
        guard !windows.isEmpty else { return nil }

        let ids = windows.map(cgWindowID(of:))
        if let index = ids.firstIndex(of: windowID) {
            return windows[index]
        }
        var sheets = windows
        while true {
            sheets = try sheets.flatMap { try (children(of: $0) ?? []).filter(isSheet) }
            if sheets.isEmpty { break }
            if let sheet = sheets.first(where: { cgWindowID(of: $0) == windowID }) {
                return sheet
            }
        }
        if windows.count == 1, ids.allSatisfy({ $0 == nil }) {
            return windows[0]
        }
        return nil
    }

    /// The groups of tabs directly in each of an app's top-level windows, which is where a
    /// window's tab bar is. Throws like `answer`.
    static func tabGroups(pid: pid_t) throws -> [WindowTabs.Group<AXUIElement>] {
        try windows(pid: pid).flatMap { window in
            let windowTitle = title(of: window) ?? ""
            return try (children(of: window) ?? []).filter { role(of: $0) == "TabGroup" }.map { group in
                let tabs = try (children(of: group) ?? []).filter { role(of: $0) == "RadioButton" }.map { tab in
                    WindowTabs.Tab(
                        title: title(of: tab) ?? "", isSelected: bool(of: tab, key: kAXValueAttribute) ?? false,
                        element: tab
                    )
                }
                return WindowTabs.Group(windowTitle: windowTitle, tabs: tabs)
            }
        }
    }

    // MARK: - Quick checks

    /// How long a quick check waits for an app to answer, in seconds. A quick check helps
    /// choose or confirm a window and says "don't know" (nil) rather than wait for a silent
    /// app: the command's own read reports that app, after `defaultPatience`, so waiting here
    /// too would double the time to say so. Not a verdict on the app, which only `answer` gives.
    private static let quickCheckTimeout: Float = 0.25

    /// An app's top-level windows, read with `quickCheckTimeout`. Nil when the app doesn't
    /// answer in time or exposes none.
    private static func quickWindows(pid: pid_t) -> [AXUIElement]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, quickCheckTimeout)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
              let windows = ref as? [AXUIElement], !windows.isEmpty
        else { return nil }
        return windows
    }

    /// Whether accessibility reaches `windowID` (as `window(pid:windowID:)` would find it). A
    /// quick check: nil when the app doesn't answer in time.
    static func reaches(pid: pid_t, windowID: CGWindowID) -> Bool? {
        guard let windows = quickWindows(pid: pid) else { return nil }
        do {
            return try window(windowID, in: windows) != nil
        } catch {
            return nil
        }
    }

    /// The CGWindowIDs of an app's top-level windows. A quick check: nil when the app doesn't
    /// answer in time, or when one of its windows has no ID (the private bridge is
    /// unsupported, so the set wouldn't be complete).
    static func topLevelWindowIDs(pid: pid_t) -> Set<CGWindowID>? {
        guard let ids = quickWindows(pid: pid)?.map(cgWindowID(of:)), ids.allSatisfy({ $0 != nil }) else {
            return nil
        }
        return Set(ids.compactMap(\.self))
    }

    /// The window an app sends its keys to, while it has the keyboard. Can be a sheet.
    static func focusedWindowID(pid: pid_t) throws -> CGWindowID? {
        try elementAttribute(kAXFocusedWindowAttribute, of: application(pid: pid)).flatMap(cgWindowID)
    }

    private static func cgWindowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(element, &id) == .success ? id : nil
    }

    private static func isSheet(_ element: AXUIElement) -> Bool {
        string(of: element, key: kAXRoleAttribute) == kAXSheetRole
    }

    // MARK: - Node Extraction

    // `nonisolated(unsafe)`: CFArray isn't Sendable but this is an immutable, read-only constant.
    nonisolated(unsafe) private static let nodeAttributeKeys: CFArray = [
        kAXRoleAttribute,
        kAXTitleAttribute,
        kAXValueAttribute,
        kAXDescriptionAttribute,
        kAXEnabledAttribute,
        "AXFrame",
        statusLabelAttribute
    ] as CFArray

    /// A Dock item's badge ("23", "•"). Dock items carry no AXValue, so the badge
    /// stands in as the node's `value` — see `displayValue`.
    private static let statusLabelAttribute = "AXStatusLabel"

    /// Stands in for an element that didn't answer.
    static var unansweredNode: AXNode {
        AXNode(
            role: "unknown", title: nil, value: nil, description: nil, enabled: nil, frame: nil, children: []
        )
    }

    /// Read all standard attributes from an element and produce an AXNode (no children).
    /// Batches the attribute reads into a single AX IPC roundtrip when supported,
    /// falling back per-attribute when the batched call fails. Throws like
    /// `answer`. `correction` maps the frame of an element inside Device Hub's rotated iOS
    /// content back onto the screen.
    static func nodeFromElement(
        _ element: AXUIElement,
        correcting correction: TouchHost.FrameCorrection? = nil,
        patience: TimeInterval = defaultPatience
    ) throws -> AXNode {
        func frameInfo(_ rect: CGRect?) -> AXNode.FrameInfo? {
            rect.map { AXNode.FrameInfo(correction?.apply($0) ?? $0) }
        }
        var valuesRef: CFArray?
        let result = try answer(from: pid(of: element), patience: patience) {
            AXUIElementCopyMultipleAttributeValues(
                element, nodeAttributeKeys, AXCopyMultipleAttributeOptions(rawValue: 0), &valuesRef
            )
        }
        let node = if result == .success, let values = valuesRef as? [Any], values.count == 7 {
            AXNode(
                role: stripAXPrefix((values[0] as? String) ?? "unknown"),
                title: values[1] as? String,
                value: displayValue(value: values[2], statusLabel: values[6]),
                description: values[3] as? String,
                enabled: (values[4] as? NSNumber)?.boolValue,
                frame: frameInfo(cgRect(from: values[5] as CFTypeRef)),
                children: []
            )
        } else {
            AXNode(
                role: role(of: element) ?? "unknown",
                title: string(of: element, key: kAXTitleAttribute),
                value: displayValue(of: element),
                description: string(of: element, key: kAXDescriptionAttribute),
                enabled: bool(of: element, key: kAXEnabledAttribute),
                frame: frameInfo(frame(of: element)),
                children: []
            )
        }
        return textContentFallback(node, element: element)
    }

    // `nonisolated(unsafe)`: as for `nodeAttributeKeys`.
    nonisolated(unsafe) private static let placementAttributeKeys = [kAXRoleAttribute, "AXFrame"] as CFArray

    /// An element's role and frame as `nodeFromElement` reports them, without its other
    /// attributes, which can be slow to read (a text view's whole text). Throws like `answer`.
    static func placement(
        of element: AXUIElement,
        correcting correction: TouchHost.FrameCorrection? = nil,
        patience: TimeInterval = defaultPatience
    ) throws -> AccessibilityManager.Placement {
        var valuesRef: CFArray?
        let result = try answer(from: pid(of: element), patience: patience) {
            AXUIElementCopyMultipleAttributeValues(
                element, placementAttributeKeys, AXCopyMultipleAttributeOptions(rawValue: 0), &valuesRef
            )
        }
        let role: String?
        let rect: CGRect?
        if result == .success, let values = valuesRef as? [Any], values.count == 2 {
            role = (values[0] as? String).map(stripAXPrefix)
            rect = cgRect(from: values[1] as CFTypeRef)
        } else {
            role = self.role(of: element)
            rect = frame(of: element)
        }
        return AccessibilityManager.Placement(
            role: role ?? "unknown",
            frame: rect.map { AXNode.FrameInfo(correction?.apply($0) ?? $0) }
        )
    }

    /// Inline character cap for parameterized text pulled into a node's `value`.
    /// Keeps tree/find output bounded; the full string is read via `peek text`.
    static let inlineTextCap = 2000

    /// When a text element exposes no AXValue but does carry parameterized text
    /// (AXStringForRange), fill `value` with a capped preview and flag the overflow.
    private static func textContentFallback(_ node: AXNode, element: AXUIElement) -> AXNode {
        guard node.value?.isEmpty ?? true, textContentRoles.contains(node.role),
              let total = numberOfCharacters(of: element), total > 0,
              let text = string(of: element, offset: 0, length: min(total, inlineTextCap))
        else { return node }
        let truncated = total > inlineTextCap
        return AXNode(
            role: node.role,
            title: node.title,
            value: text,
            description: node.description,
            enabled: node.enabled,
            frame: node.frame,
            children: node.children,
            valueTruncated: truncated ? true : nil,
            valueLength: truncated ? total : nil
        )
    }

    /// The string a node reports as its `value`: AXValue, or — when that is absent or
    /// empty — the element's status label. `statusLabel` is only evaluated on that path.
    static func displayValue(value: Any?, statusLabel: @autoclosure () throws -> Any?) rethrows -> String? {
        let value = value.flatMap(stringValue)
        if let value, !value.isEmpty { return value }
        if let label = try statusLabel() as? String, !label.isEmpty { return label }
        return value
    }

    private static func displayValue(of element: AXUIElement) -> String? {
        displayValue(
            value: string(of: element, key: kAXValueAttribute),
            statusLabel: string(of: element, key: statusLabelAttribute)
        )
    }

    private static func stringValue(_ raw: Any) -> String? {
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    /// Check whether an element matches `filter` without building a full AXNode — only
    /// the attributes the active filters need are read (see `ElementFilter.matches`).
    /// Throws like `answer`, so no answer isn't taken for a mismatch.
    static func elementMatches(
        _ element: AXUIElement,
        _ filter: ElementFilter,
        patience: TimeInterval = defaultPatience
    ) throws -> Bool {
        func read(_ key: String) throws -> String? {
            try attribute(key, of: element, patience: patience).flatMap(stringValue)
        }
        return try filter.matches(
            role: { try read(kAXRoleAttribute).map(stripAXPrefix) ?? "unknown" },
            title: { try read(kAXTitleAttribute) },
            value: { try displayValue(value: read(kAXValueAttribute), statusLabel: read(statusLabelAttribute)) },
            description: { try read(kAXDescriptionAttribute) },
            enabled: { try (attribute(kAXEnabledAttribute, of: element, patience: patience) as? NSNumber)?.boolValue }
        )
    }

    // MARK: - Actions

    /// Return the AX action names supported by an element (with the "AX" prefix stripped).
    /// Returns an empty array if the element exposes no actions or AX failed to enumerate.
    static func supportedActions(of element: AXUIElement) -> [String] {
        var ref: CFArray?
        guard AXUIElementCopyActionNames(element, &ref) == .success,
              let names = ref as? [String] else { return [] }
        return names.map(stripAXPrefix)
    }

    /// What an app's answer to an action says about whether it ran.
    enum ActionReply {
        /// It ran: the app said so, or answered with an error that only means the element went away.
        case accepted
        /// It may have run. A general failure doesn't tell: SwiftUI answers so when a button
        /// leaves the window in its own press, and an app whose action really failed can too.
        case unconfirmed
    }

    /// Read an app's answer to an action the element was seen to support; throws when it failed.
    static func reply(to action: String, result: AXError) throws -> ActionReply {
        switch result {
        case .success: .accepted
        // The element supported the action a moment ago, so these mean SwiftUI recreated it
        // meanwhile, and the action landed on the new one.
        case .cannotComplete, .invalidUIElement, .attributeUnsupported: .accepted
        case .failure: .unconfirmed
        default: throw PeekError.actionFailed(action, result)
        }
    }

    /// Perform an AX action on an element.
    /// Verifies the action is in the element's supported list first to avoid silent no-ops
    /// (e.g. ShowMenu on a regular button, or typoed action names). `reply(to:result:)` reads the app's answer.
    ///
    /// `Select` is a pseudo-action: rows/items (NSOutlineView, NSTableView, source lists)
    /// expose no AXPress — selection is done by setting AXSelected, not performing an action.
    static func performAction(_ action: String, on element: AXUIElement) throws -> ActionReply {
        if action.caseInsensitiveCompare("Select") == .orderedSame {
            try setSelected(element)
            return .accepted
        }

        let axAction = ensureAXPrefix(action)
        let supported = supportedActions(of: element)
        let stripped = stripAXPrefix(axAction)
        if !supported.contains(stripped) {
            throw PeekError.unsupportedAction(stripped, supported: supported)
        }

        return try reply(to: axAction, result: AXUIElementPerformAction(element, axAction as CFString))
    }

    /// Select an element by setting AXSelected = true — the AX path for rows/items that
    /// don't support AXPress.
    ///
    /// The labeled element an agent matches (a StaticText/Cell inside a row) usually
    /// isn't itself selectable, while its enclosing AXRow is. So try the element, then
    /// climb to the nearest ancestor whose AXSelected is settable. Throws if nothing in
    /// the chain is selectable.
    private static func setSelected(_ element: AXUIElement) throws {
        var current: AXUIElement? = element
        var hops = 0
        while let el = current, hops < 6 {
            if isSelectable(el),
               AXUIElementSetAttributeValue(el, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success {
                return
            }
            current = parent(of: el)
            hops += 1
        }
        throw PeekError.actionFailed("Select", .attributeUnsupported)
    }

    private static func isSelectable(_ element: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXSelectedAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    private static func parent(of element: AXUIElement) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        // swiftlint:disable:next force_cast
        return (ref as! AXUIElement)
    }

    /// Raise a window (fire-and-forget).
    static func raise(_ element: AXUIElement) {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    /// Ask the app itself to come to the front, by setting its AXFrontmost. macOS refuses an
    /// ordinary activation request for some apps (a bare executable outside an app bundle); the
    /// app honours this one, since it activates itself.
    static func bringToFront(pid: pid_t) {
        AXUIElementSetAttributeValue(application(pid: pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    // MARK: - Parameterized Text Attributes

    /// Roles whose text content may live behind parameterized attributes
    /// (AXStringForRange) rather than a plain AXValue — e.g. SwiftUI static text.
    static let textContentRoles: Set<String> = ["StaticText", "TextArea", "TextField"]

    /// Total character count of a text element (plain AXNumberOfCharacters).
    static func numberOfCharacters(of element: AXUIElement) -> Int? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &ref) == .success,
              let count = ref as? Int else { return nil }
        return count
    }

    /// Read `length` characters starting at `offset` via the parameterized
    /// AXStringForRange attribute. Returns nil if the element doesn't support it.
    static func string(of element: AXUIElement, offset: Int, length: Int) -> String? {
        var range = CFRange(location: offset, length: length)
        guard let param = AXValueCreate(.cfRange, &range) else { return nil }
        var ref: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXStringForRangeParameterizedAttribute as CFString, param, &ref
        ) == .success, let str = ref as? String else { return nil }
        return str
    }

    /// Screen-space bounding rectangle of a character range via the parameterized
    /// AXBoundsForRange attribute (top-left origin, same convention as AXFrame).
    /// A multi-line range returns a single enclosing rect. Nil if unsupported.
    static func bounds(of element: AXUIElement, offset: Int, length: Int) -> CGRect? {
        var range = CFRange(location: offset, length: length)
        guard let param = AXValueCreate(.cfRange, &range) else { return nil }
        var ref: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, param, &ref
        ) == .success, let value = ref else { return nil }
        return cgRect(from: value)
    }

    /// Current selection/caret of a text element (plain AXSelectedTextRange).
    /// `length == 0` is a caret position; `> 0` is a selected span. Nil if unsupported.
    static func selectedRange(of element: AXUIElement) -> (offset: Int, length: Int)? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &ref) == .success,
              let value = ref, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return (range.location, range.length)
    }

    // MARK: - Menu Attributes

    /// A menu item's keyboard shortcut ("⇧⌘T"), if it has one. Throws like `answer`.
    static func menuShortcut(of element: AXUIElement, patience: TimeInterval = defaultPatience) throws -> String? {
        guard let cmdChar = try attribute(kAXMenuItemCmdCharAttribute, of: element, patience: patience) as? String,
              !cmdChar.isEmpty
        else { return nil }
        let modifiers = try attribute(kAXMenuItemCmdModifiersAttribute, of: element, patience: patience)
        let mods = (modifiers as? NSNumber)?.intValue ?? 0

        var result = ""
        if mods & (1 << 2) != 0 { result += "⌃" }
        if mods & (1 << 1) != 0 { result += "⌥" }
        if mods & (1 << 0) != 0 { result += "⇧" }
        if mods & (1 << 3) == 0 { result += "⌘" } // No command modifier flag
        result += cmdChar

        return result
    }
}

// MARK: - AXError

extension AXError {
    var label: String {
        switch self {
        case .success: "success"
        case .failure: "general failure"
        case .illegalArgument: "illegal argument"
        case .invalidUIElement: "invalid UI element"
        case .invalidUIElementObserver: "invalid observer"
        case .cannotComplete: "cannot complete"
        case .attributeUnsupported: "attribute unsupported"
        case .actionUnsupported: "action not supported on this element"
        case .notificationUnsupported: "notification unsupported"
        case .notImplemented: "not implemented"
        case .notificationAlreadyRegistered: "notification already registered"
        case .notificationNotRegistered: "notification not registered"
        case .apiDisabled: "accessibility API disabled"
        case .noValue: "no value"
        case .parameterizedAttributeUnsupported: "parameterized attribute unsupported"
        case .notEnoughPrecision: "not enough precision"
        @unknown default: "unknown error (\(rawValue))"
        }
    }
}

/// Private API to extract a CGWindowID from an AXUIElement.
/// Apple provides no public bridge between the Accessibility and CGWindow worlds,
/// so this is the standard workaround used by tools like Hammerspoon and yabai.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(
    _ element: AXUIElement,
    _ windowID: UnsafeMutablePointer<CGWindowID>
) -> AXError
