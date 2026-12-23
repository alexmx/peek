import AppKit

// A menu-bar app for `smoke.py`: no Dock icon, status items, and a panel that takes the
// keyboard while another app stays in front, as a launcher's or clipboard manager's does.
//
// Usage: PanelApp <log file> [number of status items]. SIGUSR1 opens the panel, SIGUSR2 closes
// it, and so does clicking a status item. The log gets "pid <n>" at launch, "window <id>" when
// the panel opens, "key <characters>" per key pressed and "click" per click in the panel.

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool {
        true
    }
}

@MainActor
final class PanelApp: NSObject, NSApplicationDelegate {
    private let log: FileHandle?
    private let itemCount: Int
    private var items: [NSStatusItem] = []
    private var panel: KeyPanel!
    private var signals: [any DispatchSourceSignal] = []

    init(logPath: String, itemCount: Int) {
        FileManager.default.createFile(atPath: logPath, contents: nil)
        self.log = FileHandle(forWritingAtPath: logPath)
        self.itemCount = itemCount
    }

    private func write(_ line: String) {
        log?.write(Data("\(line)\n".utf8))
    }

    func applicationDidFinishLaunching(_: Notification) {
        panel = KeyPanel(
            contentRect: NSRect(x: 380, y: 400, width: 300, height: 120), // Partly over SmokeApp's window.
            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.title = "Panel"
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let field = NSTextField(string: "")
        field.frame = NSRect(x: 20, y: 40, width: 260, height: 24)
        panel.contentView?.addSubview(field)
        panel.initialFirstResponder = field

        for number in 0..<itemCount {
            let item = NSStatusBar.system.statusItem(withLength: 24)
            item.button?.title = "P\(number + 1)"
            item.button?.target = self
            item.button?.action = #selector(toggle)
            items.append(item)
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.write("key \(event.characters ?? "")") }
            return event
        }
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window === self.panel { self.write("click") }
            }
            return event
        }
        onSignal(SIGUSR1) { $0.open() }
        onSignal(SIGUSR2) { $0.panel.orderOut(nil) }
        write("pid \(ProcessInfo.processInfo.processIdentifier)")
    }

    private func onSignal(_ number: Int32, _ action: @escaping @MainActor (PanelApp) -> Void) {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        }
        source.resume()
        signals.append(source)
    }

    private func open() {
        panel.makeKeyAndOrderFront(nil)
        write("window \(panel.windowNumber)")
    }

    @objc private func toggle() {
        if panel.isVisible { panel.orderOut(nil) } else { open() }
    }
}

MainActor.assumeIsolated {
    let arguments = CommandLine.arguments
    let app = PanelApp(
        logPath: arguments.count > 1 ? arguments[1] : "/dev/null",
        itemCount: arguments.count > 2 ? Int(arguments[2]) ?? 0 : 0
    )
    NSApplication.shared.delegate = app
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.run()
}
