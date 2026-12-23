import Foundation
@testable import peek
import Testing

@Suite("MenuNode Tests")
struct MenuNodeTests {
    // MARK: - Test Data

    let simpleMenuItem = MenuNode(
        title: "Open",
        role: "MenuItem",
        enabled: true,
        shortcut: "⌘O",
        children: []
    )

    let disabledMenuItem = MenuNode(
        title: "Undo",
        role: "MenuItem",
        enabled: false,
        shortcut: "⌘Z",
        children: []
    )

    let menuWithChildren = MenuNode(
        title: "File",
        role: "Menu",
        enabled: true,
        shortcut: nil,
        children: [
            MenuNode(title: "New", role: "MenuItem", enabled: true, shortcut: "⌘N", children: []),
            MenuNode(title: "Open", role: "MenuItem", enabled: true, shortcut: "⌘O", children: []),
            MenuNode(title: "Save", role: "MenuItem", enabled: true, shortcut: "⌘S", children: [])
        ]
    )

    let nestedMenu = MenuNode(
        title: "View",
        role: "Menu",
        enabled: true,
        shortcut: nil,
        children: [
            MenuNode(
                title: "Zoom",
                role: "MenuItem",
                enabled: true,
                shortcut: nil,
                children: [
                    MenuNode(title: "Zoom In", role: "MenuItem", enabled: true, shortcut: "⌘+", children: []),
                    MenuNode(title: "Zoom Out", role: "MenuItem", enabled: true, shortcut: "⌘-", children: [])
                ]
            )
        ]
    )

    // MARK: - withPath() Tests

    @Test
    func withPathSetsPath() {
        let result = simpleMenuItem.withPath("File > Open")
        #expect(result.path == "File > Open")
    }

    @Test
    func withPathClearsChildren() {
        let result = menuWithChildren.withPath("File")
        #expect(result.children.isEmpty)
    }

    @Test
    func withPathPreservesTitle() {
        let result = simpleMenuItem.withPath("File > Open")
        #expect(result.title == simpleMenuItem.title)
    }

    @Test
    func withPathPreservesRole() {
        let result = simpleMenuItem.withPath("File > Open")
        #expect(result.role == simpleMenuItem.role)
    }

    @Test
    func withPathPreservesEnabled() {
        let result = disabledMenuItem.withPath("Edit > Undo")
        #expect(result.enabled == disabledMenuItem.enabled)
        #expect(result.enabled == false)
    }

    @Test
    func withPathPreservesShortcut() {
        let result = simpleMenuItem.withPath("File > Open")
        #expect(result.shortcut == simpleMenuItem.shortcut)
        #expect(result.shortcut == "⌘O")
    }

    @Test
    func withPathEmptyPath() {
        let result = simpleMenuItem.withPath("")
        #expect(result.path == "")
        #expect(result.title == simpleMenuItem.title)
    }

    @Test
    func withPathComplexPath() {
        let complexPath = "File > Open Recent > Documents > Today"
        let result = simpleMenuItem.withPath(complexPath)
        #expect(result.path == complexPath)
    }

    @Test
    func withPathNoShortcut() {
        let nodeNoShortcut = MenuNode(
            title: "Preferences",
            role: "MenuItem",
            enabled: true,
            shortcut: nil,
            children: []
        )
        let result = nodeNoShortcut.withPath("Settings > Preferences")
        #expect(result.shortcut == nil)
        #expect(result.path == "Settings > Preferences")
    }

    @Test
    func withPathNestedBecomesFlat() {
        #expect(nestedMenu.children.count > 0)
        let result = nestedMenu.withPath("View")
        #expect(result.children.isEmpty)
    }

    // MARK: - Initialization Tests

    @Test
    func initAllProperties() {
        let node = MenuNode(
            title: "Test",
            role: "MenuItem",
            enabled: true,
            shortcut: "⌘T",
            path: "Menu > Test",
            children: []
        )

        #expect(node.title == "Test")
        #expect(node.role == "MenuItem")
        #expect(node.enabled == true)
        #expect(node.shortcut == "⌘T")
        #expect(node.path == "Menu > Test")
        #expect(node.children.isEmpty)
    }

