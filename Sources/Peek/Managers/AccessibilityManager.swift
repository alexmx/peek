import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// High-level accessibility operations: window/menu bar resolution, tree building, and element search.
enum AccessibilityManager {
    static let maxDepth = 50

    // MARK: - Resolution

    /// Resolve a window element, activating the app and retrying if needed.
    ///
    /// `windowID == 0` is a sentinel meaning "this app has no AXWindow" — the AXApplication
    /// element is returned instead. Used for window-less system UI (Dock, Control Center,
    /// Notification Center, menu-bar status items) whose AX tree is rooted directly on the
    /// application element with no intermediate window.
    static func resolveWindow(pid: pid_t, windowID: CGWindowID) throws -> AXUIElement {
        try PermissionManager.requireAccessibility()

        if windowID == 0 {
            return AXBridge.application(pid: pid)
        }

        guard let window = try retryAfterActivating(
            pid: pid,
            fetch: { try AXBridge.window(pid: pid, windowID: windowID) }
        )
        else { throw PeekError.windowNotAccessible(windowID) }
        return window
    }

    /// Get the main menu bar element for an application, activating if needed.
    static func menuBar(pid: pid_t) throws -> AXUIElement {
        try PermissionManager.requireAccessibility()

        let app = AXBridge.application(pid: pid)
        guard let bar = try retryAfterActivating(
            pid: pid,
            fetch: { try AXBridge.elementAttribute(kAXMenuBarAttribute, of: app) }
        )
        else { throw PeekError.noMenuBar(pid) }
        return bar
    }

    /// An app's top-level status items (NSStatusItem / SwiftUI MenuBarExtra), activating if
    /// needed: the children of the "extras" menu bar on its AXApplication, then those only
    /// MenuBarAgent has. On macOS 27 the app's own bar holds just the items that are showing,
    /// and is missing when none is — see `hostedStatusItems`. Throws `noExtrasMenuBar` when
    /// neither turns anything up.
    static func statusItems(pid: pid_t) throws -> [AXUIElement] {
        try PermissionManager.requireAccessibility()

        let app = AXBridge.application(pid: pid)
        let items: [AXUIElement]? = try retryAfterActivating(pid: pid) {
            if let bar = try AXBridge.elementAttribute(kAXExtrasMenuBarAttribute, of: app) {
                let own = try AXBridge.children(of: bar) ?? []
                // The app's own items must stay usable when MenuBarAgent doesn't answer.
                let hosted = (try? hostedStatusItems(pid: pid)) ?? []
                let reader = AXReader(target: pid)
                return try mergeStatusItems(own: own, hosted: hosted) { try reader.node(of: $0).frame }
            }
            let hosted = try hostedStatusItems(pid: pid)
            return hosted.isEmpty ? nil : hosted
        }
        guard let items else { throw PeekError.noExtrasMenuBar(pid) }
        return items
    }

    /// `own` followed by the `hosted` items that aren't one of them. An item in both has a
    /// different element in each, at the same position; the app's own is kept, because its
    /// opened menu can be read. Hidden items share a position, but none of `own` is there.
    static func mergeStatusItems<Item>(
        own: [Item],
        hosted: [Item],
        frame: (Item) throws -> AXNode.FrameInfo?
    ) rethrows -> [Item] {
        guard !hosted.isEmpty else { return own }
        let taken = try own.compactMap(frame)
        return try own + hosted.filter { item in
            guard let place = try frame(item) else { return true }
            return !taken.contains { $0.x == place.x && $0.y == place.y }
        }
    }

    private static let menuBarAgentBundleID = "com.apple.MenuBarAgent"

    /// How far below MenuBarAgent's AXApplication a hosted status item can sit
    /// (window > group > group > item, with headroom).
    private static let hostedStatusItemMaxDepth = 6

    /// macOS 27 draws every status item inside MenuBarAgent's menu-bar window. The item's
    /// element there still belongs to the app that created it, so the ones owned by `pid`
    /// are that app's status items. Empty before macOS 27 (no MenuBarAgent).
    private static func hostedStatusItems(pid: pid_t) throws -> [AXUIElement] {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: menuBarAgentBundleID).first,
              agent.processIdentifier != pid else { return [] }

