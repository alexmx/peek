import ApplicationServices
import CoreGraphics
import Foundation

enum PeekError: LocalizedError {
    case windowNotFound(CGWindowID)
    case accessibilityNotTrusted
    case windowNotAccessible(CGWindowID)
    /// Activation couldn't bring a window accessibility doesn't reach to the front.
    case windowNotBroughtForward(CGWindowID, NotBroughtForwardReason)
    case appNotResponding(pid_t, String)
    case elementNotResponding
    case appQuit(pid_t)
    case invalidRun(String)
    case invalidStep(Int, String)
    case failedToWrite(String)
    case elementNotFound
    case noTextContent
    case substringNotFound(String)
    /// `actual` is the app the point is over, nil when there is no window there.
    case coordinateOffTarget(
        x: Int, y: Int, target: String, targetWindow: CGWindowID?, actual: String?, actualWindow: CGWindowID?
    )
    case actionFailed(String, AXError)
    /// The app answered with a general failure for `count` of the `total` elements acted on.
    /// `unreadable` says why the result couldn't be read, when that was tried.
    case actionUnconfirmed(String, count: Int = 1, total: Int = 1, unreadable: String? = nil)
    /// Acting on several elements failed after the first `done` of them.
    case actionStopped(String, done: Int, total: Int, reason: String)
    case actionNotVerified(String, String)
    case noMenuBar(pid_t)
    case noExtrasMenuBar(pid_t)
    case menuItemNotFound(String)
    case screenCaptureNotGranted
    case screenCaptureStale
    case invalidCropRegion
    case captureFailed
    case noCapturableWindow
    case encodingFailed
    case activationFailed(pid_t, String)
    case keysOffTarget(target: ElementOwner, receiver: ElementOwner?)
    case typingInterrupted(typed: Int, of: Int, target: ElementOwner, receiver: ElementOwner?)
    case keyboardOwnerUnknown
    case windowNotFocused(CGWindowID, target: ElementOwner, focused: CGWindowID?)
    case unsupportedAction(String, supported: [String])
    case timeout(String, TimeInterval)
    case windowHidden(CGWindowID)
    case appNotFound(String)
    case launchFailed(String, String)
    case invalidArgument(name: String, value: String, valid: [String])

    enum NotBroughtForwardReason {
        /// No window tab matches the window's title, so it's probably not a background tab.
        case noTab
        /// Another tab or unreachable window has this title too. No tab was pressed.
        case sameTitle(String)
        /// The tab with its title was pressed, and the window still didn't appear.
        case tabPressed
    }

    private static func windowSuffix(_ id: CGWindowID?) -> String {
        id.map { " (window \($0))" } ?? ""
    }

