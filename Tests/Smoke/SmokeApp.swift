import AppKit
import SwiftUI

// The app `smoke.py` drives with `peek run`. Each button sets up one scenario. It has no
// menus, so a keystroke that reaches it by mistake can't close or quit anything.
//
// Usage: SmokeApp <log file> [floating]. With `floating` its window floats above normal ones, as a
// small utility's does. The log gets "pid <n>" at launch, "pressed <n>" per press of
// Count, "removed" when the sheet's alert is confirmed, "chose <window|sheet|alert>" per press of
// the "Choose…" button there, "vanished <n>" per press of a Vanish button and "key <characters>"
// per key pressed,
// so the script can tell what actually happened.

/// 3000 characters of text without an accessibility value: it can only be read by range, as
/// some SwiftUI text can.
final class RangedText: NSView {
    private let text = String(String(repeating: "ranged ", count: 429).prefix(3000)) as NSString

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityNumberOfCharacters() -> Int { text.length }
    override func accessibilityString(for range: NSRange) -> String? { text.substring(with: range) }
}

@MainActor
final class SmokeApp: NSObject, NSApplicationDelegate {
    private let log: FileHandle?
    private var window: NSWindow!
    private var extraWindows: [NSWindow] = []
    private var sheet: NSWindow?
    private let status = NSTextField(labelWithString: "Idle")
    private let field = NSTextField(string: "")
    private var presses = 0

    init(logPath: String) {
        FileManager.default.createFile(atPath: logPath, contents: nil)
        self.log = FileHandle(forWritingAtPath: logPath)
    }

    private func write(_ line: String) {
        log?.write(Data("\(line)\n".utf8))
    }

    func applicationDidFinishLaunching(_: Notification) {
        window = makeWindow(title: "SmokeApp", x: 120)
        if CommandLine.arguments.contains("floating") { window.level = .floating }
        let buttons: [(String, Selector)] = [
            ("Count", #selector(count)), ("Show Later", #selector(showLater)),
            ("Remove Me", #selector(removeMe(_:))), ("Open Window", #selector(openWindow)),
            ("Open Tab", #selector(openTab)), ("Freeze", #selector(freeze)),
            ("Quit Soon", #selector(quitSoon)), ("Close Me", #selector(closeMe)),
            ("Round 2", #selector(count)), ("Round 20", #selector(count)),
            ("Add Slow", #selector(addSlow)), ("Open Sheet", #selector(openSheet))
        ]
        for (index, (title, action)) in buttons.enumerated() {
            add(title, y: 410 - index * 36, action)
        }

        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseInWindow))
        choose.frame = NSRect(x: 240, y: 20, width: 160, height: 26)
        window.contentView?.addSubview(choose)

        status.frame = NSRect(x: 240, y: 410, width: 160, height: 24)
        field.frame = NSRect(x: 240, y: 370, width: 160, height: 24)
        let scroll = NSScrollView(frame: NSRect(x: 240, y: 60, width: 160, height: 280))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.bounds)
        text.string = (1...300).map { "Line \($0)" }.joined(separator: "\n")
        text.isEditable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        scroll.documentView = text
        text.sizeToFit()
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.status.stringValue = scroll.contentView.bounds.minY > 50 ? "Scrolled" : "Top"
            }
        }
        for view in [status, field, scroll] {
            window.contentView?.addSubview(view)
        }

        // Last, so its text editor isn't the window's first scroll area.
        let vanishing = NSHostingView(rootView: VanishingButtons { [weak self] in self?.write("vanished \($0)") })
        vanishing.frame = NSRect(x: 200, y: 342, width: 220, height: 26)
        window.contentView?.addSubview(vanishing)

        window.contentView?.addSubview(RangedText(frame: NSRect(x: 405, y: 20, width: 10, height: 10)))

        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.write("key \(event.characters ?? "")") }
            return event
        }

