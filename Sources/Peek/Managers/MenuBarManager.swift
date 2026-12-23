import ApplicationServices
import Foundation

enum MenuBarManager {
    private static let maxDepth = 20

    /// The top-level elements of the requested bar: the main menu bar's menus, or — when
    /// `extras` is set — the app's status items (NSStatusItem / SwiftUI MenuBarExtra).
    private static func topLevel(pid: pid_t, extras: Bool) throws -> [AXUIElement] {
        if extras { return try AccessibilityManager.statusItems(pid: pid) }
        return try AXBridge.children(of: AccessibilityManager.menuBar(pid: pid)) ?? []
    }

    static func menuBar(pid: pid_t, extras: Bool = false) throws -> MenuNode {
        let items = try topLevel(pid: pid, extras: extras)
        let reader = AXReader(target: pid)
        return try MenuNode(
            title: "", role: "MenuBar", enabled: true, shortcut: nil,
            children: items.map { try buildMenuNode(from: $0, depth: 1, extras: extras, reader: reader) }
        )
    }

    /// Return the subtree at the given path (segments separated by ">"), so callers
    /// can scope a menu read to a single submenu (e.g. "Debug" or "Edit > Find")
    /// instead of dumping the entire menu bar. Throws `menuItemNotFound` if no node
    /// along the path matches.
    static func menuSubtree(pid: pid_t, path: String, extras: Bool = false) throws -> MenuNode {
        let segments = pathSegments(path)
        guard !segments.isEmpty else { return try menuBar(pid: pid, extras: extras) }
        let items = try topLevel(pid: pid, extras: extras)
        let reader = AXReader(target: pid)
        guard let element = try findElementByPath(among: items, segments: segments, depth: 0, reader: reader) else {
            throw PeekError.menuItemNotFound(path)
        }
        return try buildMenuNode(from: element, extras: extras, reader: reader)
    }

    /// Split a menu path ("File > Open Recent") into trimmed, non-empty segments.
    static func pathSegments(_ path: String) -> [String] {
        path.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Search for menu items matching a title (case-insensitive substring).
    static func findMenuItems(pid: pid_t, title: String, extras: Bool = false) throws -> [MenuNode] {
        var results: [MenuNode] = []
        let items = try topLevel(pid: pid, extras: extras)
        let reader = AXReader(target: pid)
        for item in items {
            try searchMenuElements(
                in: item, title: title, path: [], depth: 0, extras: extras, reader: reader, results: &results
            )
        }
        guard !results.isEmpty else {
            throw PeekError.menuItemNotFound(title)
        }
        return results
    }

    /// Best display label for a menu element: AXTitle, falling back to AXDescription.
    /// Status items commonly expose their label only via description.
    private static func menuLabel(_ node: AXNode) -> String {
        // Trimmed: a status item whose label starts with an icon reports it as a leading space.
        if let title = node.title?.trimmingCharacters(in: .whitespaces), !title.isEmpty { return title }
        return node.description ?? ""
    }

    /// Roles that count as an actionable menu entry. Among status items — at any depth —
    /// so do the items themselves (pressing one opens its menu): `MenuBarItem`s, or
    /// `Button`s for the items macOS 27's MenuBarAgent hosts and its own overflow control.
    static func isMenuEntry(role: String, extras: Bool) -> Bool {
        role == "MenuItem" || isStatusItem(role: role, extras: extras)
    }

    private static func isStatusItem(role: String, extras: Bool) -> Bool {
        extras && (role == "MenuBarItem" || role == "Button")
    }

    /// Whether a menu element is a visible status item, and where. Nil for anything but a
    /// status item. When the menu bar is full, macOS hides some and gives them all the same
    /// position, where something else is, so a hidden one has no frame. `isOnTop` says whether
    /// the item is what's on screen in a rect; `visible` is nil when it can't tell.
    static func placement(
        of node: AXNode, extras: Bool, isOnTop: (CGRect) -> Bool?
    ) -> (visible: Bool?, frame: AXNode.FrameInfo?)? {
        guard isStatusItem(role: node.role, extras: extras) else { return nil }
        guard let frame = node.frame, frame.width > 0, frame.height > 0 else { return (false, nil) }
        let visible = isOnTop(CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height))
        return (visible, visible == false ? nil : frame)
    }

    static func searchMenuElements(
        in element: AXUIElement,
        title: String,
        path: [String],
        depth: Int,
        extras: Bool,
        reader: AXReader,
        results: inout [MenuNode]
    ) throws {
        guard depth < maxDepth else { return }
        let node = try reader.node(of: element)
        let label = menuLabel(node)
        let currentPath = label.isEmpty ? path : path + [label]

        if isMenuEntry(role: node.role, extras: extras), !label.isEmpty,
           label.localizedCaseInsensitiveContains(title) {
            let shortcut = try reader.menuShortcut(of: element)
            let placement = placement(of: node, extras: extras) { AXBridge.isOnTop(element, in: $0) }
            let menuNode = MenuNode(
                title: label,
                role: node.role,
                enabled: node.enabled ?? true,
                shortcut: shortcut,
                frame: placement?.frame,
                visible: placement?.visible,
                children: []
            )
            results.append(menuNode.withPath(currentPath.joined(separator: " > ")))
        }

        for child in try reader.children(of: element) {
            try searchMenuElements(
                in: child, title: title, path: currentPath, depth: depth + 1, extras: extras,
                reader: reader, results: &results
            )
        }
    }

