import Foundation
@testable import peek
import Testing

@Suite("MenuBarManager Tests")
struct MenuBarManagerTests {
    // MARK: - pathSegments() Tests

    @Test
    func pathSegmentsSplitsAndTrims() {
        #expect(MenuBarManager.pathSegments("File > Open Recent > Clear Menu") == ["File", "Open Recent", "Clear Menu"])
        #expect(MenuBarManager.pathSegments(" Edit>Find ") == ["Edit", "Find"])
    }

    @Test
    func pathSegmentsDropsEmpty() {
        #expect(MenuBarManager.pathSegments("File > > Save >") == ["File", "Save"])
        #expect(MenuBarManager.pathSegments("").isEmpty)
        #expect(MenuBarManager.pathSegments(" > ").isEmpty)
    }

    @Test
    func pathSegmentsSingleTitle() {
        #expect(MenuBarManager.pathSegments("Clear Menu") == ["Clear Menu"])
    }

    // MARK: - placement() Tests

    private func node(_ role: String, _ frame: CGRect?) -> AXNode {
        AXNode(
            role: role,
            title: "Item",
            value: nil,
            description: nil,
            enabled: true,
            frame: frame.map { AXNode.FrameInfo($0) },
            children: []
        )
    }

    @Test
    func onlyStatusItemsHaveAPlacement() throws {
        let rect = CGRect(x: 900, y: 0, width: 30, height: 24)
        for role in ["MenuBarItem", "Button"] {
            let placement = try #require(MenuBarManager.placement(of: node(role, rect), extras: true) { $0 == rect })
            #expect(placement.visible == true)
            #expect(placement.frame == AXNode.FrameInfo(rect))
            #expect(MenuBarManager.placement(of: node(role, rect), extras: false) { _ in true } == nil)
        }
        #expect(MenuBarManager.placement(of: node("MenuItem", rect), extras: true) { _ in true } == nil)
    }

    @Test
    func aHiddenStatusItemReportsNoFrame() throws {
        let rect = CGRect(x: 900, y: 0, width: 30, height: 24)
        let covered = try #require(MenuBarManager.placement(of: node("Button", rect), extras: true) { _ in false })
        #expect(covered.visible == false)
        #expect(covered.frame == nil)
        for frame in [CGRect.zero, nil] {
            let placement = try #require(MenuBarManager.placement(of: node("Button", frame), extras: true) { _ in
                true
            })
            #expect(placement.visible == false)
        }
    }

    @Test
    func aStatusItemThatMayBeHiddenKeepsItsFrame() throws {
        let rect = CGRect(x: 900, y: 0, width: 30, height: 24)
        let placement = try #require(MenuBarManager.placement(of: node("MenuBarItem", rect), extras: true) { _ in nil })
        #expect(placement.visible == nil)
        #expect(placement.frame == AXNode.FrameInfo(rect))
    }

    // MARK: - isMenuEntry() Tests

    @Test
    func menuItemsAreEntriesInEitherBar() {
        #expect(MenuBarManager.isMenuEntry(role: "MenuItem", extras: false))
        #expect(MenuBarManager.isMenuEntry(role: "MenuItem", extras: true))
    }

    @Test
    func topLevelStatusItemsAreEntriesOnlyAmongExtras() {
        // MenuBarItem: an NSStatusItem. Button: an item macOS 27's MenuBarAgent hosts.
        for role in ["MenuBarItem", "Button"] {
            #expect(MenuBarManager.isMenuEntry(role: role, extras: true))
            #expect(!MenuBarManager.isMenuEntry(role: role, extras: false))
        }
        #expect(!MenuBarManager.isMenuEntry(role: "Group", extras: true))
    }

    // MARK: - clickMatch() Tests

    @Test
    func clickMatchExactIsCaseInsensitive() {
        #expect(MenuBarManager.clickMatch(label: "Close", query: "close") == .exact)
    }

    @Test
    func clickMatchSubstring() {
        #expect(MenuBarManager.clickMatch(label: "Close All", query: "close") == .substring)
    }

    @Test
    func clickMatchNone() {
        #expect(MenuBarManager.clickMatch(label: "Open", query: "Close") == nil)
        #expect(MenuBarManager.clickMatch(label: "", query: "") == nil)
    }
}