    var errorDescription: String? {
        switch self {
        case .windowNotFound(let id):
            "No window found with ID \(id). Run 'peek apps' to see available windows."
        case .accessibilityNotTrusted:
            "Accessibility permission not granted. Enable it in System Settings > Privacy & Security > Accessibility."
        case .windowNotAccessible(let id):
            "Window \(id) isn't reachable through accessibility — it's likely a background tab, minimized, or on another Space. Bring it to the front (select its tab, or peek_activate it), then retry."
        case .windowNotBroughtForward(let id, .noTab):
            "Window \(id) couldn't be brought to the front: accessibility doesn't reach it, and no window tab could be matched to it by title. It may be on another Space, closed but kept by its app, or a tab named differently from its window. Switch to its Space, select its tab, or reopen it from the app's Window menu, then retry."
        case .windowNotBroughtForward(let id, .sameTitle(let title)):
            "Window \(id) couldn't be brought to the front: another of the app's tabs or windows has the same title, '\(title)', and tabs can only be told apart by title. No tab was selected. Select the right one yourself (peek_find with role RadioButton lists the tabs, peek_click selects one), then retry."
        case .windowNotBroughtForward(let id, .tabPressed):
            "Window \(id) couldn't be brought to the front: the tab with its title was pressed, but the window didn't appear. Check which tab is in front with peek_capture before retrying."
        case .appNotResponding(let pid, let name):
            "'\(name)' (pid \(pid)) isn't responding to accessibility requests. It may be frozen or busy — wait a moment and retry. If it works normally otherwise, it may not support accessibility: use peek_capture and coordinate clicks instead."
        case .elementNotResponding:
            "The app is running, but the element being read didn't answer. Wait a moment and retry."
        case .appQuit(let pid):
            "The app (pid \(pid)) has quit."
        case .invalidRun(let reason):
            "Nothing was run. \(reason)"
        case .invalidStep(let number, let reason):
            "Nothing was run. Step \(number): \(reason)"
        case .failedToWrite(let path):
            "Failed to write to \(path)"
        case .elementNotFound:
            "No matching element found."
        case .noTextContent:
            "Matched element exposes no readable text (AXNumberOfCharacters/AXStringForRange unsupported)."
        case .substringNotFound(let needle):
            "Substring '\(needle)' not found in the matched element's text (case-sensitive; whitespace comes from AX, not the rendered layout)."
        case .coordinateOffTarget(let x, let y, let target, let targetWindow, let actual, let actualWindow):
            "Coordinate (\(x), \(y)) is over \(actual.map { "'\($0)'\(Self.windowSuffix(actualWindow))" } ?? "no window"), not the target '\(target)'\(Self.windowSuffix(targetWindow)). The target window is occluded or the coordinates are stale — re-read frames with peek_find\(targetWindow == nil ? ", or pass window_id to disambiguate" : "")."
        case .actionFailed(let action, let error):
            "Action '\(action)' failed: \(error.label). Try a different action for this element role."
        case .actionUnconfirmed(let action, let count, let total, let unreadable):
            "The app answered '\(action)' with a general failure\(total > 1 ? " for \(count) of \(total) elements" : ""), but it may have worked. Don't repeat it before checking the current state with peek_find or peek_capture.\(unreadable.map { " The result couldn't be read: \($0)" } ?? "")"
        case .actionStopped(let action, let done, let total, let reason):
            "'\(action)' was sent to \(done) of \(total) elements, then failed on the next. Don't repeat it before checking the current state with peek_find or peek_capture. Reason: \(reason)"
        case .actionNotVerified(let action, let reason):
            "'\(action)' was performed, but the result couldn't be read. Don't repeat it before checking the current state with peek_find or peek_capture. Reason: \(reason)"
        case .noMenuBar(let pid):
            "No menu bar found for process \(pid)."
        case .noExtrasMenuBar(let pid):
            "No status-item (menu bar extra) menu found for process \(pid). The app may expose no NSStatusItem, or its status item uses a custom view with no accessibility — locate it visually and drive it with coordinate clicks. On macOS 27 the system extras (Wi-Fi, Sound, Clock, Control Center) belong to MenuBarAgent — target it with --app MenuBarAgent."
        case .menuItemNotFound(let title):
            "No enabled menu item matching '\(title)' found. Items hidden via NSMenuItem.isHidden=true (e.g. Safari's per-tab ⌘1-9) are filtered out by macOS Accessibility and won't appear here — if you know the shortcut, send it directly with peek_key."
        case .screenCaptureNotGranted:
            "Screen Recording permission not granted. Enable it in System Settings > Privacy & Security > Screen Recording."
        case .screenCaptureStale:
            "Screen Recording permission appears stale: macOS reports it granted but capturing returns nothing. This commonly happens after the host app (e.g. Claude Code) updates, since macOS ties the grant to the app's code signature. Fix without a reboot: toggle the host app off/on under System Settings > Privacy & Security > Screen Recording, or run 'tccutil reset ScreenCapture' and re-grant, then restart the host app."
        case .invalidCropRegion:
            "Crop region is outside the window bounds."
        case .captureFailed:
            "Could not capture the window. It may have moved off-screen or to another Space, been minimized, or closed since it was last listed — re-check with 'peek apps' (off-screen windows show isOnScreen=false), then peek_activate and retry."
        case .noCapturableWindow:
            "The app has no standard windows to capture, and no open panel that accessibility reaches (if one is open, check 'peek doctor', or retry when the app isn't busy). If it's a menu-bar app, open its panel once, list it with 'peek apps --include-panels' (MCP: include_panels=true), and capture by explicit window ID — panels stay capturable by ID even after they dismiss."
        case .encodingFailed:
            "Failed to encode result as JSON."
        case .activationFailed(let pid, let name):
            "Failed to bring '\(name)' (pid \(pid)) to the foreground. macOS may have denied the activation request; try clicking the app's Dock icon and retrying."
        case .keysOffTarget(let target, let receiver):
            "No keys were sent: \(receiver?.label ?? "no app") has the keyboard, not the target \(target.label). Close whatever holds the keyboard, or click in the target, then retry."
        case .typingInterrupted(let typed, let total, let target, let receiver):
            "Stopped after \(typed) of \(total) characters: \(receiver?.label ?? "no app") took the keyboard from \(target.label)\(typed == 0 ? "." : ", and may have got the last one. Check what the text field holds before typing the rest.")"
        case .keyboardOwnerUnknown:
            "No keys were sent: macOS doesn't say which app has the keyboard, so focus can't be required. Retry without requiring it to activate the target instead."
        case .windowNotFocused(let id, let target, let focused):
            "No keys were sent: \(target.label) has the keyboard, but in \(focused.map { "window \($0)" } ?? "no window peek can identify"), not window \(id)."
        case .unsupportedAction(let action, let supported):
            if supported.isEmpty {
                "Action '\(action)' is not supported on this element. The element exposes no AX actions — pick a different element or use peek_click on its coordinates."
            } else {
                "Action '\(action)' is not supported on this element. Supported actions: \(supported.joined(separator: ", "))."
            }
        case .timeout(let op, let seconds):
            "Operation '\(op)' timed out after \(String(format: "%.1f", seconds))s. The target app may be unresponsive or the accessibility tree may be very large; try a narrower read (role/title filters, a lower depth, a menu path) or retry."
        case .windowHidden(let id):
            "Window \(id) cannot be captured because it's off-screen or its app is hidden. Call peek_activate first, then retry the capture."
        case .appNotFound(let identifier):
            "Could not locate an app matching '\(identifier)'. Provide a valid bundle_id (e.g. com.apple.calculator), an exact name (e.g. 'Calculator'), or an absolute .app path."
        case .launchFailed(let name, let reason):
            "Failed to launch or terminate '\(name)': \(reason)."
        case .invalidArgument(let name, let value, let valid):
            "Invalid \(name) '\(value)'. Valid values: \(valid.joined(separator: ", "))."
        }
    }
}