    /// Find and press a menu item. `title` is a case-insensitive substring of the item's
    /// label, or a full path as `find` returns it ("File > Open Recent > Clear Menu") whose
    /// last segment is the item. `path` scopes the search to a submenu; both forms combine.
    /// Scoping disambiguates items that share a label across menus (Apple > Recent Items >
    /// Clear Menu vs File > Open Recent > Clear Menu). An exact label match wins over a
    /// substring match, so "Close" doesn't press "Close All" just because it comes first.
    /// With `extras`, a status item itself can be the target — pressing it opens its menu.
    /// An NSStatusItem's menu then becomes AX-visible for a follow-up call; the menu of an
    /// item hosted by macOS 27's MenuBarAgent doesn't (it is only reachable by hit-test).
    ///
    /// Activates the app first so the opened menu renders, unless it isn't responding: then
    /// this throws and leaves the focus alone. Best-effort: an activation timeout doesn't
    /// block the press, which is an AX action and works regardless.
    static func clickMenuItem(
        pid: pid_t,
        title: String,
        path: String? = nil,
        extras: Bool = false
    ) async throws -> (title: String, path: String) {
        _ = try topLevel(pid: pid, extras: extras)
        do {
            _ = try await InteractionManager.activateApp(pid: pid)
        } catch PeekError.activationFailed {
            // Proceed: the press below doesn't need the app frontmost.
        }

        // Read again: some apps rebuild their menus when activated.
        let items = try topLevel(pid: pid, extras: extras)

        var titleSegments = pathSegments(title)
        guard let leaf = titleSegments.popLast() else {
            throw PeekError.menuItemNotFound(title)
        }
        let scope = pathSegments(path ?? "") + titleSegments
        let reader = AXReader(target: pid)

        let candidates: [AXUIElement]
        if scope.isEmpty {
            candidates = items
        } else {
            guard let scopeEl = try findElementByPath(among: items, segments: scope, depth: 0, reader: reader)
            else {
                throw PeekError.menuItemNotFound(scope.joined(separator: " > "))
            }
            candidates = try reader.children(of: scopeEl)
        }

        var fallback: (element: AXUIElement, path: [String])?
        guard let target = try findClickTarget(
            among: candidates, title: leaf, path: scope, depth: 0, extras: extras, reader: reader,
            fallback: &fallback
        ) ?? fallback else {
            throw PeekError.menuItemNotFound((scope + [leaf]).joined(separator: " > "))
        }

        try AXBridge.performAction("Press", on: target.element)
        return (target.path.last ?? leaf, target.path.joined(separator: " > "))
    }

    /// How a menu label matches a click query: exact (case-insensitive) or substring.
    enum ClickMatch {
        case exact, substring
    }

    static func clickMatch(label: String, query: String) -> ClickMatch? {
        guard !label.isEmpty else { return nil }
        if label.localizedCaseInsensitiveCompare(query) == .orderedSame { return .exact }
        if label.localizedCaseInsensitiveContains(query) { return .substring }
        return nil
    }

    /// Walk the AX menu tree from `elements` along `segments` (exact, case-insensitive
    /// labels), descending through unnamed wrappers (AXMenu, the AXGroup around a status item).
    static func findElementByPath(
        among elements: [AXUIElement], segments: [String], depth: Int, reader: AXReader
    ) throws -> AXUIElement? {
        guard let head = segments.first, depth < maxDepth else { return nil }
        let rest = Array(segments.dropFirst())
        for element in elements {
            let label = try menuLabel(reader.node(of: element))
            if label.localizedCaseInsensitiveCompare(head) == .orderedSame {
                if rest.isEmpty { return element }
                if let found = try findElementByPath(
                    among: reader.children(of: element), segments: rest, depth: depth + 1, reader: reader
                ) { return found }
            }
            if label.isEmpty, let found = try findElementByPath(
                among: reader.children(of: element), segments: segments, depth: depth + 1, reader: reader
            ) { return found }
        }
        return nil
    }

    /// DFS through `elements` and their descendants for the item to press. Returns the first enabled exact label
    /// match immediately; records the first enabled substring match in `fallback`.
    static func findClickTarget(
        among elements: [AXUIElement],
        title: String,
        path: [String],
        depth: Int,
        extras: Bool,
        reader: AXReader,
        fallback: inout (element: AXUIElement, path: [String])?
    ) throws -> (element: AXUIElement, path: [String])? {
        guard depth < maxDepth else { return nil }

        for child in elements {
            let node = try reader.node(of: child)
            let label = menuLabel(node)
            let childPath = label.isEmpty ? path : path + [label]

            if isMenuEntry(role: node.role, extras: extras), node.enabled != false,
               let match = clickMatch(label: label, query: title) {
                switch match {
                case .exact:
                    return (child, childPath)
                case .substring:
                    if fallback == nil { fallback = (child, childPath) }
                }
            }

            if let found = try findClickTarget(
                among: reader.children(of: child), title: title, path: childPath, depth: depth + 1,
                extras: extras, reader: reader, fallback: &fallback
            ) {
                return found
            }
        }

        return nil
    }

    static func buildMenuNode(
        from element: AXUIElement, depth: Int = 0, extras: Bool = false, reader: AXReader
    ) throws -> MenuNode {
        guard depth < maxDepth else {
            return MenuNode(title: "", role: "unknown", enabled: false, shortcut: nil, children: [])
        }

        let node = try reader.node(of: element)
        let shortcut = try reader.menuShortcut(of: element)

        let childNodes = try reader.children(of: element).map {
            try buildMenuNode(from: $0, depth: depth + 1, extras: extras, reader: reader)
        }

        let placement = placement(of: node, extras: extras) { AXBridge.isOnTop(element, in: $0) }
        return MenuNode(
            title: menuLabel(node),
            role: node.role,
            enabled: node.enabled ?? true,
            shortcut: shortcut,
            frame: placement?.frame,
            visible: placement?.visible,
            children: childNodes
        )
    }
}
