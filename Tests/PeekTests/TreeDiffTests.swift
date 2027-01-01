import Foundation
@testable import peek
import Testing

@Suite("TreeDiff Tests")
struct TreeDiffTests {
    // MARK: - Test Data

    let singleNode = AXNode(
        role: "Button",
        title: "Click",
        value: nil,
        description: nil,
        enabled: true,
        frame: AXNode.FrameInfo(x: 10, y: 20, width: 100, height: 50),
        children: []
    )

    let treeWithChildren = AXNode(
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
                value: "text",
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 100, y: 50, width: 200, height: 25),
                children: []
            )
        ]
    )

    let deeplyNestedTree = AXNode(
        role: "Window",
        title: "App",
        value: nil,
        description: nil,
        enabled: true,
        frame: AXNode.FrameInfo(x: 0, y: 0, width: 1000, height: 800),
        children: [
            AXNode(
                role: "Group",
                title: "Level1",
                value: nil,
                description: nil,
                enabled: true,
                frame: nil,
                children: [
                    AXNode(
                        role: "Group",
                        title: "Level2",
                        value: nil,
                        description: nil,
                        enabled: true,
                        frame: nil,
                        children: [
                            AXNode(
                                role: "Group",
                                title: "Level3",
                                value: nil,
                                description: nil,
                                enabled: true,
                                frame: nil,
                                children: [
                                    AXNode(
                                        role: "Button",
                                        title: "Deep",
                                        value: nil,
                                        description: nil,
                                        enabled: true,
                                        frame: nil,
                                        children: []
                                    )
                                ]
                            )
                        ]
                    )
                ]
            )
        ]
    )

    let wideTree = AXNode(
        role: "Window",
        title: "Wide",
        value: nil,
        description: nil,
        enabled: true,
        frame: nil,
        children: (1...10).map { i in
            AXNode(
                role: "Button",
                title: "Button\(i)",
                value: nil,
                description: nil,
                enabled: true,
                frame: nil,
                children: []
            )
        }
    )

    // MARK: - AXNode.flattened Tests

    @Test
    func flattenSingleNode() {
        let result = singleNode.flattened
        #expect(result.count == 1)
        #expect(result[0].title == "Click")
        #expect(result[0].role == "Button")
    }

    @Test
    func flattenWithChildren() {
        let result = treeWithChildren.flattened
        // Window + 3 children = 4 nodes
        #expect(result.count == 4)
    }

    @Test
    func flattenRootFirst() {
        let result = treeWithChildren.flattened
        #expect(result[0].role == "Window")
        #expect(result[0].title == "Main")
    }

    @Test
    func flattenIncludesAllChildren() {
        let result = treeWithChildren.flattened
        let titles = result.compactMap { $0.title }
        #expect(titles.contains("Main"))
        #expect(titles.contains("OK"))
        #expect(titles.contains("Cancel"))
        #expect(titles.contains("Input"))
    }

    @Test
    func flattenDeeplyNested() {
        let result = deeplyNestedTree.flattened
        // Window + Level1 + Level2 + Level3 + Deep button = 5 nodes
        #expect(result.count == 5)

        let titles = result.compactMap { $0.title }
        #expect(titles.contains("App"))
        #expect(titles.contains("Level1"))
        #expect(titles.contains("Level2"))
        #expect(titles.contains("Level3"))
        #expect(titles.contains("Deep"))
    }

    @Test
    func flattenWideTree() {
        let result = wideTree.flattened
        // Window + 10 buttons = 11 nodes
        #expect(result.count == 11)
    }

    @Test
    func flattenPreservesOrder() {
        let tree = AXNode(
            role: "Root",
            title: "A",
            value: nil,
            description: nil,
            enabled: true,
            frame: nil,
            children: [
                AXNode(
                    role: "Group",
                    title: "B",
                    value: nil,
                    description: nil,
                    enabled: true,
                    frame: nil,
                    children: [
                        AXNode(
                            role: "Item",
                            title: "C",
                            value: nil,
                            description: nil,
                            enabled: true,
                            frame: nil,
                            children: []
                        )
                    ]
                ),
                AXNode(
                    role: "Item",
                    title: "D",
                    value: nil,
                    description: nil,
                    enabled: true,
                    frame: nil,
                    children: []
                )
            ]
        )

        let result = tree.flattened
        let titles = result.compactMap { $0.title }

        // Depth-first order: A, B, C, D
        #expect(titles == ["A", "B", "C", "D"])
    }

    @Test
    func flattenedNodesHaveNoChildren() {
        let result = treeWithChildren.flattened
        for node in result {
            #expect(node.children.isEmpty, "Flattened nodes should have no children")
        }
    }

    @Test
    func flattenPreservesProperties() {
        let result = singleNode.flattened
        let flattened = result[0]

        #expect(flattened.role == singleNode.role)
        #expect(flattened.title == singleNode.title)
        #expect(flattened.value == singleNode.value)
        #expect(flattened.description == singleNode.description)
        #expect(flattened.enabled == singleNode.enabled)
        #expect(flattened.frame == singleNode.frame)
    }

    @Test
    func flattenNilProperties() {
        let nodeWithNils = AXNode(
            role: "Button",
            title: nil,
            value: nil,
            description: nil,
            enabled: nil,
            frame: nil,
            children: []
        )

        let result = nodeWithNils.flattened
        #expect(result.count == 1)
        #expect(result[0].title == nil)
        #expect(result[0].value == nil)
        #expect(result[0].description == nil)
        #expect(result[0].enabled == nil)
        #expect(result[0].frame == nil)
    }

    @Test
    func flattenLargeTree() {
        // Create a tree with many nodes
        let largeTree = AXNode(
            role: "Window",
            title: "Root",
            value: nil,
            description: nil,
            enabled: true,
            frame: nil,
            children: (1...50).map { i in
                AXNode(
                    role: "Group",
                    title: "Group\(i)",
                    value: nil,
                    description: nil,
                    enabled: true,
                    frame: nil,
                    children: (1...5).map { j in
                        AXNode(
                            role: "Item",
                            title: "Item\(i)-\(j)",
                            value: nil,
                            description: nil,
                            enabled: true,
                            frame: nil,
                            children: []
                        )
                    }
                )
            }
        )

        let result = largeTree.flattened
        // Root + 50 groups + (50 * 5 items) = 1 + 50 + 250 = 301
        #expect(result.count == 301)
    }

    @Test
    func flattenBalancedTree() {
        let balanced = AXNode(
            role: "Root",
            title: "R",
            value: nil,
            description: nil,
            enabled: true,
            frame: nil,
            children: [
                AXNode(
                    role: "Group",
                    title: "L",
                    value: nil,
                    description: nil,
                    enabled: true,
                    frame: nil,
                    children: [
                        AXNode(
                            role: "Item",
                            title: "LL",
                            value: nil,
                            description: nil,
                            enabled: true,
                            frame: nil,
                            children: []
                        ),
                        AXNode(
                            role: "Item",
                            title: "LR",
                            value: nil,
                            description: nil,
                            enabled: true,
                            frame: nil,
                            children: []
                        )
                    ]
                ),
                AXNode(
                    role: "Group",
                    title: "R",
                    value: nil,
                    description: nil,
                    enabled: true,
                    frame: nil,
                    children: [
                        AXNode(
                            role: "Item",
                            title: "RL",
                            value: nil,
                            description: nil,
                            enabled: true,
                            frame: nil,
                            children: []
                        ),
                        AXNode(
                            role: "Item",
                            title: "RR",
                            value: nil,
                            description: nil,
                            enabled: true,
                            frame: nil,
                            children: []
                        )
                    ]
                )
            ]
        )

        let result = balanced.flattened
        // 1 root + 2 groups + 4 items = 7
        #expect(result.count == 7)
    }

    @Test
    func flattenEmptyChildren() {
        let nodeEmptyChildren = AXNode(
            role: "Window",
            title: "Empty",
            value: nil,
            description: nil,
            enabled: true,
            frame: nil,
            children: []
        )

        let result = nodeEmptyChildren.flattened
        #expect(result.count == 1)
        #expect(result[0].title == "Empty")
    }

    @Test
    func flattenMixedDepth() {
        let mixed = AXNode(
            role: "Window",
            title: "Mixed",
            value: nil,
            description: nil,
            enabled: true,
            frame: nil,
            children: [
                AXNode(
                    role: "Button",
                    title: "Shallow",
                    value: nil,
                    description: nil,
                    enabled: true,
                    frame: nil,
                    children: []
                ),
                AXNode(
                    role: "Group",
                    title: "Deep",
                    value: nil,
                    description: nil,
                    enabled: true,
                    frame: nil,
                    children: [
                        AXNode(
                            role: "Group",
                            title: "Deeper",
                            value: nil,
                            description: nil,
                            enabled: true,
                            frame: nil,
                            children: [
                                AXNode(
                                    role: "Button",
                                    title: "Deepest",
                                    value: nil,
                                    description: nil,
                                    enabled: true,
                                    frame: nil,
                                    children: []
                                )
                            ]
                        )
                    ]
                )
            ]
        )

        let result = mixed.flattened
        // Window + Shallow + Deep + Deeper + Deepest = 5
        #expect(result.count == 5)

        let titles = result.compactMap { $0.title }
        #expect(titles.contains("Shallow"))
        #expect(titles.contains("Deepest"))
    }

    // MARK: - TreeDiff(before:after:) Tests

    @Test
    func diffNoChanges() {
        let nodes = [
            AXNode(role: "Window", title: "Test", value: nil, description: nil, enabled: true, frame: nil, children: [])
        ]
        let diff = TreeDiff(before: nodes, after: nodes)
        #expect(diff.formatted == "Nothing changed.")
        #expect(diff.added.isEmpty)
        #expect(diff.removed.isEmpty)
        #expect(diff.changed.isEmpty)
    }

    @Test
    func diffAdded() {
        let before = [
            AXNode(role: "Window", title: "W", value: nil, description: nil, enabled: true, frame: nil, children: [])
        ]
        let after = [
            AXNode(role: "Window", title: "W", value: nil, description: nil, enabled: true, frame: nil, children: []),
            AXNode(role: "Button", title: "New", value: nil, description: nil, enabled: true, frame: nil, children: [])
        ]
        let diff = TreeDiff(before: before, after: after)
        #expect(diff.added.count == 1)
        #expect(diff.added[0].title == "New")
        #expect(diff.removed.isEmpty)
        #expect(diff.changed.isEmpty)
    }

    @Test
    func formattedMarksEachKindOfChange() {
        func node(_ role: String, _ title: String?, value: String? = nil, x: Int) -> AXNode {
            AXNode(
                role: role, title: title, value: value, description: nil, enabled: true,
                frame: AXNode.FrameInfo(CGRect(x: x, y: 0, width: 10, height: 10)), children: []
            )
        }
        let diff = TreeDiff(
            before: [node("Button", "Old", x: 0), node("StaticText", nil, value: "9", x: 50)],
            after: [node("Button", "New", x: 100), node("StaticText", nil, value: "95", x: 50)]
        )
        #expect(diff.formatted == """
        + Button  "New"  (100, 0) 10x10
        - Button  "Old"  (0, 0) 10x10
        ~ StaticText  value="9"  (50, 0) 10x10 → StaticText  value="95"  (50, 0) 10x10
        """)
    }

    @Test
    func diffRemoved() {
        let before = [
            AXNode(role: "Window", title: "W", value: nil, description: nil, enabled: true, frame: nil, children: []),
            AXNode(role: "Button", title: "Old", value: nil, description: nil, enabled: true, frame: nil, children: [])
        ]
        let after = [
            AXNode(role: "Window", title: "W", value: nil, description: nil, enabled: true, frame: nil, children: [])
        ]
        let diff = TreeDiff(before: before, after: after)
        #expect(diff.added.isEmpty)
        #expect(diff.removed.count == 1)
        #expect(diff.removed[0].title == "Old")
        #expect(diff.changed.isEmpty)
    }

    @Test
    func diffChangedTitle() {
        // Title conflict blocks pairing: we can't tell from before/after alone
        // whether a button was renamed or replaced with a different button at the
        // same coords. Conservative choice is to report the swap as add+remove so
        // callers don't infer a value-edit when a context-swap may have happened.
        let before = [
            AXNode(
                role: "Button",
                title: "Old",
                value: nil,
                description: "btn",
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 50, height: 30),
                children: []
            )
        ]
        let after = [
            AXNode(
                role: "Button",
                title: "New",
                value: nil,
                description: "btn",
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 50, height: 30),
                children: []
            )
        ]
        let diff = TreeDiff(before: before, after: after)
        #expect(diff.added.count == 1)
        #expect(diff.removed.count == 1)
        #expect(diff.changed.isEmpty)
    }

    @Test
    func diffToolbarSwap() {
        let before = [
            AXNode(
                role: "Button",
                title: "Save",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 50, height: 30),
                children: []
            )
        ]
        let after = [
            AXNode(
                role: "Button",
                title: "Print",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 50, height: 30),
                children: []
            )
        ]
        let diff = TreeDiff(before: before, after: after)
        #expect(diff.added.count == 1)
        #expect(diff.removed.count == 1)
        #expect(diff.changed.isEmpty)
    }

    @Test
    func diffChangedValue() {
        let before = [
            AXNode(
                role: "TextField",
                title: "Input",
                value: "old text",
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 100, height: 25),
                children: []
            )
        ]
        let after = [
            AXNode(
                role: "TextField",
                title: "Input",
                value: "new text",
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 100, height: 25),
                children: []
            )
        ]
        let diff = TreeDiff(before: before, after: after)
        #expect(diff.changed.count == 1)
        #expect(diff.changed[0].before.value == "old text")
        #expect(diff.changed[0].after.value == "new text")
    }

    @Test
    func diffResizingDisplay() {
        // Mirrors Calculator's StaticText display going from "9" to "95+7" — the value
        // changes and the frame width shifts, but the element is the same one.
        // Old behavior reported this as 1 removed + 1 added; new behavior pairs them.
        let before = [
            AXNode(
                role: "StaticText",
                title: nil,
                value: "9",
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 1097, y: 270, width: 19, height: 36),
                children: []
            )
        ]
        let after = [
            AXNode(
                role: "StaticText",
                title: nil,
                value: "95+7",
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 1043, y: 270, width: 73, height: 36),
                children: []
            )
        ]
        let diff = TreeDiff(before: before, after: after)
        #expect(diff.added.isEmpty)
        #expect(diff.removed.isEmpty)
        #expect(diff.changed.count == 1)
        #expect(diff.changed[0].before.value == "9")
        #expect(diff.changed[0].after.value == "95+7")
    }

    @Test
    func diffChangedFrame() {
        // Identity includes frame position, so moving = different identity = removed + added
        let before = [
            AXNode(
                role: "Button",
                title: "Btn",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 50, height: 30),
                children: []
            )
        ]
        let after = [
            AXNode(
                role: "Button",
                title: "Btn",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 100, y: 200, width: 50, height: 30),
                children: []
            )
        ]
        let diff = TreeDiff(before: before, after: after)
        // Position change = different identity
        #expect(diff.added.count == 1)
        #expect(diff.removed.count == 1)
        #expect(diff.changed.isEmpty)
    }

    @Test
    func diffComplex() {
        let before = [
            AXNode(role: "Window", title: "W", value: nil, description: nil, enabled: true, frame: nil, children: []),
            AXNode(
                role: "Button",
                title: "Unchanged",
                value: nil,
                description: nil,
                enabled: true,
                frame: nil,
                children: []
            ),
            AXNode(
                role: "Button",
                title: "ToRemove",
                value: nil,
                description: nil,
                enabled: true,
                frame: nil,
                children: []
            ),
            AXNode(
                role: "TextField",
                title: "Input",
                value: "old",
                description: nil,
                enabled: true,
                frame: nil,
                children: []
            )
        ]
        let after = [
            AXNode(role: "Window", title: "W", value: nil, description: nil, enabled: true, frame: nil, children: []),
            AXNode(
                role: "Button",
                title: "Unchanged",
                value: nil,
                description: nil,
                enabled: true,
                frame: nil,
                children: []
            ),
            AXNode(
                role: "Button",
                title: "NewButton",
                value: nil,
                description: nil,
                enabled: true,
                frame: nil,
                children: []
            ),
            AXNode(
                role: "TextField",
                title: "Input",
                value: "new",
                description: nil,
                enabled: true,
                frame: nil,
                children: []
            )
        ]
        let diff = TreeDiff(before: before, after: after)

        #expect(diff.added.count == 1)
        #expect(diff.added[0].title == "NewButton")

        #expect(diff.removed.count == 1)
        #expect(diff.removed[0].title == "ToRemove")

        #expect(diff.changed.count == 1)
        #expect(diff.changed[0].role == "TextField")
    }

    @Test
    func diffEmptyLists() {
        let diff = TreeDiff(before: [], after: [])
        #expect(diff.added.isEmpty)
        #expect(diff.removed.isEmpty)
        #expect(diff.changed.isEmpty)
    }

    @Test
    func diffBeforeEmpty() {
        let after = [
            AXNode(role: "Button", title: "New", value: nil, description: nil, enabled: true, frame: nil, children: [])
        ]
        let diff = TreeDiff(before: [], after: after)
        #expect(diff.added.count == 1)
        #expect(diff.removed.isEmpty)
        #expect(diff.changed.isEmpty)
    }

    @Test
    func diffAfterEmpty() {
        let before = [
            AXNode(role: "Button", title: "Old", value: nil, description: nil, enabled: true, frame: nil, children: [])
        ]
        let diff = TreeDiff(before: before, after: [])
        #expect(diff.added.isEmpty)
        #expect(diff.removed.count == 1)
        #expect(diff.changed.isEmpty)
    }

    @Test
    func diffIdentityBased() {
        // Same role and title but different positions = different identities
        let before = [
            AXNode(
                role: "Button",
                title: "Btn",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 10, width: 50, height: 30),
                children: []
            )
        ]
        let after = [
            AXNode(
                role: "Button",
                title: "Btn",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 100, y: 100, width: 50, height: 30),
                children: []
            )
        ]
        let diff = TreeDiff(before: before, after: after)

        // Different positions = different identities = removed + added, not changed
        #expect(diff.added.count == 1)
        #expect(diff.removed.count == 1)
        #expect(diff.changed.isEmpty)
    }

    @Test
    func diffDescriptionChange() {
        // Description conflict blocks pairing for the same reason as title: a
        // descriptionchange could be a rename or a substitution.
        let before = [
            AXNode(
                role: "TextField",
                title: "Input",
                value: "text",
                description: "old desc",
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 100, height: 25),
                children: []
            )
        ]
        let after = [
            AXNode(
                role: "TextField",
                title: "Input",
                value: "text",
                description: "new desc",
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 100, height: 25),
                children: []
            )
        ]
        let diff = TreeDiff(before: before, after: after)
        #expect(diff.added.count == 1)
        #expect(diff.removed.count == 1)
        #expect(diff.changed.isEmpty)
    }

    @Test
    func diffFrameSizeChange() {
        // Same identity (position unchanged) but frame size changed
        let before = [
            AXNode(
                role: "Button",
                title: "Btn",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 50, height: 30),
                children: []
            )
        ]
        let after = [
            AXNode(
                role: "Button",
                title: "Btn",
                value: nil,
                description: nil,
                enabled: true,
                frame: AXNode.FrameInfo(x: 10, y: 20, width: 100, height: 60),
                children: []
            )
        ]
        let diff = TreeDiff(before: before, after: after)

        #expect(diff.changed.count == 1)
        #expect(diff.changed[0].role == "Button")
        #expect(diff.changed[0].before.frame?.width == 50)
        #expect(diff.changed[0].after.frame?.width == 100)
    }

    @Test
    func aFocusMoveIsAChange() {
        func field(_ title: String, focused: Bool) -> AXNode {
            AXNode(
                role: "TextField", title: title, value: nil, description: nil, enabled: true, frame: nil,
                children: [], focused: focused
            )
        }
        let diff = TreeDiff(
            before: [field("A", focused: true), field("B", focused: false)],
            after: [field("A", focused: false), field("B", focused: true)]
        )
        #expect(diff.added.isEmpty && diff.removed.isEmpty)
        #expect(diff.changed.map(\.before.focused) == [true, false])
        #expect(diff.changed.map(\.after.focused) == [false, true])
        #expect(diff.formatted.contains(#"~ TextField  "A"  (focused) → TextField  "A""#))
    }

    /// Each side must show what differs, or the change reads as no change.
    @Test
    func aChangeShowsWhatChanged() {
        func text(length: Int, enabled: Bool = true) -> AXNode {
            AXNode(
                role: "StaticText", title: "Log", value: "start", description: nil, enabled: enabled, frame: nil,
                children: [], valueTruncated: true, valueLength: length
            )
        }
        let grown = TreeDiff(before: [text(length: 3000)], after: [text(length: 3005)])
        #expect(grown.changed.count == 1)
        #expect(grown.formatted.contains("(+2995 more chars"))
        #expect(grown.formatted.contains("(+3000 more chars"))

        let disabled = TreeDiff(before: [text(length: 3000)], after: [text(length: 3000, enabled: false)])
        #expect(disabled.formatted.hasSuffix("(disabled)"))
    }

    /// An app can leave out in one snapshot what it gives as "enabled" or empty in the other.
    @Test
    func aDifferenceThatDoesNotShowIsNoChange() {
        func button(value: String?, enabled: Bool?) -> AXNode {
            AXNode(
                role: "Button", title: "Save", value: value, description: nil, enabled: enabled, frame: nil,
                children: []
            )
        }
        let plain = button(value: nil, enabled: nil)
        #expect(TreeDiff(before: [plain], after: [button(value: nil, enabled: true)]).changed.isEmpty)
        #expect(TreeDiff(before: [plain], after: [button(value: "", enabled: nil)]).changed.isEmpty)
    }
}