        write("pid \(ProcessInfo.processInfo.processIdentifier)")
        window.makeKeyAndOrderFront(nil)
        field.nextKeyView = text // Where Tab goes. Showing the window resets it.
        NSApp.activate()
    }

    private func makeWindow(title: String, x: Int) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: x, y: 260, width: 420, height: 450),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.tabbingMode = .preferred
        return window
    }

    private func add(_ title: String, y: Int, _ action: Selector) {
        let button = NSButton(title: title, target: self, action: action)
        button.frame = NSRect(x: 20, y: y, width: 200, height: 26)
        window.contentView?.addSubview(button)
    }

    @objc private func count() {
        presses += 1
        status.stringValue = "Pressed \(presses)"
        write("pressed \(presses)")
    }

    @objc private func showLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            self.add("Late Button", y: 20, #selector(self.count))
        }
    }

    @objc private func removeMe(_ sender: NSButton) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { sender.removeFromSuperview() }
    }

    @objc private func openWindow() {
        let other = makeWindow(title: "Second", x: 160)
        other.tabbingMode = .disallowed
        let label = NSTextField(labelWithString: "In the second window")
        label.frame = NSRect(x: 20, y: 400, width: 300, height: 24)
        let close = NSButton(title: "Close Second", target: self, action: #selector(closeSecond))
        close.frame = NSRect(x: 20, y: 360, width: 200, height: 26)
        other.contentView?.addSubview(label)
        other.contentView?.addSubview(close)
        extraWindows.append(other)
        other.makeKeyAndOrderFront(nil)
    }

    /// Opens a tab in front of the main window, which becomes a background tab.
    @objc private func openTab() {
        let tab = makeWindow(title: "Tab", x: 120)
        // Looks like the window's own tabs to accessibility: the selected one has the window's
        // title, as in a settings window, and another has the main window's.
        let inside = NSTabView(frame: NSRect(x: 20, y: 200, width: 380, height: 200))
        for label in ["Tab", "SmokeApp", "Inside"] {
            let item = NSTabViewItem(identifier: label)
            item.label = label
            inside.addTabViewItem(item)
        }
        tab.contentView?.addSubview(inside)
        let buttons: [(String, Selector)] = [
            ("Open Twin Tab", #selector(openTwinTab)), ("Slow Switch", #selector(slowSwitch)),
            ("Tab When Active", #selector(tabWhenActive))
        ]
        for (index, (title, action)) in buttons.enumerated() {
            let button = NSButton(title: title, target: self, action: action)
            button.frame = NSRect(x: 20, y: 20 + index * 36, width: 200, height: 26)
            tab.contentView?.addSubview(button)
        }
        extraWindows.append(tab)
        window.addTabbedWindow(tab, ordered: .above)
        tab.makeKeyAndOrderFront(nil)
    }

    /// Adds a background tab with the main window's title.
    @objc private func openTwinTab() {
        let twin = makeWindow(title: window.title, x: 120)
        extraWindows.append(twin)
        window.addTabbedWindow(twin, ordered: .above)
    }

    /// Makes the app busy for 3.5s when the main window's tab is next selected.
    @objc private func slowSwitch() {
        once(NSWindow.didBecomeKeyNotification, from: window) { Thread.sleep(forTimeInterval: 3.5) }
    }

    /// Opens and hides a window "Later", which becomes a background tab when the app is next
    /// activated. Until then no tab shows it, as with a tab on another Space.
    @objc private func tabWhenActive() {
        let later = makeWindow(title: "Later", x: 120)
        later.tabbingMode = .disallowed
        extraWindows.append(later)
        later.orderFront(nil)
        later.orderOut(nil)
        once(NSApplication.didBecomeActiveNotification, from: NSApp) { [weak self] in
            later.tabbingMode = .preferred
            self?.extraWindows.first?.addTabbedWindow(later, ordered: .above)
        }
    }

    private func once(_ name: Notification.Name, from sender: AnyObject, _ body: @escaping @MainActor () -> Void) {
        var observer: NSObjectProtocol?
        observer = NotificationCenter.default.addObserver(forName: name, object: sender, queue: .main) { _ in
            MainActor.assumeIsolated {
                observer.map(NotificationCenter.default.removeObserver)
                observer = nil
                body()
            }
        }
    }

    @objc private func freeze() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { sleep(30) }
    }

    @objc private func quitSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }

    @objc private func closeMe() {
        window.close()
    }

    @objc private func closeSecond() {
        extraWindows.first { $0.title == "Second" }?.close()
    }

    /// Opens a sheet whose "Remove Item…" button opens an alert sheet on it: an alert in a sheet,
    /// as an edit sheet asks to confirm a removal. The sheet's button also contains "Remove".
    /// The window, the sheet and the alert each have a "Choose…" button.
    @objc private func openSheet() {
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 200), styleMask: [.titled], backing: .buffered,
            defer: false
        )
        let remove = NSButton(title: "Remove Item…", target: self, action: #selector(confirmRemoval))
        remove.frame = NSRect(x: 20, y: 20, width: 150, height: 26)
        sheet.contentView?.addSubview(remove)
        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseInSheet))
        choose.frame = NSRect(x: 190, y: 20, width: 150, height: 26)
        sheet.contentView?.addSubview(choose)
        let finish = NSButton(title: "Finish Soon", target: self, action: #selector(finishSoon))
        finish.frame = NSRect(x: 20, y: 60, width: 150, height: 26)
        sheet.contentView?.addSubview(finish)
        self.sheet = sheet
        window.beginSheet(sheet)
    }

    /// Closes the sheet after 1s, as when its work is done, and shows "Late Button" in the window
    /// 1s after that.
    @objc private func finishSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if let sheet = self.sheet { self.window.endSheet(sheet) }
            self.showLater()
        }
    }

    @objc private func chooseInWindow() {
        write("chose window")
    }

    @objc private func chooseInSheet() {
        write("chose sheet")
    }

    @objc private func confirmRemoval() {
        guard let sheet else { return }
        let alert = NSAlert()
        alert.messageText = "Remove the item?"
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Choose…")
        alert.beginSheetModal(for: sheet) { response in
            if response == .alertThirdButtonReturn { self.write("chose alert") }
            guard response == .alertFirstButtonReturn else { return }
            self.write("removed")
            self.window.endSheet(sheet)
        }
    }

    /// Adds, last in the window, a button whose label takes 2s to read.
    @objc private func addSlow() {
        let slow = SlowButton(title: "Slow", target: nil, action: nil)
        slow.frame = NSRect(x: 240, y: 20, width: 100, height: 26)
        window.contentView?.addSubview(slow)
    }
}

/// Two buttons that each leave the window when pressed, next to a text editor: SwiftUI then
/// answers the press with a general failure, though it ran. Without the editor it doesn't.
struct VanishingButtons: View {
    let pressed: (Int) -> Void
    @State private var gone: Set<Int> = []
    @State private var text = ""

    var body: some View {
        HStack {
            TextEditor(text: $text).frame(width: 12)
            ForEach([1, 2], id: \.self) { number in
                if gone.contains(number) {
                    Text("Gone \(number)")
                } else {
                    Button("Vanish \(number)") {
                        gone.insert(number)
                        pressed(number)
                    }
                }
            }
        }
    }
}

/// A button that takes 2s to tell accessibility its title, like an app busy drawing a large view.
final class SlowButton: NSButton {
    override func accessibilityTitle() -> String? {
        Thread.sleep(forTimeInterval: 2)
        return "Slow"
    }
}

MainActor.assumeIsolated {
    let arguments = CommandLine.arguments
    let app = SmokeApp(logPath: arguments.count > 1 ? arguments[1] : "/dev/null")
    NSApplication.shared.delegate = app
    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.run()
}
