import ArgumentParser
import CoreGraphics
import Foundation
@testable import peek
import Testing

@Suite("WindowTarget Tests")
struct WindowTargetTests {
    // MARK: - Test Data

    let testWindows: [WindowInfo] = [
        WindowInfo(
            windowID: 100,
            ownerName: "Safari",
            windowTitle: "Welcome",
            pid: 1001,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            isOnScreen: true
        ),
        WindowInfo(
            windowID: 101,
            ownerName: "Safari",
            windowTitle: "Settings",
            pid: 1001,
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            isOnScreen: false
        ),
        WindowInfo(
            windowID: 200,
            ownerName: "TextEdit",
            windowTitle: "Document.txt",
            pid: 2001,
            frame: CGRect(x: 200, y: 200, width: 500, height: 400),
            isOnScreen: true
        ),
        WindowInfo(
            windowID: 300,
            ownerName: "Finder",
            windowTitle: "Downloads",
            pid: 3001,
            frame: CGRect(x: 50, y: 50, width: 700, height: 500),
            isOnScreen: true
        ),
        WindowInfo(
            windowID: 301,
            ownerName: "Finder",
            windowTitle: "Documents",
            pid: 3001,
            frame: CGRect(x: 150, y: 150, width: 700, height: 500),
            isOnScreen: false
        )
    ]

    // MARK: - findWindow by windowID Tests

    @Test
    func findWindowByIDExists() throws {
        let result = try WindowTarget.findWindow(in: testWindows, windowID: 100)
        #expect(result.windowID == 100)
        #expect(result.pid == 1001)
    }

