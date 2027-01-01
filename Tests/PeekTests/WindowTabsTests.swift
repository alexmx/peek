@testable import peek
import Testing

struct WindowTabsTests {
    /// Tabs numbered from `first`, with the one titled `selected` selected.
    private func group(
        _ titles: [String], selected: String, window: String? = nil, first: Int = 0
    ) -> WindowTabs.Group<Int> {
        WindowTabs.Group(windowTitle: window ?? selected, tabs: titles.enumerated().map { index, title in
            WindowTabs.Tab(title: title, isSelected: title == selected, element: first + index)
        })
    }

    private func describe(_ match: WindowTabs.Match<Int>) -> String {
        switch match {
        case .none: "none"
        case .one(let element): "\(element)"
        case .ambiguous: "ambiguous"
        }
    }

    @Test
    func findsTheTabWithTheWindowsTitle() {
        let groups = [group(["A", "B"], selected: "A"), group(["C", "D"], selected: "C", first: 10)]
        #expect(describe(WindowTabs.match(title: "D", in: groups, otherTitles: ["B"])) == "11")
    }

    @Test
    func needsTheWholeTitle() {
        let groups = [group(["A", "Notes 2"], selected: "A")]
        #expect(describe(WindowTabs.match(title: "Notes", in: groups, otherTitles: [])) == "none")
        #expect(describe(WindowTabs.match(title: "", in: [group(["A", ""], selected: "A")], otherTitles: [])) == "none")
    }

    @Test
    func passesOverATabViewInTheContent() {
        let inside = group(["General", "B"], selected: "General", window: "A")
        #expect(describe(WindowTabs.match(title: "B", in: [inside], otherTitles: [])) == "none")
        let bar = group(["A", "B"], selected: "A", first: 10)
        #expect(describe(WindowTabs.match(title: "B", in: [inside, bar], otherTitles: [])) == "11")
    }

    @Test
    func doesNotGuessBetweenEqualTitles() {
        let twins = [group(["A", "B", "B"], selected: "A")]
        #expect(describe(WindowTabs.match(title: "B", in: twins, otherTitles: [])) == "ambiguous")
        let single = [group(["A", "B"], selected: "A")]
        #expect(describe(WindowTabs.match(title: "B", in: single, otherTitles: ["B"])) == "ambiguous")
    }
}
