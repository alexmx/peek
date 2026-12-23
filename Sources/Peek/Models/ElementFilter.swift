import Foundation

/// Attribute filters for element search. `role` matches exactly (with or without the "AX"
/// prefix); `title`, `value` and `description` are case-insensitive substrings, and `title`
/// matches AXTitle OR AXDescription. Nil filters match anything.
struct ElementFilter {
    /// Stored without the "AX" prefix.
    let role: String?
    let title: String?
    let value: String?
    let description: String?
    let enabled: Bool?

    init(
        role: String? = nil,
        title: String? = nil,
        value: String? = nil,
        description: String? = nil,
        enabled: Bool? = nil
    ) {
        self.role = role.map(AXBridge.stripAXPrefix)
        self.title = title
        self.value = value
        self.description = description
        self.enabled = enabled
    }

    /// True when no role/title/value/description filter is set. `enabled` alone only
    /// narrows a search, so it doesn't count.
    var isEmpty: Bool {
        role == nil && title == nil && value == nil && description == nil
    }

    /// The matching rules. Each attribute is read through its closure only when a filter
    /// needs it, in that order, stopping at the first mismatch — so the live AX path
    /// (`AXBridge.elementMatches`) only pays for the attributes it checks. `role` must be
    /// supplied without the "AX" prefix; a missing `enabled` counts as enabled.
    func matches(
        role readRole: () throws -> String?,
        title readTitle: () throws -> String?,
        value readValue: () throws -> String?,
        description readDescription: () throws -> String?,
        enabled readEnabled: () throws -> Bool?
    ) rethrows -> Bool {
        if let role, try readRole() != role { return false }
        if let title,
           try readTitle()?.localizedCaseInsensitiveContains(title) != true,
           try readDescription()?.localizedCaseInsensitiveContains(title) != true {
            return false
        }
        if let value, try readValue()?.localizedCaseInsensitiveContains(value) != true { return false }
        if let description,
           try readDescription()?.localizedCaseInsensitiveContains(description) != true { return false }
        if let enabled, try (readEnabled() ?? true) != enabled { return false }
        return true
    }

    /// `matches`, with the first match whose every text filter equals its field (case
    /// ignored) moved to the front; the rest keep their order. Acting on one match takes the
    /// front one, so "Remove" presses a "Remove" button rather than an earlier "Remove check…".
    /// Without a text filter, or without such a match, the order is unchanged.
    func exactFirst<Match>(_ matches: [Match], node: (Match) -> AXNode) -> [Match] {
        guard title != nil || value != nil || description != nil,
              let index = matches.firstIndex(where: { isExact(node($0)) }), index > 0
        else { return matches }
        var ordered = matches
        ordered.insert(ordered.remove(at: index), at: 0)
        return ordered
    }

    private func isExact(_ node: AXNode) -> Bool {
        func equal(_ field: String?, _ query: String) -> Bool {
            field?.localizedCaseInsensitiveCompare(query) == .orderedSame
        }
        if let title, !equal(node.title, title), !equal(node.description, title) { return false }
        if let value, !equal(node.value, value) { return false }
        if let description, !equal(node.description, description) { return false }
        return true
    }

    /// Match against an already-read node snapshot.
    func matches(_ node: AXNode) -> Bool {
        matches(
            role: { node.role },
            title: { node.title },
            value: { node.value },
            description: { node.description },
            enabled: { node.enabled }
        )
    }
}
