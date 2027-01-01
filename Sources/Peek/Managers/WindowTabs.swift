import ApplicationServices
import CoreGraphics
import Foundation

/// Selects a window's tab, for windows that are background tabs: accessibility doesn't expose
/// those, only the tab bar of the window in front of them. Tabs carry no window ID, so the one
/// to press is found by title.
enum WindowTabs {
    /// Tabs directly in a window: its tab bar, or a tab view in its content. Accessibility
    /// describes both the same way.
    struct Group {
        let windowTitle: String?
        let tabs: [AccessibilityManager.ElementMatch]

        /// Whether this is the window's tab bar: the selected tab is the window itself, and every
        /// tab is one of the app's windows, titled `windowTitles`. The first alone isn't enough, as
        /// a settings window often takes the title of the tab selected in it.
        func isTabBar(windowTitles: Set<String>) -> Bool {
            tabs.contains { $0.isSelectedTab && $0.node.title == windowTitle }
                && tabs.allSatisfy { $0.node.title.map(windowTitles.contains) ?? false }
        }
    }

    /// An app's tabs and windows, as far as they could be read.
    struct Snapshot {
        var groups: [Group]
        /// Titles of the windows accessibility reaches, and of the others except the target. One
        /// of those may be on another Space, where its tab isn't seen.
        var reachableTitles: [String]
        var otherTitles: [String]
        /// False when something didn't answer, so a tab or window may be missing.
        var isComplete: Bool
    }

    enum Match {
        case none
        case one(AXUIElement)
        case ambiguous
    }

    /// The tab to press for an unreachable window titled `title`. Throws `elementNotResponding`
    /// when the snapshot isn't complete: what's missing may be the tab, or another like it.
    static func match(title: String, in snapshot: Snapshot) throws -> Match {
        guard snapshot.isComplete else { throw PeekError.elementNotResponding }
        guard !title.isEmpty else { return .none }

        let windowTitles = Set(snapshot.reachableTitles + snapshot.otherTitles + [title])
        let matches = snapshot.groups
            .filter { $0.isTabBar(windowTitles: windowTitles) }
            .flatMap(\.tabs)
            .filter { $0.node.title == title }
        guard let first = matches.first else { return .none }

        // A selected tab's window is in front and reachable, so it's another with the same title.
        let isOnlyOne = matches.count == 1 && !first.isSelectedTab && !snapshot.otherTitles.contains(title)
        return isOnlyOne ? .one(first.ref) : .ambiguous
    }

    /// How long a pressed tab's window may take to appear, in seconds, before it's looked up
    /// with the patience any read has.
    private static let switchLimit: TimeInterval = 1

    /// If `windowID` is a background tab, select it and wait until accessibility reaches its
    /// window. Presses nothing when it's reachable already or no tab matches it. Throws
    /// `windowNotBroughtForward` when several could be the one, or the press didn't help.
    static func select(pid: pid_t, windowID: CGWindowID) async throws {
        guard try AXBridge.window(pid: pid, windowID: windowID) == nil else { return }

        let windows = WindowManager.windowRecords([.optionAll]).filter { $0.pid == pid }
        guard let target = windows.first(where: { $0.windowID == windowID }) else { return }

        switch try match(title: target.title, in: snapshot(pid: pid, windows: windows, target: windowID)) {
        case .none:
            return
        case .ambiguous:
            throw PeekError.windowNotBroughtForward(windowID, .sameTitle(target.title))
        case .one(let tab):
            AXBridge.press(tab)
            let deadline = AXDeadline(limit: switchLimit)
            while !deadline.hasPassed {
                if AXBridge.reaches(pid: pid, windowID: windowID) == true { return }
                try await Delay.milliseconds(25)
            }
            guard try AXBridge.window(pid: pid, windowID: windowID) != nil else {
                throw PeekError.windowNotBroughtForward(windowID, .tabPressed)
            }
        }
    }

    private static func snapshot(pid: pid_t, windows: [WindowRecord], target: CGWindowID) throws -> Snapshot {
        let reader = AXReader(target: pid)
        let elements = try AXBridge.windows(pid: pid)
        let groups = try elements.flatMap { window in
            let windowTitle = try reader.node(of: window).title
            return try reader.children(of: window)
                .filter { try reader.placement(of: $0).role == "TabGroup" }
                .map { try Group(windowTitle: windowTitle, tabs: tabs(in: $0, reader: reader)) }
        }
        let ids = elements.map(AXBridge.cgWindowID(of:))
        let others = windows.filter { $0.windowID != target }
        return Snapshot(
            groups: groups,
            reachableTitles: others.filter { ids.contains($0.windowID) }.map(\.title),
            otherTitles: others.filter { !ids.contains($0.windowID) }.map(\.title),
            isComplete: !reader.skippedAny && !ids.contains(nil)
        )
    }

    private static func tabs(in group: AXUIElement, reader: AXReader) throws -> [AccessibilityManager.ElementMatch] {
        try reader.children(of: group)
            .map { try AccessibilityManager.ElementMatch(ref: $0, node: reader.node(of: $0), frameCorrection: nil) }
            .filter { $0.node.role == "RadioButton" }
    }
}

private extension AccessibilityManager.ElementMatch {
    var isSelectedTab: Bool {
        node.value == "1"
    }
}
