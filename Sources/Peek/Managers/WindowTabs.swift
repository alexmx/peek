import CoreGraphics
import Foundation

/// Selects a window's tab, for windows that are background tabs: accessibility doesn't expose
/// those, only the tab bar of the window in front of them. Tabs carry no window ID, so the one
/// to press is found by title.
enum WindowTabs {
    struct Tab<Element> {
        let title: String
        let isSelected: Bool
        let element: Element
    }

    /// Tabs directly in a window: its tab bar, or a tab view in its content.
    struct Group<Element> {
        let windowTitle: String
        let tabs: [Tab<Element>]

        /// Accessibility describes both the same way, but only in the window's own tab bar is the
        /// selected tab the window itself.
        var isTabBar: Bool {
            tabs.contains { $0.isSelected && $0.title == windowTitle }
        }
    }

    enum Match<Element> {
        case none
        case one(Element)
        case ambiguous
    }

    /// The tab to press for an unreachable window titled `title`. `otherTitles` are those of the
    /// app's other unreachable windows: one may be on another Space, where its tab isn't seen.
    static func match<Element>(
        title: String, in groups: [Group<Element>], otherTitles: [String]
    ) -> Match<Element> {
        guard !title.isEmpty else { return .none }
        let matches = groups.filter(\.isTabBar).flatMap(\.tabs).filter { $0.title == title }
        guard let first = matches.first else { return .none }
        return matches.count == 1 && !otherTitles.contains(title) ? .one(first.element) : .ambiguous
    }

    /// How long a pressed tab's window may take to appear, in seconds.
    private static let switchLimit: TimeInterval = 1

    /// If `windowID` is a background tab, select it and wait until accessibility reaches its
    /// window. False, with nothing pressed, when it's reachable already or no tab has its title.
    /// Throws `windowNotBroughtForward` when several could be the one, or the press didn't help.
    static func select(pid: pid_t, windowID: CGWindowID) async throws -> Bool {
        // Not a quick check: a slow app's window mustn't be reported as having no tab.
        guard try AXBridge.window(pid: pid, windowID: windowID) == nil else { return false }

        let reachable = AXBridge.topLevelWindowIDs(pid: pid) ?? []
        let windows = WindowManager.windowRecords([.optionAll]).filter { $0.pid == pid }
        guard let target = windows.first(where: { $0.windowID == windowID }) else { return false }
        let others = windows.filter { $0.windowID != windowID && !reachable.contains($0.windowID) }

        switch try match(title: target.title, in: AXBridge.tabGroups(pid: pid), otherTitles: others.map(\.title)) {
        case .none:
            return false
        case .ambiguous:
            throw PeekError.windowNotBroughtForward(windowID, .sameTitle(target.title))
        case .one(let tab):
            // The reply doesn't matter: whether the window appears does.
            _ = try AXBridge.performAction("Press", on: tab)
            let deadline = AXDeadline(limit: switchLimit)
            while AXBridge.reaches(pid: pid, windowID: windowID) != true {
                if deadline.hasPassed { throw PeekError.windowNotBroughtForward(windowID, .tabPressed) }
                try await Delay.milliseconds(25)
            }
            return true
        }
    }
}
