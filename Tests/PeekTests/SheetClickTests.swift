import CoreGraphics
@testable import peek
import Testing

/// Windows 1 and 10 are the app's top-level ones. Window 1 has a sheet (2) with an alert on it,
/// which macOS draws in a window accessibility doesn't have (4).
@Suite("Windows attached to a click's target")
struct SheetClickTests {
    private func record(_ id: CGWindowID, pid: pid_t = 1, layer: Int = 0) -> WindowRecord {
        WindowRecord(
            windowID: id, pid: pid, ownerName: "", title: "", bounds: .zero, layer: layer, isOnScreen: true, alpha: 1
        )
    }

    private func isAttached(_ window: CGWindowID, to target: CGWindowID, _ windows: [WindowRecord]) -> Bool {
        InteractionManager.isAttached(window, to: target, windows: windows, appWindows: [1, 10])
    }

    private var frontToBack: [WindowRecord] { [record(4), record(2), record(1), record(10)] }

    @Test
    func aSheetAndItsAlertBelongToTheirWindow() {
        #expect(isAttached(2, to: 1, frontToBack))
        #expect(isAttached(4, to: 1, frontToBack))
        #expect(isAttached(4, to: 1, [record(10)] + frontToBack.dropLast()))
    }

    @Test
    func anAlertBelongsToTheSheetUnderItButNotTheReverse() {
        #expect(isAttached(4, to: 2, frontToBack))
        #expect(!isAttached(2, to: 4, frontToBack))
    }

    @Test
    func anotherWindowsSheetsDoNotBelong() {
        #expect(!isAttached(2, to: 10, frontToBack))
        #expect(!isAttached(4, to: 10, frontToBack))
    }

    @Test
    func aTopLevelWindowIsNotAttached() {
        #expect(!isAttached(1, to: 10, frontToBack))
        #expect(!isAttached(10, to: 1, [record(10), record(1)]))
    }

    /// A menu or an overlay floats on a layer of its own.
    @Test
    func aWindowOnAnotherLayerIsNotAttached() {
        #expect(!isAttached(5, to: 1, [record(5, layer: 101), record(1)]))
    }

    @Test
    func otherAppsWindowsBetweenAreIgnored() {
        #expect(isAttached(2, to: 1, [record(2), record(90, pid: 2), record(1)]))
        #expect(!isAttached(90, to: 1, [record(90, pid: 2), record(1)]))
    }

    @Test
    func aWindowNotOnScreenIsNotAttached() {
        #expect(!isAttached(3, to: 1, frontToBack))
        #expect(!isAttached(2, to: 1, [record(2)]))
    }
}
