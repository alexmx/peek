import ApplicationServices
import Foundation
@testable import peek
import Testing

@Suite("PeekError Tests")
struct PeekErrorTests {
    // MARK: - Error Description Tests

    @Test
    func windowNotFoundDescription() {
        let error = PeekError.windowNotFound(12345)
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains("12345") == true)
        #expect(description?.contains("window") == true)
        #expect(description?.contains("peek apps") == true)
    }

    @Test
    func accessibilityNotTrustedDescription() {
        let error = PeekError.accessibilityNotTrusted
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains("Accessibility") == true)
        #expect(description?.contains("permission") == true)
        #expect(description?.contains("System Settings") == true)
    }

    @Test
    func windowNotAccessibleDescription() throws {
        let description = try #require(PeekError.windowNotAccessible(103).errorDescription)
        #expect(description.contains("103"))
        #expect(description.contains("background tab"))
        #expect(description.contains("peek_activate"))
    }

    @Test(arguments: [PeekError.NotBroughtForwardReason.noTab, .sameTitle("Notes"), .tabPressed])
    func failedActivationDoesNotSuggestActivating(reason: PeekError.NotBroughtForwardReason) throws {
        let description = try #require(PeekError.windowNotBroughtForward(103, reason).errorDescription)
        #expect(description.contains("103"))
        #expect(!description.contains("activate"))
    }

    @Test
    func failedToWriteDescription() {
        let testPath = "/tmp/test.png"
        let error = PeekError.failedToWrite(testPath)
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains(testPath) == true)
        #expect(description?.contains("Failed to write") == true)
    }

    @Test
    func elementNotFoundDescription() {
        let error = PeekError.elementNotFound
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains("element") == true)
        #expect(description?.contains("found") == true)
    }

    @Test
    func actionFailedDescription() {
        let error = PeekError.actionFailed("Press", .actionUnsupported)
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains("Press") == true)
        #expect(description?.contains("action") == true)
        #expect(description?.contains("not supported") == true)
    }

    @Test
    func actionUnconfirmedSaysToCheckBeforeRepeating() throws {
        let one = try #require(PeekError.actionUnconfirmed("Press").errorDescription)
        #expect(one.contains("may have worked"))
        #expect(one.contains("Don't repeat"))
        #expect(!one.contains("different action"))
        #expect(!one.contains(" of "))
        let several = PeekError.actionUnconfirmed("Press", count: 1, total: 3).errorDescription
        #expect(several?.contains("1 of 3 elements") == true)
        #expect(!one.contains("couldn't be read"))
        let unreadable = PeekError.actionUnconfirmed("Press", unreadable: "The app has quit.").errorDescription
        #expect(unreadable?.contains("may have worked") == true)
        #expect(unreadable?.hasSuffix("couldn't be read: The app has quit.") == true)
    }

    @Test
    func actionFailedDifferentErrors() {
        let testCases: [(String, AXError, String)] = [
            ("Press", .actionUnsupported, "not supported"),
            ("Confirm", .cannotComplete, "cannot complete"),
            ("ShowMenu", .invalidUIElement, "invalid"),
            ("Raise", .attributeUnsupported, "unsupported")
        ]

        for (action, axError, expectedFragment) in testCases {
            let error = PeekError.actionFailed(action, axError)
            let description = error.errorDescription
            #expect(description != nil)
            #expect(description?.contains(action) == true)
            #expect(description?.localizedCaseInsensitiveContains(expectedFragment) == true)
        }
    }

    @Test
    func noMenuBarDescription() {
        let error = PeekError.noMenuBar(54321)
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains("54321") == true)
        #expect(description?.contains("menu bar") == true)
    }

    @Test
    func menuItemNotFoundDescription() {
        let error = PeekError.menuItemNotFound("File > Open")
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains("File > Open") == true)
        #expect(description?.contains("menu item") == true)
    }

    @Test
    func screenCaptureNotGrantedDescription() {
        let error = PeekError.screenCaptureNotGranted
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains("Screen Recording") == true)
        #expect(description?.contains("permission") == true)
        #expect(description?.contains("System Settings") == true)
    }

    @Test
    func invalidCropRegionDescription() {
        let error = PeekError.invalidCropRegion
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains("Crop") == true)
        #expect(description?.contains("outside") == true)
        #expect(description?.contains("bounds") == true)
    }

    @Test
    func captureFailedDescription() {
        let error = PeekError.captureFailed
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.localizedCaseInsensitiveContains("capture") == true)
        #expect(description?.contains("peek apps") == true)
    }

    @Test
    func noCapturableWindowDescription() {
        let error = PeekError.noCapturableWindow
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains("no standard windows") == true)
        #expect(description?.contains("--include-panels") == true)
        #expect(description?.contains("window ID") == true)
    }

    @Test
    func encodingFailedDescription() {
        let error = PeekError.encodingFailed
        let description = error.errorDescription
        #expect(description != nil)
        #expect(description?.contains("encode") == true)
        #expect(description?.contains("JSON") == true)
    }

    @Test
    func activationFailedDescription() throws {
        let error = PeekError.activationFailed(54321, "TestApp")
        let description = try #require(error.errorDescription)
        #expect(description.contains("TestApp"))
        #expect(description.contains("54321"))
        #expect(description.localizedCaseInsensitiveContains("foreground"))
        #expect(description.contains("Dock"))
    }

    @Test
    func unsupportedActionWithSupported() throws {
        let error = PeekError.unsupportedAction("AXShowMenu", supported: ["AXPress", "AXConfirm"])
        let description = try #require(error.errorDescription)
        #expect(description.contains("AXShowMenu"))
        #expect(description.contains("AXPress"))
        #expect(description.contains("AXConfirm"))
        #expect(description.localizedCaseInsensitiveContains("not supported"))
    }

    @Test
    func unsupportedActionWithEmpty() throws {
        let error = PeekError.unsupportedAction("AXPress", supported: [])
        let description = try #require(error.errorDescription)
        #expect(description.contains("AXPress"))
        #expect(description.localizedCaseInsensitiveContains("no ax actions"))
        #expect(description.contains("peek_click"))
    }

    @Test
    func timeoutDescription() throws {
        let error = PeekError.timeout("peek_find", 20)
        let description = try #require(error.errorDescription)
        #expect(description.contains("peek_find"))
        #expect(description.contains("20"))
        #expect(description.localizedCaseInsensitiveContains("timed out"))
        #expect(description.localizedCaseInsensitiveContains("retry") || description
            .localizedCaseInsensitiveContains("depth"))
    }

    @Test
    func appNotRespondingDescription() throws {
        let error = PeekError.appNotResponding(42, "TestApp")
        let description = try #require(error.errorDescription)
        #expect(description.contains("TestApp"))
        #expect(description.contains("42"))
        #expect(description.localizedCaseInsensitiveContains("responding"))
    }

    /// Reported as a plain failure, the action would get repeated.
    @Test
    func actionNotVerifiedSaysTheActionWasPerformed() throws {
        let description = try #require(PeekError.actionNotVerified("Press", "app is frozen").errorDescription)
        #expect(description.contains("'Press' was performed"))
        #expect(description.contains("Don't repeat"))
        #expect(description.contains("app is frozen"))
    }

    @Test
    func windowHiddenDescription() throws {
        let error = PeekError.windowHidden(42)
        let description = try #require(error.errorDescription)
        #expect(description.contains("42"))
        #expect(description.localizedCaseInsensitiveContains("hidden"))
        #expect(description.localizedCaseInsensitiveContains("off-screen"))
        #expect(description.contains("peek_activate"))
    }

    @Test
    func appNotFoundDescription() throws {
        let error = PeekError.appNotFound("NoSuchApp")
        let description = try #require(error.errorDescription)
        #expect(description.contains("NoSuchApp"))
        #expect(description.contains("bundle_id"))
        #expect(description.localizedCaseInsensitiveContains("name"))
        #expect(description.contains(".app"))
    }

    @Test
    func launchFailedDescription() throws {
        let error = PeekError.launchFailed("TestApp", "process exited")
        let description = try #require(error.errorDescription)
        #expect(description.contains("TestApp"))
        #expect(description.contains("process exited"))
    }

    // MARK: - All Errors Have Descriptions

    @Test
    func allErrorsHaveDescriptions() {
        let errors: [PeekError] = [
            .windowNotFound(123),
            .accessibilityNotTrusted,
            .windowNotAccessible(1),
            .windowNotBroughtForward(1, .noTab),
            .appNotResponding(1, "XYZ"),
            .elementNotResponding,
            .actionNotVerified("Press", "oops"),
            .failedToWrite("/tmp/test"),
            .elementNotFound,
            .actionFailed("Press", .actionUnsupported),
            .noMenuBar(999),
            .menuItemNotFound("Test"),
            .screenCaptureNotGranted,
            .invalidCropRegion,
            .captureFailed,
            .encodingFailed,
            .activationFailed(123, "TestApp"),
            .keysOffTarget(target: ElementOwner(pid: 123, app: "TestApp", bundleID: nil), receiver: nil),
            .keyboardOwnerUnknown,
            .windowNotFocused(9, target: ElementOwner(pid: 123, app: nil, bundleID: nil), focused: nil),
            .typingInterrupted(typed: 1, of: 2, target: ElementOwner(pid: 123, app: nil, bundleID: nil), receiver: nil),
            .unsupportedAction("AXShowMenu", supported: ["AXPress"]),
            .timeout("peek_tree", 20),
            .windowHidden(99),
            .appNotFound("XYZ"),
            .launchFailed("XYZ", "oops")
        ]

        for error in errors {
            let description = error.errorDescription
            #expect(description != nil, "Error \(error) should have a description")
            #expect(description?.isEmpty == false, "Error \(error) description should not be empty")
        }
    }

    // MARK: - Error Context

    @Test
    func permissionErrorsMentionSystemSettings() throws {
        let permissionErrors: [PeekError] = [
            .accessibilityNotTrusted,
            .screenCaptureNotGranted
        ]

        for error in permissionErrors {
            let description = try #require(error.errorDescription)
            #expect(description.contains("System Settings"), "Permission error should mention System Settings")
            #expect(description.contains("Privacy"), "Permission error should mention Privacy")
        }
    }

    @Test
    func errorMessagesProvideGuidance() throws {
        let testCases: [(PeekError, String)] = [
            (.windowNotFound(123), "peek apps"),
            (.accessibilityNotTrusted, "System Settings"),
            (.screenCaptureNotGranted, "System Settings"),
            (.captureFailed, "peek apps"),
            (.actionFailed("Press", .actionUnsupported), "different action")
        ]

        for (error, expectedGuidance) in testCases {
            let description = try #require(error.errorDescription)
            #expect(
                description.contains(expectedGuidance),
                "Error \(error) should provide guidance: '\(expectedGuidance)'"
            )
        }
    }

    @Test
    func noTextContentDescription() throws {
        let description = try #require(PeekError.noTextContent.errorDescription)
        #expect(description.contains("readable text"))
        #expect(description.contains("AXStringForRange"))
    }

    @Test
    func substringNotFoundDescription() throws {
        let description = try #require(PeekError.substringNotFound("Submit").errorDescription)
        #expect(description.contains("Submit"))
        #expect(description.contains("not found"))
        #expect(description.contains("case-sensitive"))
    }

    @Test
    func coordinateOffTargetDescription() throws {
        let error = PeekError.coordinateOffTarget(
            x: 100, y: 490, target: "CodeChat", targetWindow: nil, actual: "Ghostty", actualWindow: 7
        )
        let description = try #require(error.errorDescription)
        #expect(description.contains("(100, 490)"))
        #expect(description.contains("CodeChat"))
        #expect(description.contains("Ghostty"))
        #expect(description.contains("window_id"))
    }

    @Test
    func coordinateOffTargetTellsAnAppsWindowsApart() throws {
        let error = PeekError.coordinateOffTarget(
            x: 1, y: 2, target: "Ark", targetWindow: 7940, actual: "Ark", actualWindow: 7943
        )
        let description = try #require(error.errorDescription)
        #expect(description.contains("over 'Ark' (window 7943), not the target 'Ark' (window 7940)"))
        #expect(!description.contains("window_id"))
    }

    @Test
    func coordinateOffTargetOverNoWindow() throws {
        let error = PeekError.coordinateOffTarget(
            x: 1, y: 2, target: "Ark", targetWindow: nil, actual: nil, actualWindow: nil
        )
        #expect(try #require(error.errorDescription).contains("is over no window, not the target 'Ark'."))
    }

    @Test
    func noExtrasMenuBarPointsAtMenuBarAgent() throws {
        let description = try #require(PeekError.noExtrasMenuBar(631).errorDescription)
        #expect(description.contains("631"))
        #expect(description.contains("MenuBarAgent"))
    }
}