    @Test
    func initDefaultPathNil() {
        let node = MenuNode(
            title: "Test",
            role: "MenuItem",
            enabled: true,
            shortcut: nil,
            children: []
        )

        #expect(node.path == nil)
    }

    @Test
    func initWithChildren() {
        let child1 = MenuNode(title: "A", role: "MenuItem", enabled: true, shortcut: nil, children: [])
        let child2 = MenuNode(title: "B", role: "MenuItem", enabled: true, shortcut: nil, children: [])

        let parent = MenuNode(
            title: "Parent",
            role: "Menu",
            enabled: true,
            shortcut: nil,
            children: [child1, child2]
        )

        #expect(parent.children.count == 2)
        #expect(parent.children[0].title == "A")
        #expect(parent.children[1].title == "B")
    }

    // MARK: - Encodable Tests

    @Test
    func encodableSimpleMenuItem() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(simpleMenuItem)
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json.contains("\"title\":\"Open\""))
        #expect(json.contains("\"role\":\"MenuItem\""))
        // enabled is omitted when true (MenuNode.encode only emits it when false)
        #expect(!json.contains("\"enabled\""))
        #expect(json.contains("\"shortcut\":\"⌘O\""))
    }

    @Test
    func encodableDisabledMenuItem() throws {
        let encoder = JSONEncoder()
        let data = try encoder.encode(disabledMenuItem)
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json.contains("\"enabled\":false"))
    }

    @Test
    func encodableMenuWithChildren() throws {
        let encoder = JSONEncoder()
        let data = try encoder.encode(menuWithChildren)
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json.contains("\"title\":\"File\""))
        #expect(json.contains("\"children\""))
        #expect(json.contains("\"New\""))
        #expect(json.contains("\"Open\""))
        #expect(json.contains("\"Save\""))
    }

    @Test
    func encodableWithPath() throws {
        let nodeWithPath = simpleMenuItem.withPath("File > Open")
        let encoder = JSONEncoder()
        let data = try encoder.encode(nodeWithPath)
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json.contains("\"path\":\"File > Open\""))
    }

    @Test
    func encodableNoShortcut() throws {
        let nodeNoShortcut = MenuNode(
            title: "Item",
            role: "MenuItem",
            enabled: true,
            shortcut: nil,
            children: []
        )
        let encoder = JSONEncoder()
        let data = try encoder.encode(nodeNoShortcut)
        let json = try #require(String(data: data, encoding: .utf8))

        // Shortcut should be encoded as null or omitted
        #expect(json.contains("\"shortcut\":null") || !json.contains("\"shortcut\""))
    }

    // MARK: - Edge Cases

    @Test
    func emptyTitle() {
        let node = MenuNode(
            title: "",
            role: "MenuItem",
            enabled: true,
            shortcut: nil,
            children: []
        )

        #expect(node.title == "")
        let result = node.withPath("Test")
        #expect(result.title == "")
    }

    @Test
    func manyChildren() {
        let children = (1...100).map { i in
            MenuNode(
                title: "Item \(i)",
                role: "MenuItem",
                enabled: true,
                shortcut: nil,
                children: []
            )
        }

        let menu = MenuNode(
            title: "Menu",
            role: "Menu",
            enabled: true,
            shortcut: nil,
            children: children
        )

        #expect(menu.children.count == 100)
        let result = menu.withPath("Menu")
        #expect(result.children.isEmpty)
    }

    @Test
    func deeplyNested() {
        let level3 = MenuNode(title: "L3", role: "MenuItem", enabled: true, shortcut: nil, children: [])
        let level2 = MenuNode(title: "L2", role: "Menu", enabled: true, shortcut: nil, children: [level3])
        let level1 = MenuNode(title: "L1", role: "Menu", enabled: true, shortcut: nil, children: [level2])
        let root = MenuNode(title: "Root", role: "Menu", enabled: true, shortcut: nil, children: [level1])

        #expect(root.children.count == 1)
        #expect(root.children[0].children.count == 1)
        #expect(root.children[0].children[0].children.count == 1)
    }

    @Test
    func specialCharactersInShortcuts() {
        let shortcuts = ["⌘⇧N", "⌃⌥⌘T", "⇧⌘P", "⌘,", "⌘."]

        for shortcut in shortcuts {
            let node = MenuNode(
                title: "Test",
                role: "MenuItem",
                enabled: true,
                shortcut: shortcut,
                children: []
            )
            #expect(node.shortcut == shortcut)

            let result = node.withPath("Test")
            #expect(result.shortcut == shortcut)
        }
    }

    @Test
    func unicodeCharacters() {
        let node = MenuNode(
            title: "文件 📁",
            role: "MenuItem",
            enabled: true,
            shortcut: nil,
            children: []
        )

        let result = node.withPath("菜单 > 文件 📁")
        #expect(result.title == "文件 📁")
        #expect(result.path == "菜单 > 文件 📁")
    }

    // MARK: - textLines() Tests

    private func item(_ title: String, role: String = "MenuItem", _ children: [MenuNode] = []) -> MenuNode {
        MenuNode(title: title, role: role, enabled: true, shortcut: nil, children: children)
    }

    @Test
    func textLinesIndentsSubmenusAndMarksSeparators() {
        let bar = item("", role: "MenuBar", [
            item("File", role: "MenuBarItem", [
                item("", role: "Menu", [
                    item("New"),
                    item(""),
                    item("Open Recent", [item("", role: "Menu", [item("Clear Menu")])])
                ])
            ])
        ])
        #expect(bar.textLines() == ["File", "  New", "  ---", "  Open Recent  >", "    Clear Menu"])
    }

    @Test
    func textLinesKeepsItemsInsideUntitledWrappers() {
        // macOS 27's MenuBarAgent wraps each system status item in an untitled AXGroup.
        let bar = item("Menu Extras", role: "MenuBar", [
            item("", role: "Group", [item("Sound", role: "MenuBarItem")]),
            item("", role: "Group", [item("Clock", role: "MenuBarItem")]),
            item("Show Hidden Menu Bar Items", role: "Button")
        ])
        #expect(bar.textLines() == ["Sound", "Clock", "Show Hidden Menu Bar Items"])
    }

    @Test
    func textLinesShowsTheMenuOfAnUntitledStatusItem() {
        let bar = item("", role: "MenuBar", [
            item("", role: "MenuBarItem", [item("", role: "Menu", [item("Lock"), item("Quit")])])
        ])
        #expect(bar.textLines() == ["Lock", "Quit"])
    }

    private func statusItem(_ title: String, _ placement: MenuNode.Placement, _ children: [MenuNode] = []) -> MenuNode {
        MenuNode(
            title: title, role: "MenuBarItem", enabled: true, shortcut: nil, placement: placement, children: children
        )
    }

    private func json(_ node: MenuNode) throws -> String {
        try String(decoding: JSONEncoder().encode(node), as: UTF8.self)
    }

    private let frame = AXNode.FrameInfo(x: 900, y: 0, width: 30, height: 24)

    @Test
    func aPlacementSurvivesCopies() {
        let clock = statusItem("Clock", .visible(frame))
        #expect(clock.withPath("Clock").placement == .visible(frame))
        #expect(clock.pruned(toDepth: 0).placement == .visible(frame))
    }

    @Test
    func aPlacementIsShownInText() {
        let bar = item("", role: "MenuBar", [
            statusItem("Clock", .visible(frame)), statusItem("Pill", .uncertain(frame)), statusItem("Sync", .hidden),
            statusItem("", .visible(frame), [item("Lock")])
        ])
        #expect(bar.textLines() == [
            "Clock  (900, 0) 30x24", "Pill  (900, 0) 30x24", "Sync  (hidden)", "(no label)  (900, 0) 30x24", "  Lock"
        ])
    }

    @Test
    func onlyAConfirmedPlacementIsEncodedAsVisibleOrNot() throws {
        let visible = try json(statusItem("Clock", .visible(frame)))
        #expect(visible.contains("\"visible\":true"))
        #expect(visible.contains("\"frame\""))
        let hidden = try json(statusItem("Sync", .hidden))
        #expect(hidden.contains("\"visible\":false"))
        #expect(!hidden.contains("\"frame\""))
        let uncertain = try json(statusItem("Pill", .uncertain(frame)))
        #expect(!uncertain.contains("\"visible\""))
        #expect(uncertain.contains("\"frame\""))
        let menuItem = try json(item("New"))
        #expect(!menuItem.contains("\"visible\""))
        #expect(!menuItem.contains("\"frame\""))
    }
}
