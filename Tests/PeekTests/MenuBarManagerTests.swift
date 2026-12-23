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

    // MARK: - reportedFrame() Tests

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
    func onlyStatusItemsReportTheirFrame() {
        let rect = CGRect(x: 900, y: 0, width: 30, height: 24)
        for role in ["MenuBarItem", "Button"] {
            #expect(MenuBarManager.reportedFrame(of: node(role, rect), extras: true) == AXNode.FrameInfo(rect))
            #expect(MenuBarManager.reportedFrame(of: node(role, rect), extras: false) == nil)
        }
        #expect(MenuBarManager.reportedFrame(of: node("MenuItem", rect), extras: true) == nil)
    }

    @Test
    func aStatusItemWithoutASizeReportsNoFrame() {
        #expect(MenuBarManager.reportedFrame(of: node("Button", .zero), extras: true) == nil)
        #expect(MenuBarManager.reportedFrame(of: node("Button", nil), extras: true) == nil)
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
