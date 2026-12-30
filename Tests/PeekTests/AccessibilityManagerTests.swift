import Foundation
@testable import peek
import Testing

@Suite("AccessibilityManager Tests")
struct AccessibilityManagerTests {
    // MARK: - Test Helpers

    /// Recursively search an AXNode tree for nodes matching the given filters.
    /// Uses ElementFilter.matches, the same rules as the live AX search.
    private func searchNodes(
        _ node: AXNode,
        role: String?,
        title: String?,
        value: String?,
        description: String?,
        results: inout [AXNode]
    ) {
        if ElementFilter(role: role, title: title, value: value, description: description).matches(node) {
            results.append(node.withoutChildren)
        }
        for child in node.children {
            searchNodes(child, role: role, title: title, value: value, description: description, results: &results)
        }
    }

    // MARK: - Test Data

    let simpleTree = AXNode(
        role: "Window",
        title: "Main",
        value: nil,
        description: nil,
        enabled: true,
        frame: AXNode.FrameInfo(x: 0, y: 0, width: 800, height: 600),
        children: [
            AXNode(
                role: "Button",
                title: "OK",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 100, y: 100, width: 80, height: 30),
                children: []
            ),
            AXNode(
                role: "Button",
                title: "Cancel",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 200, y: 100, width: 80, height: 30),
                children: []
            ),
            AXNode(
                role: "TextField",
                title: "Input",
                value: "Hello",
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 100, y: 50, width: 200, height: 25),
                children: []
            )
        ]
    )

    let nestedTree = AXNode(
        role: "Window",
        title: "App",
        value: nil,
        description: nil,
        enabled: true,
        frame: AXNode.FrameInfo(x: 0, y: 0, width: 1000, height: 800),
        children: [
            AXNode(
                role: "Group",
                title: "Toolbar",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 0, y: 0, width: 1000, height: 50),
                children: [
                    AXNode(
                        role: "Button",
                        title: "New",
                        value: nil,
                        description: "Create new",
                        enabled: true,
                        frame: AXNode.FrameInfo(x: 10, y: 10, width: 40, height: 30),
                        children: []
                    ),
                    AXNode(
                        role: "Button",
                        title: "Open",
                        value: nil,
                        description: "Open file",
                        enabled: true,
                        frame: AXNode.FrameInfo(x: 60, y: 10, width: 40, height: 30),
                        children: []
                    )
                ]
            ),
            AXNode(
                role: "Group",
                title: "Content",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 0, y: 50, width: 1000, height: 750),
                children: [
                    AXNode(
                        role: "TextField",
                        title: nil,
                        value: "Document text",
                        description: nil,
                        enabled: true,
                        frame: AXNode.FrameInfo(x: 20, y: 70, width: 960, height: 700),
                        children: []
                    )
                ]
            )
        ]
    )

    let overlappingTree = AXNode(
        role: "Window",
        title: "Overlay",
        value: nil,
        description: nil,
        enabled: true,
        frame: AXNode.FrameInfo(x: 0, y: 0, width: 500, height: 500),
        children: [
            AXNode(
                role: "Group",
                title: "Background",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 0, y: 0, width: 500, height: 500),
                children: [
                    AXNode(
                        role: "Button",
                        title: "Nested",
                        value: nil,
                        description: nil,
                        enabled: true,
                        frame: AXNode.FrameInfo(x: 100, y: 100, width: 100, height: 50),
                        children: []
                    )
                ]
            )
        ]
    )

    // MARK: - ElementFilter.matches() Tests

    @Test
    func matchesByRole() {
        var results: [AXNode] = []
        searchNodes(simpleTree, role: "Button", title: nil, value: nil, description: nil, results: &results)
        #expect(results.count == 2)
        #expect(results.contains { $0.title == "OK" })
        #expect(results.contains { $0.title == "Cancel" })
    }

    @Test
    func matchesByTitle() {
        var results: [AXNode] = []
        searchNodes(simpleTree, role: nil, title: "OK", value: nil, description: nil, results: &results)
        #expect(results.count == 1)
        #expect(results[0].title == "OK")
        #expect(results[0].role == "Button")
    }

    @Test
    func matchesByValue() {
        var results: [AXNode] = []
        searchNodes(simpleTree, role: nil, title: nil, value: "Hello", description: nil, results: &results)
        #expect(results.count == 1)
        #expect(results[0].role == "TextField")
        #expect(results[0].value == "Hello")
    }

    @Test
    func matchesByDescription() {
        var results: [AXNode] = []
        searchNodes(nestedTree, role: nil, title: nil, value: nil, description: "Create", results: &results)
        #expect(results.count == 1)
        #expect(results[0].title == "New")
        #expect(results[0].description == "Create new")
    }

    @Test
    func matchesMultipleFilters() {
        var results: [AXNode] = []
        searchNodes(nestedTree, role: "Button", title: "New", value: nil, description: "Create", results: &results)
        #expect(results.count == 1)
        #expect(results[0].title == "New")
    }

    @Test
    func matchesNoResults() {
        var results: [AXNode] = []
        searchNodes(simpleTree, role: "MenuItem", title: nil, value: nil, description: nil, results: &results)
        #expect(results.isEmpty)
    }

    @Test
    func matchesNilFilters() {
        var results: [AXNode] = []
        searchNodes(simpleTree, role: nil, title: nil, value: nil, description: nil, results: &results)
        // Should match: Window, 2 Buttons, 1 TextField = 4 nodes
        #expect(results.count == 4)
    }

    @Test
    func matchesNested() {
        var results: [AXNode] = []
        searchNodes(nestedTree, role: "Button", title: nil, value: nil, description: nil, results: &results)
        #expect(results.count == 2)
        #expect(results.contains { $0.title == "New" })
        #expect(results.contains { $0.title == "Open" })
    }

    @Test
    func matchesResultsNoChildren() {
        var results: [AXNode] = []
        searchNodes(nestedTree, role: "Group", title: nil, value: nil, description: nil, results: &results)
        for result in results {
            #expect(result.children.isEmpty, "Search results should have no children")
        }
    }

    @Test
    func matchesCaseInsensitive() {
        var results: [AXNode] = []
        searchNodes(simpleTree, role: nil, title: "ok", value: nil, description: nil, results: &results)
        #expect(results.count == 1)
        #expect(results[0].title == "OK")
    }

    @Test
    func matchesPartialMatch() {
        var results: [AXNode] = []
        searchNodes(simpleTree, role: nil, title: "Can", value: nil, description: nil, results: &results)
        #expect(results.count == 1)
        #expect(results[0].title == "Cancel")
    }

    @Test
    func matchesAccumulates() {
        var results: [AXNode] = [
            AXNode(role: "Existing", title: nil, value: nil, description: nil, enabled: true, frame: nil, children: [])
        ]
        searchNodes(simpleTree, role: "Button", title: nil, value: nil, description: nil, results: &results)
        #expect(results.count == 3) // 1 existing + 2 buttons
        #expect(results[0].role == "Existing")
    }

    // MARK: - deepest() Tests

    /// Hit-test a tree of nodes. `onRead` hears of each node whose placement is read.
    private func deepestNode(in root: AXNode, x: Int, y: Int, onRead: (AXNode) -> Void = { _ in }) -> AXNode? {
        AccessibilityManager.deepest(
            in: root, x: x, y: y,
            placement: {
                onRead($0)
                return AccessibilityManager.Placement(role: $0.role, frame: $0.frame)
            },
            children: { $0.children }
        )?.withoutChildren
    }

    /// A large window timed out when a hit-test read all of it to look up one point.
    @Test
    func hitTestReadsOnlyTheWayDown() {
        func node(_ title: String, x: Int, width: Int, _ children: [AXNode] = []) -> AXNode {
            AXNode(
                role: "Group", title: title, value: nil, description: nil, enabled: true,
                frame: AXNode.FrameInfo(x: x, y: 0, width: width, height: 100), children: children
            )
        }
        let left = node("left", x: 0, width: 100, [node("in left", x: 0, width: 100)])
        let right = node("right", x: 100, width: 100, [
            node("hit", x: 100, width: 50), node("after hit", x: 150, width: 50)
        ])
        let root = node("root", x: 0, width: 200, [left, right])
        var read: [String?] = []
        #expect(deepestNode(in: root, x: 120, y: 50) { read.append($0.title) }?.title == "hit")
        #expect(read == ["root", "left", "right", "hit"])
    }

    @Test
    func deepestNodeInWindow() {
        let result = deepestNode(in: simpleTree, x: 10, y: 10)
        #expect(result != nil)
        #expect(result?.role == "Window")
    }

    @Test
    func deepestNodeInButton() {
        // Point inside OK button (100, 100, 80x30)
        let result = deepestNode(in: simpleTree, x: 120, y: 110)
        #expect(result != nil)
        #expect(result?.title == "OK")
        #expect(result?.role == "Button")
    }

    @Test
    func deepestNodeInTextField() {
        // Point inside TextField (100, 50, 200x25)
        let result = deepestNode(in: simpleTree, x: 150, y: 60)
        #expect(result != nil)
        #expect(result?.role == "TextField")
        #expect(result?.title == "Input")
    }

    /// macOS 27: P4 is showing, so the app's own bar has it alone; MenuBarAgent has them all,
    /// the hidden ones at one shared position.
    @Test
    func hiddenStatusItemsAreAddedToTheAppsOwn() {
        let places = ["own P4": 1080, "P1": 965, "P2": 965, "P4": 1080]
        func merge(own: [String], hosted: [String]) -> [String] {
            AccessibilityManager.mergeStatusItems(own: own, hosted: hosted) { item in
                places[item].map { AXNode.FrameInfo(x: $0, y: 4, width: 26, height: 24) }
            }
        }
        #expect(merge(own: ["own P4"], hosted: ["P2", "P1", "P4"]) == ["own P4", "P2", "P1"])
        #expect(merge(own: ["own P4"], hosted: []) == ["own P4"])
        #expect(merge(own: ["own P4"], hosted: ["no frame"]) == ["own P4", "no frame"])
    }

    @Test
    func sheetsComeBeforeTheContentTheyCoverFrontOneFirst() {
        let split = AccessibilityManager.splitSheets(["button", "sheet 1", "list", "sheet 2"]) { $0.hasPrefix("sheet") }
        #expect(split.sheets == ["sheet 2", "sheet 1"])
        #expect(split.content == ["button", "list"])
    }

    /// A sheet draws over the window's content but comes after it among the window's
    /// children: on Ark, a hit-test on an alert's button found the content underneath.
    @Test
    func deepestNodePrefersASheetOverTheContentUnderIt() {
        func node(_ role: String, _ title: String?, _ x: Int, _ y: Int, _ w: Int, _ h: Int, _ children: [AXNode] = [])
            -> AXNode {
            AXNode(
                role: role, title: title, value: nil, description: nil, enabled: true,
                frame: AXNode.FrameInfo(x: x, y: y, width: w, height: h), children: children
            )
        }
        let alert = node("Sheet", "alert", 300, 300, 200, 100, [node("Button", "Remove", 400, 360, 80, 30)])
        let sheet = node("Sheet", nil, 200, 200, 400, 300, [node("Button", "Remove Item…", 220, 450, 120, 30), alert])
        let window = node("Window", nil, 0, 0, 800, 600, [node("ScrollArea", nil, 0, 0, 800, 600), sheet])
        #expect(deepestNode(in: window, x: 420, y: 370)?.title == "Remove")
        #expect(deepestNode(in: window, x: 230, y: 460)?.title == "Remove Item…")
        #expect(deepestNode(in: window, x: 10, y: 10)?.role == "ScrollArea")
    }

    @Test
    func deepestNodeOutside() {
        let result = deepestNode(in: simpleTree, x: 1000, y: 1000)
        #expect(result == nil)
    }

    @Test
    func deepestNodeOnBoundary() {
        // Exactly at (100, 100) - top-left corner of OK button
        let result = deepestNode(in: simpleTree, x: 100, y: 100)
        #expect(result != nil)
        #expect(result?.title == "OK")
    }

    @Test
    func deepestNodeJustOutside() {
        // Just past the right edge of OK button (100 + 80 = 180)
        let result = deepestNode(in: simpleTree, x: 180, y: 110)
        // Should hit the window, not the button
        #expect(result != nil)
        #expect(result?.role == "Window")
    }

    @Test
    func deepestNodeNested() {
        // Point inside nested button (100, 100, 100x50)
        let result = deepestNode(in: overlappingTree, x: 120, y: 120)
        #expect(result != nil)
        #expect(result?.title == "Nested")
        #expect(result?.role == "Button")
    }

    @Test
    func deepestNodeParentFallback() {
        // Point in Background group but not in nested button
        let result = deepestNode(in: overlappingTree, x: 50, y: 50)
        #expect(result != nil)
        #expect(result?.title == "Background")
        #expect(result?.role == "Group")
    }

    @Test
    func deepestNodeNoChildren() {
        let result = deepestNode(in: simpleTree, x: 120, y: 110)
        #expect(result != nil)
        #expect(result?.children.isEmpty == true)
    }

    @Test
    func deepestNodeNoFrame() {
        let treeNoFrame = AXNode(
            role: "Window",
            title: "Test",
            value: nil,
            description: nil,
            enabled: true,
            frame: nil,
            children: []
        )
        let result = deepestNode(in: treeNoFrame, x: 100, y: 100)
        #expect(result == nil)
    }

    @Test
    func deepestNodeDeeplyNested() {
        // Point in the deeply nested TextField
        let result = deepestNode(in: nestedTree, x: 100, y: 200)
        #expect(result != nil)
        #expect(result?.role == "TextField")
        #expect(result?.value == "Document text")
    }

    @Test
    func deepestNodePreference() {
        // Both Background group and Nested button contain (120, 120)
        // Should return the deeper one (Button)
        let result = deepestNode(in: overlappingTree, x: 120, y: 120)
        #expect(result?.role == "Button")
        #expect(result?.title == "Nested")
    }

    // MARK: - Edge Cases

    @Test
    func matchesEmptyTree() {
        let emptyNode = AXNode(
            role: "Window",
            title: nil,
            value: nil,
            description: nil,
            enabled: true,
            frame: nil,
            children: []
        )
        var results: [AXNode] = []
        searchNodes(emptyNode, role: nil, title: nil, value: nil, description: nil, results: &results)
        #expect(results.count == 1) // Should match the window itself
    }

    @Test
    func deepestNodeSingleNode() {
        let single = AXNode(
            role: "Button",
            title: "Solo",
            value: nil,
            description: nil,
            enabled: true,
            frame: AXNode.FrameInfo(x: 0, y: 0, width: 100, height: 50),
            children: []
        )
        let result = deepestNode(in: single, x: 50, y: 25)
        #expect(result != nil)
        #expect(result?.title == "Solo")
    }

    @Test
    func matchesRoot() {
        var results: [AXNode] = []
        searchNodes(simpleTree, role: "Window", title: "Main", value: nil, description: nil, results: &results)
        #expect(results.count == 1)
        #expect(results[0].role == "Window")
        #expect(results[0].title == "Main")
    }

    // MARK: - firstOccurrence (peek text --substring)

    @Test
    func firstOccurrenceFromZero() {
        #expect(AccessibilityManager.firstOccurrence(of: "import", in: "import AppKit\nimport X", from: 0) == 0)
        #expect(AccessibilityManager.firstOccurrence(of: "AppKit", in: "import AppKit\nimport X", from: 0) == 7)
    }

    @Test
    func firstOccurrenceAddsBaseAndPagesCursor() {
        // `from` is the read base AND the cursor: searching the slice past the first
        // match should land on the next occurrence at its absolute offset.
        let full = "import AppKit\nimport X"
        let slice = (full as NSString).substring(from: 1) // simulate AX read from offset 1
        #expect(AccessibilityManager.firstOccurrence(of: "import", in: slice, from: 1) == 14)
    }

    @Test
    func firstOccurrenceNotFound() {
        #expect(AccessibilityManager.firstOccurrence(of: "zzz", in: "hello world", from: 0) == nil)
    }

    @Test
    func firstOccurrenceUsesUTF16Offsets() {
        // 😀 is one Character but two UTF-16 units. AX character ranges are UTF-16, so
        // "ab" must be located at offset 2, not 1. This locks in NSString indexing —
        // switching to Swift String indexing would return 1 and break AXBoundsForRange.
        #expect(AccessibilityManager.firstOccurrence(of: "ab", in: "😀ab", from: 0) == 2)
        #expect(AccessibilityManager.firstOccurrence(of: "😀", in: "x😀y", from: 0) == 1)
    }
}
