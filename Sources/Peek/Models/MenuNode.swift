import Foundation

struct MenuNode: Encodable {
    let title: String
    let role: String
    let enabled: Bool
    let shortcut: String?
    let path: String?
    let children: [MenuNode]

    init(title: String, role: String, enabled: Bool, shortcut: String?, path: String? = nil, children: [MenuNode]) {
        self.title = title
        self.role = role
        self.enabled = enabled
        self.shortcut = shortcut
        self.path = path
        self.children = children
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !title.isEmpty {
            try container.encode(title, forKey: .title)
        }
        try container.encode(role, forKey: .role)
        if !enabled {
            try container.encode(false, forKey: .enabled)
        }
        try container.encodeIfPresent(shortcut, forKey: .shortcut)
        try container.encodeIfPresent(path, forKey: .path)
        if !children.isEmpty {
            try container.encode(children, forKey: .children)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case title, role, enabled, shortcut, path, children
    }

    /// Copy without children and with a menu path, for flat search results.
    func withPath(_ path: String) -> MenuNode {
        MenuNode(title: title, role: role, enabled: enabled, shortcut: shortcut, path: path, children: [])
    }

    /// Return a copy pruned to the given depth (root = 0). Children beyond the limit
    /// are dropped entirely.
    func pruned(toDepth limit: Int, current: Int = 0) -> MenuNode {
        let nextChildren = current >= limit
            ? []
            : children.map { $0.pruned(toDepth: limit, current: current + 1) }
        return MenuNode(
            title: title,
            role: role,
            enabled: enabled,
            shortcut: shortcut,
            path: path,
            children: nextChildren
        )
    }
}

// MARK: - Text Rendering

extension MenuNode {
    /// The indented text listing of this node's descendants (the node itself is the
    /// container — a menu bar or a scoped submenu — and isn't listed).
    func textLines() -> [String] {
        children.flatMap { $0.lines(depth: 0) }
    }

    private func lines(depth: Int) -> [String] {
        let indent = String(repeating: "  ", count: depth)

        guard !title.isEmpty else {
            if role == "MenuItem" { return ["\(indent)---"] }
            // An untitled container (an AXMenu, the AXGroup around a status item, a status
            // item with no label) adds no line of its own; its children take its place.
            return children.flatMap { $0.lines(depth: depth) }
        }

        var line = "\(indent)\(title)"
        if !enabled { line += "  (disabled)" }
        if let shortcut { line += "  \(shortcut)" }
        if !children.isEmpty, role != "MenuBarItem" { line += "  >" }
        return [line] + children.flatMap { $0.lines(depth: depth + 1) }
    }
}
