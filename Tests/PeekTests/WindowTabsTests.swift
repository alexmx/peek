import ApplicationServices
@testable import peek
import Testing

@Suite("WindowTabs Tests")
struct WindowTabsTests {
    /// A stand-in element, equal only to one made with the same number.
    private func element(_ number: pid_t) -> AXUIElement {
        AXUIElementCreateApplication(number)
    }

    /// Tabs whose elements are numbered from `first`, the one at index `selected` selected, in a
    /// window with that tab's title.
    private func group(_ titles: [String], selected: Int = 0, first: pid_t = 1) -> WindowTabs.Group {
        WindowTabs.Group(windowTitle: titles[selected], tabs: titles.enumerated().map { index, title in
            AccessibilityManager.ElementMatch(
                ref: element(first + pid_t(index)),
                node: AXNode(
                    role: "RadioButton", title: title, value: index == selected ? "1" : "0", description: nil,
                    enabled: nil, frame: nil, children: []
                ),
                frameCorrection: nil
            )
        })
    }

    /// What `match` finds for "B": the element's number, "none" or "ambiguous".
    private func matchB(
        in groups: [WindowTabs.Group], reachable: [String] = ["A"], others: [String] = [], isComplete: Bool = true
    ) throws -> String {
        let snapshot = WindowTabs.Snapshot(
            groups: groups, reachableTitles: reachable, otherTitles: others, isComplete: isComplete
        )
        switch try WindowTabs.match(title: "B", in: snapshot) {
        case .none: return "none"
        case .ambiguous: return "ambiguous"
        case .one(let found): return (1...20).first { CFEqual(found, element($0)) }.map { "\($0)" } ?? "unknown"
        }
    }

    @Test
    func findsTheTabWithTheWindowsTitle() throws {
        let groups = [group(["A", "C"]), group(["D", "B"], first: 11)]
        #expect(try matchB(in: groups, reachable: ["A", "D"], others: ["C"]) == "12")
    }

    @Test
    func needsTheWholeTitle() throws {
        #expect(try matchB(in: [group(["A", "B 2"])], others: ["B 2"]) == "none")
    }

    @Test
    func anUntitledWindowMatchesNoTab() throws {
        let snapshot = WindowTabs.Snapshot(
            groups: [group(["A", ""])], reachableTitles: ["A"], otherTitles: [], isComplete: true
        )
        guard case .none = try WindowTabs.match(title: "", in: snapshot) else {
            Issue.record("matched a tab without a title")
            return
        }
    }

    @Test
    func passesOverATabViewInAWindowTitledLikeItsSelectedTab() throws {
        let settings = group(["General", "B", "Advanced"])
        #expect(try matchB(in: [settings], reachable: ["General"]) == "none")
        #expect(try matchB(in: [settings, group(["A", "B"], first: 11)], reachable: ["General", "A"]) == "12")
    }

    @Test
    func passesOverATabViewInAWindowWithItsOwnTitle() throws {
        let inside = WindowTabs.Group(windowTitle: "A", tabs: group(["C", "B"]).tabs)
        #expect(try matchB(in: [inside], others: ["C"]) == "none")
    }

    @Test
    func doesNotGuessBetweenEqualTitles() throws {
        #expect(try matchB(in: [group(["A", "B", "B"])], others: ["B"]) == "ambiguous")
        #expect(try matchB(in: [group(["A", "B"])], others: ["B"]) == "ambiguous")
    }

    @Test
    func neverPicksTheSelectedTab() throws {
        #expect(try matchB(in: [group(["B", "A"])], reachable: ["B"], others: ["A"]) == "ambiguous")
    }

    @Test
    func neverPicksATabWhenSomethingDidNotAnswer() {
        #expect {
            try matchB(in: [group(["A", "B"])], isComplete: false)
        } throws: { error in
            if case PeekError.elementNotResponding = error { true } else { false }
        }
    }
}