        var items: [AXUIElement] = []
        let reader = AXReader(target: agent.processIdentifier)
        func collect(below element: AXUIElement, depth: Int) throws {
            guard depth < hostedStatusItemMaxDepth else { return }
            for child in try reader.children(of: element) {
                let owner = AXBridge.pid(of: child)
                if owner == agent.processIdentifier {
                    try collect(below: child, depth: depth + 1)
                } else if owner == pid, AXBridge.role(of: child) != "Application" {
                    // An item with no accessible view surfaces as the app's own AXApplication.
                    // Other apps' items are never read, so a frozen one can't slow this down.
                    items.append(child)
                }
            }
        }
        try collect(below: AXBridge.application(pid: agent.processIdentifier), depth: 0)
        return items
    }

    /// Run `fetch`; if it finds nothing — typically because the app is on another Space and
    /// its AX tree is inaccessible — activate the app and retry until 2s have passed. Returns
    /// nil if `fetch` never succeeds; throws `appNotResponding` if the app doesn't answer
    /// accessibility requests, or `appQuit` if it's gone.
    ///
    /// Sync on purpose: a rare off-Space path; the common case returns on the first fetch
    /// without sleeping. Going async would ripple through the whole sync AX-read call graph.
    static func retryAfterActivating<T>(pid: pid_t, fetch: () throws -> T?) throws -> T? {
        guard let app = AppManager.application(pid: pid) else { return try fetch() }
        return try retry(until: AXDeadline(limit: 2), activate: { app.activate() }, fetch: fetch)
    }

    /// Call `fetch` until it returns a value, pausing 100ms between calls, or until `deadline`
    /// passes (nil). `activate` runs the first time it finds nothing, and at least one more
    /// call follows. Errors are rethrown at once, so an app that isn't responding is never
    /// activated: that can't help, and takes the focus away.
    static func retry<T>(until deadline: AXDeadline, activate: () -> Void, fetch: () throws -> T?) rethrows -> T? {
        if let value = try fetch() { return value }
        activate()
        repeat {
            Delay.blockingMilliseconds(100)
            if let value = try fetch() { return value }
        } while !deadline.hasPassed
        return nil
    }

    // MARK: - Tree Building

    /// Recursively build a full AXNode tree from an element. Throws `timeout` past `deadline`.
    static func buildTree(
        from element: AXUIElement,
        depth: Int = 0,
        limit: Int = maxDepth,
        deadline: AXDeadline = AXDeadline()
    ) throws -> AXNode {
        var walk = Walk(root: element, reader: AXReader(root: element, deadline: deadline))
        return try buildTree(from: element, correction: nil, depth: depth, limit: limit, walk: &walk)
    }

    private static func buildTree(
        from element: AXUIElement,
        correction: TouchHost.FrameCorrection?,
        depth: Int,
        limit: Int,
        walk: inout Walk
    ) throws -> AXNode {
        var node = try walk.reader.markingFocus(walk.reader.node(of: element, correcting: correction), of: element)
        if depth < limit {
            let children = try walk.children(of: element, correction: correction)
            for child in children.elements where walk.enter(child) {
                try node.children.append(buildTree(
                    from: child, correction: children.correction, depth: depth + 1, limit: limit, walk: &walk
                ))
            }
        }

        return node
    }

    // MARK: - Inspection

    static func inspect(pid: pid_t, windowID: CGWindowID, maxDepth: Int? = nil) throws -> AXNode {
        let window = try resolveWindow(pid: pid, windowID: windowID)
        return try buildTree(from: window, depth: 0, limit: maxDepth ?? Self.maxDepth)
    }

    // MARK: - Element Search

    /// A found element: the live AXUIElement reference plus its AXNode snapshot.
    /// `frameCorrection` is set inside Device Hub's rotated iOS content; it maps other
    /// rects read off `ref` (text bounds) onto the screen the way `node.frame` already is.
    struct ElementMatch {
        let ref: AXUIElement
        let node: AXNode
        let frameCorrection: TouchHost.FrameCorrection?
    }

    /// Search the tree for nodes matching `filter`.
    static func find(
        pid: pid_t,
        windowID: CGWindowID,
        filter: ElementFilter,
        limit: Int? = nil,
        deadline: AXDeadline = AXDeadline()
    ) throws -> [AXNode] {
        let window = try resolveWindow(pid: pid, windowID: windowID)
        let reader = AXReader(root: window, deadline: deadline)
        try reader.loadFocus()
        // Only one element has the focus, so there's nothing to look for after it.
        let limit = filter.focused == true ? 1 : limit
        return try findAll(in: window, filter: filter, limit: limit, reader: reader)
            .map { try reader.markingFocus($0.node, of: $0.ref) }
    }

    /// The first element matching `filter` in any of the app's windows, or only in `windowID`
    /// when given; nil when there is none, to check that something has gone. Looking at the
    /// front window alone would miss it whenever a new one opens over the element.
    ///
    /// A closed window has nothing in it, but an app that quit throws `appQuit`, and a search
    /// that passed over something, or a window macOS lists but doesn't expose, throws
    /// `elementNotResponding`: the element may still be there. That is a `windowID` that is a
    /// background tab or on another Space, or, without one, an app whose every window is on
    /// another Space or closed but kept in memory. The menu bar is left out, and so are
    /// background tabs and other Spaces' windows while the app has one here.
    static func findInAnyWindow(
        _ filter: ElementFilter,
        pid: pid_t,
        windowID: CGWindowID?,
        deadline: AXDeadline
    ) throws -> AXNode? {
        guard AppManager.application(pid: pid)?.isTerminated == false else {
            throw PeekError.appQuit(pid)
        }
        try PermissionManager.requireAccessibility()
        let roots: [AXUIElement]
        if let windowID {
            if let window = try AXBridge.window(pid: pid, windowID: windowID) {
                roots = [window]
            } else if WindowManager.windowInfo(byID: windowID) != nil {
                throw PeekError.elementNotResponding
            } else {
                roots = []
            }
        } else {
            roots = try searchableRoots(pid: pid)
        }
        let reader = AXReader(target: pid, deadline: deadline)
        return try firstMatch(in: roots, skippedAny: { reader.skippedAny }) {
            try findAll(in: $0, filter: filter, limit: 1, reader: reader).first?.node
        }
    }

    /// The first node `search` finds, trying every root in turn. When it finds none but
    /// `skippedAny` says part of the app went unread, throws `elementNotResponding`.
    static func firstMatch<Root>(
        in roots: [Root],
        skippedAny: () -> Bool,
        search: (Root) throws -> AXNode?
    ) throws -> AXNode? {
        for root in roots {
            if let node = try search(root) { return node }
        }
        if skippedAny() { throw PeekError.elementNotResponding }
        return nil
    }

    private static func searchableRoots(pid: pid_t) throws -> [AXUIElement] {
        try searchableRoots(
            windows: AXBridge.windows(pid: pid),
            listsWindow: WindowManager.hasWindow(pid: pid),
            appChildren: { try AXBridge.children(of: AXBridge.application(pid: pid)) ?? [] },
            role: AXBridge.role(of:)
        )
    }

    /// Where to look for an element that should be gone: the app's `windows`; for window-less
    /// UI (the Dock), `appChildren` without the menu bar. When the app exposes no window but
    /// `listsWindow` says macOS lists one (on another Space, or closed but kept in memory),
    /// throws `elementNotResponding`: it can't be read, so the element may be in it.
    static func searchableRoots<Root>(
        windows: [Root],
        listsWindow: Bool,
        appChildren: () throws -> [Root],
        role: (Root) -> String?
    ) throws -> [Root] {
        if !windows.isEmpty { return windows }
        if listsWindow { throw PeekError.elementNotResponding }
        return try appChildren().filter { role($0) != "MenuBar" }
    }

    /// Least time `waitFor` gives a walk, so the last one, started as the timeout is reached,
    /// can still get through a large window.
    private static let minimumWaitRead: TimeInterval = 2

    /// Call `read` every `interval` seconds until it returns a value. An app that doesn't
    /// answer, or a walk that runs out of time, counts as "not yet": the app may be busy with
    /// the very work being waited for. After `timeout` seconds throws `timeout`, or
    /// `appNotResponding` if the app still wasn't answering. `read` runs a last time as the
    /// timeout is reached, and gets the time limit for its walk; `onPoll` runs after each miss with the seconds
    /// elapsed.
    static func waitFor<T>(
        _ operation: String,
        timeout: TimeInterval,
        interval: TimeInterval,
        onPoll: (TimeInterval) async -> Void = { _ in },
        read: (AXDeadline) async throws -> T?
    ) async throws -> T {
        let deadline = AXDeadline(limit: timeout)
        var lastError: PeekError?
        while true {
            do {
                lastError = nil
                let limit = min(AXDeadline.walkLimit, max(minimumWaitRead, deadline.remaining))
                if let value = try await read(AXDeadline(limit: limit)) { return value }
            } catch let error as PeekError {
                switch error {
                case .appNotResponding, .elementNotResponding, .timeout: lastError = error
                default: throw error
                }
            }
            if deadline.hasPassed { break }
            await onPoll(timeout - deadline.remaining)
            try await Delay.seconds(min(interval, max(0, deadline.remaining)))
        }
        if case .appNotResponding? = lastError, let lastError { throw lastError }
        throw PeekError.timeout(operation, timeout)
    }

    /// A range of text read from an element via parameterized AX attributes.
    /// `bounds` is the screen rect of the returned range when requested (and supported).
    /// `selection` is the element's live caret/selection when requested (and supported),
    /// independent of the read range.
    struct TextContent: Encodable {
        let length: Int
        let offset: Int
        let text: String
        let truncated: Bool
        let bounds: AXNode.FrameInfo?
        let selection: Selection?
    }

    /// The current caret/selection of a text element (length 0 = caret position).
    struct Selection: Encodable {
        let offset: Int
        let length: Int
    }

    /// Default character ceiling for a single `readText` call.
    static let textReadCap = 20000

    /// Read text from the first element matching the filters, paging via offset/length.
    /// Reads `AXStringForRange` so it returns content that lives behind parameterized
    /// attributes (e.g. SwiftUI static text) where `AXValue` is empty. When `bounds`
    /// is true, also returns the screen rect of the returned range (AXBoundsForRange)
    /// for feeding peek_click/peek_drag — pair it with a small explicit offset/length.
    ///
    /// When `substring` is given, locate its first occurrence at or after `offset`
    /// (case-sensitive) and return that match's range instead of a positional read —
    /// `length` is ignored. Advance `offset` past a match to page through occurrences.
    static func readText(
        pid: pid_t,
        windowID: CGWindowID,
        filter: ElementFilter,
        offset: Int,
        length: Int?,
        bounds: Bool = false,
        selection: Bool = false,
        substring: String? = nil
    ) throws -> TextContent {
        let window = try resolveWindow(pid: pid, windowID: windowID)
        guard let match = try candidates(in: window, filter: filter).first else {
            throw PeekError.elementNotFound
        }
        guard let total = AXBridge.numberOfCharacters(of: match.ref) else {
            throw PeekError.noTextContent
        }
        // Selection is element state, independent of the read range.
        let sel = selection ? AXBridge.selectedRange(of: match.ref).map {
            Selection(offset: $0.offset, length: $0.length)
        } : nil
        let start = max(0, offset)

        if let substring {
            return try locate(
                substring, in: match, total: total, from: start, bounds: bounds, selection: sel
            )
        }

        if start >= total {
            return TextContent(length: total, offset: start, text: "", truncated: false, bounds: nil, selection: sel)
        }
        let take = min(length ?? textReadCap, total - start)
        guard let text = AXBridge.string(of: match.ref, offset: start, length: take) else {
            throw PeekError.noTextContent
        }
        let rect = bounds ? boundsInfo(of: match, offset: start, length: take) : nil
        return TextContent(
            length: total, offset: start, text: text,
            truncated: start + take < total, bounds: rect, selection: sel
        )
    }

    /// Find `needle`'s first occurrence at or after `from` and return its range.
    /// Uses NSString (UTF-16) indexing so offsets line up with AX character ranges.
    private static func locate(
        _ needle: String,
        in match: ElementMatch,
        total: Int,
        from: Int,
        bounds: Bool,
        selection: Selection?
    ) throws -> TextContent {
        guard from < total,
              let hay = AXBridge.string(of: match.ref, offset: from, length: total - from),
              let matchOffset = firstOccurrence(of: needle, in: hay, from: from)
        else {
            throw PeekError.substringNotFound(needle)
        }
        let rect = bounds ? boundsInfo(of: match, offset: matchOffset, length: (needle as NSString).length) : nil
        return TextContent(
            length: total, offset: matchOffset, text: needle,
            truncated: false, bounds: rect, selection: selection
        )
    }

    /// Absolute offset of `needle`'s first occurrence in `haystack`, where `haystack`
    /// was read starting at `base`. Uses NSString (UTF-16) indexing so the result lines
    /// up with AX character ranges — Swift's native `String` indexing would miscount any
    /// non-BMP characters (emoji, surrogate-pair CJK) and break AXBoundsForRange.
    static func firstOccurrence(of needle: String, in haystack: String, from base: Int) -> Int? {
        let range = (haystack as NSString).range(of: needle)
        guard range.location != NSNotFound else { return nil }
        return base + range.location
    }

    private static func boundsInfo(of match: ElementMatch, offset: Int, length: Int) -> AXNode.FrameInfo? {
        AXBridge.bounds(of: match.ref, offset: offset, length: length).map {
            AXNode.FrameInfo(match.frameCorrection?.apply($0) ?? $0)
        }
    }

    /// Find the deepest element at the given screen coordinates. Reads only the way down to it
    /// (`deepest`), so a large window doesn't take a walk over its whole tree.
    static func elementAt(
        pid: pid_t,
        windowID: CGWindowID,
        x: Int,
        y: Int
    ) throws -> AXNode? {
        let window = try resolveWindow(pid: pid, windowID: windowID)
        let walk = Walk(root: window, reader: AXReader(root: window, deadline: AXDeadline()))
        let reader = walk.reader
        try reader.loadFocus()
        let found = try deepest(
            in: (element: window, correction: TouchHost.FrameCorrection?.none), x: x, y: y,
            placement: { try reader.placement(of: $0.element, correcting: $0.correction) },
            children: { parent in
                let children = try walk.children(of: parent.element, correction: parent.correction)
                return children.elements.map { ($0, children.correction) }
            }
        )
        return try found.map {
            try reader.markingFocus(reader.node(of: $0.element, correcting: $0.correction), of: $0.element)
        }
    }

    /// System-wide hit-test: returns the topmost AXNode at a screen point across any app or
    /// layer, and the pid owning it. Used by `peek_move` to identify what the cursor is hovering, including elements
    /// in apps not addressable by window (Dock, menu bar, status items). Returns nil if no
    /// element is reported under the point — common over empty desktop / wallpaper — and an
    /// "unknown" node if there is one but it doesn't answer.
    ///
    /// The returned node has `value` stripped: hover-target identification needs role/title/
    /// description/frame, not the full text content of a hovered TextArea (which can be
    /// kilobytes of unrelated text).
    static func elementAtScreenPoint(x: CGFloat, y: CGFloat) throws -> (node: AXNode, pid: pid_t?)? {
        try PermissionManager.requireAccessibility()
        guard let element = try? AXBridge.elementAtSystemWide(x: x, y: y) else { return nil }
        let node = (try? AXBridge.nodeFromElement(element, patience: 0)) ?? AXBridge.unansweredNode
        let stripped = AXNode(
            role: node.role,
            title: node.title,
            value: nil,
            description: node.description,
            enabled: node.enabled,
            frame: node.frame,
            children: []
        )
        return (stripped, AXBridge.pid(of: element))
    }

    /// DFS for elements matching `filter`, stopping after `limit` matches.
    /// Throws `timeout` past `deadline`. With `afterFirst`, the search for more matches stops
    /// that many seconds after the first, and running out of time returns what it found:
    /// looking for others must not lose the one the caller is after. Matches come in tree
    /// order; `frontSheetFirst` puts those on a sheet before those in the window or sheet under it.
    static func findAll(
        in element: AXUIElement,
        filter: ElementFilter,
        limit: Int? = nil,
        deadline: AXDeadline = AXDeadline(),
        afterFirst: TimeInterval? = nil,
        frontSheetFirst: Bool = false
    ) throws -> [ElementMatch] {
        try findAll(
            in: element, filter: filter, limit: limit,
            reader: AXReader(root: element, deadline: deadline), afterFirst: afterFirst,
            frontSheetFirst: frontSheetFirst
        )
    }

    /// Most matches `candidates` looks at.
    private static let candidateLimit = 20

    /// Longest `candidates` goes on looking after the first match, in seconds.
    private static let candidateSearchTime: TimeInterval = 0.5

    /// The elements a command acting on "the" match chooses from (`action`, `text`, a run's
    /// steps): up to `candidateLimit` matches, those on a sheet before those under it, except
    /// that the first exact one (`ElementFilter.isExact`) comes first. The search goes on for at most
    /// `candidateSearchTime` after the first match.
    static func candidates(
        in element: AXUIElement,
        filter: ElementFilter,
        deadline: AXDeadline = AXDeadline()
    ) throws -> [ElementMatch] {
        var matches = try findAll(
            in: element, filter: filter, limit: candidateLimit, deadline: deadline,
            afterFirst: candidateSearchTime, frontSheetFirst: true
        )
        if let exact = matches.firstIndex(where: { filter.isExact($0.node) }) {
            matches.insert(matches.remove(at: exact), at: 0)
        }
        return matches
    }

    private static func findAll(
        in element: AXUIElement,
        filter: ElementFilter,
        limit: Int?,
        reader: AXReader,
        afterFirst: TimeInterval? = nil,
        frontSheetFirst: Bool = false
    ) throws -> [ElementMatch] {
        var results: [ElementMatch] = []
        var walk = Walk(root: element, reader: reader)
        walk.afterFirst = afterFirst
        do {
            try searchAll(
                in: element,
                correction: nil,
                filter: filter,
                limit: limit,
                depth: 0,
                frontSheetFirst: frontSheetFirst,
                walk: &walk,
                results: &results
            )
        } catch PeekError.timeout where afterFirst != nil && !results.isEmpty {
            return results
        }
        return results
    }

    // MARK: - Private Search

    /// `frontSheetFirst` is set only for elements that can have sheets attached, the root and
    /// its sheets, so no other element's children are asked whether they are one.
    private static func searchAll(
        in element: AXUIElement,
        correction: TouchHost.FrameCorrection?,
        filter: ElementFilter,
        limit: Int?,
        depth: Int,
        frontSheetFirst: Bool,
        walk: inout Walk,
        results: inout [ElementMatch]
    ) throws {
        guard depth < maxDepth else { return }
        if let limit, results.count >= limit { return }

        if try walk.reader.matches(element, filter) {
            let node = try walk.reader.node(of: element, correcting: correction)
            results.append(ElementMatch(ref: element, node: node, frameCorrection: correction))
            if let limit, results.count >= limit { return }
            if results.count == 1, let afterFirst = walk.afterFirst { walk.reader.shortenDeadline(to: afterFirst) }
        }

        let children = try walk.children(of: element, correction: correction)
        let reader = walk.reader
        let (sheets, content) = frontSheetFirst
            ? try splitSheets(children.elements) { try reader.matches($0, ElementFilter(role: "Sheet")) }
            : ([], children.elements)
        for (index, child) in (sheets + content).enumerated() where walk.enter(child) {
            try searchAll(
                in: child, correction: children.correction, filter: filter, limit: limit,
                depth: depth + 1, frontSheetFirst: index < sheets.count, walk: &walk, results: &results
            )
            if let limit, results.count >= limit { return }
        }
    }

    // MARK: - Walk

    /// State for one depth-first walk, shared by tree building and search.
    private struct Walk {
        /// Elements already reached. Device Hub lists its iOS content group under two
        /// parents; without this, everything inside it would be reported twice.
        private var visited: Set<AXUIElement>
        /// Only touch hosts can hold Device Hub's iOS content, so other apps skip the
        /// subrole read per element.
        private let detectsIOSContent: Bool
        let reader: AXReader
        /// See `findAll`.
        var afterFirst: TimeInterval?

        init(root: AXUIElement, reader: AXReader) {
            self.visited = [root]
            self.reader = reader
            self.detectsIOSContent = TouchHost.owns(pid: reader.target)
        }

        /// Mark `element` reached on the way down; false if the walk reached it before.
        /// Marking on entry (not when listing siblings) keeps a shared subtree under the
        /// first parent the walk descends into, rather than leaving that parent empty.
        mutating func enter(_ element: AXUIElement) -> Bool {
            visited.insert(element).inserted
        }

        /// The children of `element`, and the frame correction for their subtrees: a new one
        /// below Device Hub's iOS content group, else `correction`.
        func children(
            of element: AXUIElement,
            correction: TouchHost.FrameCorrection?
        ) throws -> (elements: [AXUIElement], correction: TouchHost.FrameCorrection?) {
            let children = try reader.children(of: element)
            guard !children.isEmpty,
                  detectsIOSContent,
                  let iOSContent = try TouchHost.FrameCorrection.detect(
                      contentGroup: element,
                      children: children,
                      deadline: reader.deadline
                  )
            else { return (children, correction) }
            return (children, iOSContent)
        }
    }

    // MARK: - Sheets

    /// An element's children as its sheets, front one first, and the rest. Sheets draw over
    /// their parent's content but come after it among its children, the last attached last.
    static func splitSheets<Element>(
        _ children: [Element],
        isSheet: (Element) throws -> Bool
    ) rethrows -> (sheets: [Element], content: [Element]) {
        var sheets: [Element] = []
        var content: [Element] = []
        for child in children {
            if try isSheet(child) { sheets.append(child) } else { content.append(child) }
        }
        return (sheets.reversed(), content)
    }

    // MARK: - Hit Testing

    /// What a hit-test reads of the elements it passes.
    struct Placement {
        let role: String
        let frame: AXNode.FrameInfo?

        func contains(x: Int, y: Int) -> Bool {
            guard let f = frame else { return false }
            return x >= f.x && x < f.x + f.width && y >= f.y && y < f.y + f.height
        }
    }

    /// Find the deepest element containing the given point, going down from `root` into the
    /// first child that contains it, sheets before the content they cover. Children are asked
    /// for only below elements that contain the point. Only the root and its sheets can have
    /// sheets attached, so elsewhere the children after the one entered aren't read.
    static func deepest<Element>(
        in root: Element,
        x: Int,
        y: Int,
        placement: (Element) throws -> Placement,
        children: (Element) throws -> [Element]
    ) rethrows -> Element? {
        guard try placement(root).contains(x: x, y: y) else { return nil }
        var current = root
        var canHaveSheets = true
        for _ in 0..<maxDepth {
            var next: (element: Element, isSheet: Bool)?
            for child in try children(current) {
                let place = try placement(child)
                guard place.contains(x: x, y: y) else { continue }
                let isSheet = canHaveSheets && place.role == "Sheet"
                // The last sheet is the front one; other content counts only if it's first.
                if isSheet || next == nil { next = (child, isSheet) }
                if !canHaveSheets { break }
            }
            guard let next else { break }
            current = next.element
            canHaveSheets = next.isSheet
        }
        return current
    }
}