    @Test
    func findWindowByIDNotFound() {
        #expect(throws: ValidationError.self) {
            try WindowTarget.findWindow(in: testWindows, windowID: 999)
        }
    }

    @Test
    func findWindowByIDEmptyList() {
        #expect(throws: ValidationError.self) {
            try WindowTarget.findWindow(in: [], windowID: 100)
        }
    }

    @Test
    func findWindowByIDIgnoresOthers() throws {
        // When windowID is provided, app and pid are ignored
        let result = try WindowTarget.findWindow(in: testWindows, windowID: 100, app: "NonExistent", pid: 9999)
        #expect(result.windowID == 100)
    }

    // MARK: - findWindow by app Tests

    @Test
    func findWindowByAppExact() throws {
        let result = try WindowTarget.findWindow(in: testWindows, app: "TextEdit")
        #expect(result.windowID == 200)
        #expect(result.pid == 2001)
    }

    @Test
    func findWindowByAppCaseInsensitive() throws {
        let result = try WindowTarget.findWindow(in: testWindows, app: "safari")
        #expect(result.pid == 1001)
    }

    @Test
    func findWindowByAppPartial() throws {
        let result = try WindowTarget.findWindow(in: testWindows, app: "Text")
        #expect(result.windowID == 200)
    }

    @Test
    func findWindowByAppPrefersOnScreen() throws {
        // Safari has two windows: 100 (on-screen) and 101 (off-screen)
        let result = try WindowTarget.findWindow(in: testWindows, app: "Safari")
        #expect(result.windowID == 100) // Should prefer on-screen window
        #expect(result.pid == 1001)
    }

    @Test
    func findWindowByAppOffScreenFallback() throws {
        // Create test data with only off-screen windows
        let offScreenWindows = [
            WindowInfo(
                windowID: 400,
                ownerName: "Notes",
                windowTitle: "Note",
                pid: 4001,
                frame: CGRect(x: 0, y: 0, width: 500, height: 400),
                isOnScreen: false
            )
        ]
        let result = try WindowTarget.findWindow(in: offScreenWindows, app: "Notes")
        #expect(result.windowID == 400)
    }

    // MARK: - Windows accessibility can't reach

    /// macOS 27 draws an alert sheet in an on-screen window with no accessibility element,
    /// in front of the app's windows. Ark: alert window 8014 over edit sheet 8010.
    private let alertOverSheet = [
        WindowInfo(windowID: 8014, ownerName: "Ark", windowTitle: "", pid: 49, frame: .zero, isOnScreen: true),
        WindowInfo(windowID: 8010, ownerName: "Ark", windowTitle: "Untitled", pid: 49, frame: .zero, isOnScreen: true),
        WindowInfo(windowID: 7940, ownerName: "Ark", windowTitle: "Ark", pid: 49, frame: .zero, isOnScreen: true)
    ]

    @Test
    func skipsAFrontWindowAccessibilityCantReach() throws {
        let byApp = try WindowTarget.findWindow(
            in: alertOverSheet, frontToBack: [8014, 8010, 7940], reachable: { $0.windowID != 8014 }, app: "Ark"
        )
        let byPID = try WindowTarget.findWindow(
            in: alertOverSheet, frontToBack: [8014, 8010, 7940], reachable: { $0.windowID != 8014 }, pid: 49
        )
        #expect(byApp.windowID == 8010 && byPID.windowID == 8010)
    }

    /// None reachable, or the app doesn't answer (nil) before one is: the front window, as
    /// before, so the command reports why it can't be read.
    @Test
    func keepsTheFrontWindowWhenNoneCanBeChecked() throws {
        let none = try WindowTarget.findWindow(
            in: alertOverSheet, frontToBack: [8014, 8010, 7940], reachable: { _ in false }, pid: 49
        )
        #expect(none.windowID == 8014)
        let silent = try WindowTarget.findWindow(
            in: alertOverSheet, frontToBack: [8014, 8010, 7940],
            reachable: { $0.windowID == 8014 ? false : nil }, pid: 49
        )
        #expect(silent.windowID == 8014)
    }

    // MARK: - Panels, when no normal window is on screen

    /// A window the app closed but kept in memory: still listed, off screen.
    private let closedWindow = WindowInfo(
        windowID: 42889, ownerName: "Clip", windowTitle: "Settings", pid: 60, frame: .zero, isOnScreen: false
    )
    private let openPanels = [
        WindowInfo(windowID: 9, ownerName: "Clip Helper", windowTitle: "", pid: 61, frame: .zero, isOnScreen: true),
        WindowInfo(
            windowID: 42891, ownerName: "Clip", windowTitle: "", pid: 60, frame: .zero, isOnScreen: true, layer: 25
        ),
        WindowInfo(
            windowID: 42890, ownerName: "Clip", windowTitle: "", pid: 60, frame: .zero, isOnScreen: true, layer: 3
        )
    ]

    /// 42891 stands for a status item, which accessibility doesn't list as a window; 9 is
    /// another app's, though its name matches too.
    @Test
    func anOpenPanelWinsOverAClosedWindow() throws {
        let byPID = try WindowTarget.findWindow(
            in: [closedWindow], onScreen: openPanels, frontToBack: [9, 42891, 42890],
            reachable: { [9, 42890].contains($0.windowID) }, pid: 60
        )
        let byApp = try WindowTarget.findWindow(
            in: [closedWindow], onScreen: openPanels, frontToBack: [9, 42891, 42890],
            reachable: { [9, 42890].contains($0.windowID) }, app: "Clip"
        )
        #expect(byPID.windowID == 42890)
        #expect(byApp.windowID == 42890 && byApp.pid == 60)
    }

    @Test
    func aClosedWindowIsKeptWithoutAPanelToRead() throws {
        let noPanel = try WindowTarget.findWindow(in: [closedWindow], onScreen: [], frontToBack: [], pid: 60)
        let unreachable = try WindowTarget.findWindow(
            in: [closedWindow], onScreen: openPanels, frontToBack: [42891, 42890], reachable: { _ in false }, pid: 60
        )
        let silent = try WindowTarget.findWindow(
            in: [closedWindow], onScreen: openPanels, frontToBack: [42891, 42890], reachable: { _ in nil }, pid: 60
        )
        #expect([noPanel, unreachable, silent].allSatisfy { $0.windowID == 42889 })
    }

    private let clip = AppManager.RunningApp(
        pid: 60, name: "Clip", bundleID: nil, isRegular: false, isActive: false, isHidden: false
    )

    /// An app whose windows all float has none in the listing.
    @Test
    func aFloatingWindowIsFoundWithoutANormalOne() throws {
        let byPID = try WindowTarget.findWindow(
            in: testWindows, onScreen: openPanels, frontToBack: [9, 42891, 42890],
            reachable: { [9, 42890].contains($0.windowID) }, pid: 60
        )
        let byApp = try WindowTarget.findWindow(
            in: testWindows, runningApps: [clip], onScreen: openPanels, frontToBack: [9, 42891, 42890],
            reachable: { [9, 42890].contains($0.windowID) }, app: "Clip"
        )
        #expect(byPID.windowID == 42890 && byPID.pid == 60)
        #expect(byApp.windowID == 42890 && byApp.pid == 60)
    }

    /// Only a status item on screen, or an app that doesn't answer: the whole app, as before.
    @Test(arguments: [false, nil])
    func anAppWithoutAWindowToReadIsTheTarget(reachable: Bool?) throws {
        let result = try WindowTarget.findWindow(
            in: testWindows, runningApps: [clip], onScreen: openPanels, frontToBack: [42891, 42890],
            reachable: { _ in reachable }, app: "Clip"
        )
        #expect(result.windowID == 0 && result.pid == 60)
    }

    /// The same by PID, which must be a running app's.
    @Test(arguments: [false, nil])
    func anAppWithoutAWindowToReadIsTheTargetByPID(reachable: Bool?) async throws {
        let running = try #require(await AppManager.runningApps().first)
        let item = WindowInfo(
            windowID: 42893, ownerName: "App", windowTitle: "", pid: running.pid, frame: .zero,
            isOnScreen: true, layer: 25
        )
        let result = try WindowTarget.findWindow(
            in: [], onScreen: [item], frontToBack: [42893], reachable: { _ in reachable }, pid: running.pid
        )
        #expect(result.windowID == 0 && result.pid == running.pid)
    }

    @Test
    func aNormalWindowOnScreenWinsOverAPanelInFront() throws {
        let normal = WindowInfo(
            windowID: 42892, ownerName: "Clip", windowTitle: "Main", pid: 60, frame: .zero, isOnScreen: true
        )
        let result = try WindowTarget.findWindow(
            in: [closedWindow, normal], onScreen: openPanels + [normal], frontToBack: [42890, 42892], pid: 60
        )
        #expect(result.windowID == 42892)
    }

    @Test
    func anExplicitWindowIDIsNotChecked() throws {
        let result = try WindowTarget.findWindow(
            in: alertOverSheet, frontToBack: [8014, 8010, 7940], reachable: { _ in false }, windowID: 8014
        )
        #expect(result.windowID == 8014)
    }

    @Test
    func findWindowByAppFallsBackToWindowlessRunningApp() throws {
        // An app with no window (Dock, a menu-bar agent) resolves to the sentinel window 0.
        let dock = AppManager.RunningApp(
            pid: 7, name: "Dock", bundleID: "com.apple.dock", isRegular: false, isActive: false, isHidden: false
        )
        let result = try WindowTarget.findWindow(in: testWindows, runningApps: [dock], app: "Dock")
        #expect(result.windowID == 0 && result.pid == 7)
    }

    @Test
    func findWindowByAppFallsBackToTheWindowOwningApp() throws {
        // No standard window matches; of two same-named apps, the one owning a panel wins.
        let siri = [
            AppManager.RunningApp(
                pid: 8,
                name: "Siri",
                bundleID: nil,
                isRegular: false,
                isActive: false,
                isHidden: false
            ),
            AppManager.RunningApp(
                pid: 9,
                name: "Siri",
                bundleID: nil,
                isRegular: false,
                isActive: false,
                isHidden: false
            )
        ]
        let result = try WindowTarget.findWindow(in: testWindows, runningApps: siri, windowOwners: [9], app: "Siri")
        #expect(result.windowID == 0 && result.pid == 9)
    }

    @Test
    func findWindowByAppNotFound() {
        #expect(throws: ValidationError.self) {
            try WindowTarget.findWindow(in: testWindows, app: "NonExistent")
        }
    }

    @Test
    func findWindowByAppMultipleMatches() throws {
        // Finder has two windows: 300 (on-screen) and 301 (off-screen)
        let result = try WindowTarget.findWindow(in: testWindows, app: "Finder")
        #expect(result.windowID == 300) // First on-screen match
    }

    // MARK: - findWindow by pid Tests

    @Test
    func findWindowByPIDExists() throws {
        let result = try WindowTarget.findWindow(in: testWindows, pid: 2001)
        #expect(result.windowID == 200)
        #expect(result.pid == 2001)
    }

    @Test
    func findWindowByPIDPrefersOnScreen() throws {
        // Finder PID 3001 has two windows: 300 (on-screen) and 301 (off-screen)
        let result = try WindowTarget.findWindow(in: testWindows, pid: 3001)
        #expect(result.windowID == 300) // Should prefer on-screen
    }

    @Test
    func findWindowByPIDOffScreenFallback() throws {
        let offScreenWindows = [
            WindowInfo(
                windowID: 500,
                ownerName: "App",
                windowTitle: "Window",
                pid: 5001,
                frame: CGRect(x: 0, y: 0, width: 400, height: 300),
                isOnScreen: false
            )
        ]
        let result = try WindowTarget.findWindow(in: offScreenWindows, pid: 5001)
        #expect(result.windowID == 500)
    }

    @Test
    func findWindowByPIDNotFound() {
        #expect(throws: ValidationError.self) {
            try WindowTarget.findWindow(in: testWindows, pid: .max)
        }
    }

    @Test
    func findWindowByPIDMultipleWindows() throws {
        // Safari PID 1001 has windows 100 and 101
        let result = try WindowTarget.findWindow(in: testWindows, pid: 1001)
        #expect(result.windowID == 100) // First on-screen match
    }

    // MARK: - findWindow priority Tests

    @Test
    func findWindowPriorityWindowIDOverApp() throws {
        let result = try WindowTarget.findWindow(in: testWindows, windowID: 200, app: "Safari")
        #expect(result.windowID == 200) // windowID wins, not Safari
        #expect(result.pid == 2001)
    }

    @Test
    func findWindowPriorityWindowIDOverPID() throws {
        let result = try WindowTarget.findWindow(in: testWindows, windowID: 200, pid: 1001)
        #expect(result.windowID == 200)
        #expect(result.pid == 2001) // Not 1001
    }

    @Test
    func findWindowPriorityAppOverPID() throws {
        let result = try WindowTarget.findWindow(in: testWindows, app: "TextEdit", pid: 1001)
        #expect(result.windowID == 200) // TextEdit window
        #expect(result.pid == 2001) // Not 1001
    }

    // MARK: - findWindow error cases Tests

    @Test
    func findWindowNoParameters() {
        #expect(throws: ValidationError.self) {
            try WindowTarget.findWindow(in: testWindows)
        }
    }

    @Test
    func findWindowAllNil() {
        #expect(throws: ValidationError.self) {
            try WindowTarget.findWindow(in: testWindows, windowID: nil, app: nil, pid: nil)
        }
    }

    @Test
    func findWindowEmptyListWindowID() {
        #expect(throws: ValidationError.self) {
            try WindowTarget.findWindow(in: [], windowID: 100)
        }
    }

    @Test
    func findWindowEmptyListApp() {
        // findWindow falls back to scanning real running apps (findRunningPID), so the
        // name must not match any live process for the not-found error path to fire.
        #expect(throws: ValidationError.self) {
            try WindowTarget.findWindow(in: [], app: "NoSuchApp_ZZZ_unlikely_42")
        }
    }

    @Test
    func findWindowEmptyListPID() {
        // As above, no live process may match: macOS never gives out an ID this high.
        #expect(throws: ValidationError.self) {
            try WindowTarget.findWindow(in: [], pid: .max)
        }
    }

    // MARK: - Edge Cases

    @Test
    func findWindowAppSpecialChars() throws {
        let specialWindows = [
            WindowInfo(
                windowID: 600,
                ownerName: "App-Name.v2",
                windowTitle: "Test",
                pid: 6001,
                frame: CGRect(x: 0, y: 0, width: 400, height: 300),
                isOnScreen: true
            )
        ]
        let result = try WindowTarget.findWindow(in: specialWindows, app: "App-Name")
        #expect(result.windowID == 600)
    }

    @Test
    func findWindowSingleWindow() throws {
        let singleWindow = [testWindows[0]]
        let result = try WindowTarget.findWindow(in: singleWindow, windowID: 100)
        #expect(result.windowID == 100)
    }

    @Test
    func findWindowPreservesInfo() throws {
        let result = try WindowTarget.findWindow(in: testWindows, windowID: 200)
        #expect(result.windowID == 200)
        #expect(result.pid == 2001)
        // Resolved only contains windowID and pid, not full WindowInfo
    }

    @Test
    func findWindowAppSubstring() throws {
        let result = try WindowTarget.findWindow(in: testWindows, app: "Edit")
        #expect(result.windowID == 200) // TextEdit
    }
}
