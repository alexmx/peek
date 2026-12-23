import AppKit

// Results of the input commands, shared by the CLI (`--format json`) and the MCP tools.

struct ClickResult: Encodable {
    let x: Int
    let y: Int
    let count: Int
    let button: String
    let modifiers: [String]
    /// Press hold in ms; omitted for a normal click.
    let holdMs: Int?
}

struct DragResult: Encodable {
    let fromX: Int
    let fromY: Int
    let toX: Int
    let toY: Int
}

struct MoveResult: Encodable {
    let x: Int
    let y: Int
    let fromX: Int?
    let fromY: Int?
    let steps: Int
    let dwellMs: Int
    let cursor: InteractionManager.CursorPoint?
    let element: AXNode?
    /// The process owning `element` — the `--pid` to read UI no window listing names, like
    /// the macOS 27 Spotlight panel (Siri AI.app).
    let owner: ElementOwner?
}

struct ScrollResult: Encodable {
    let x: Int
    let y: Int
    let deltaX: Int
    let deltaY: Int
    let mode: InteractionManager.ScrollMode
}

struct TypeResult: Encodable {
    let characters: Int
    /// The app that had the keyboard; see `KeyboardFocus.receiver`.
    let sentTo: ElementOwner?
}

struct KeyResult: Encodable {
    let key: String
    let modifiers: [String]
    let keyCode: Int
    /// The app that had the keyboard; see `KeyboardFocus.receiver`.
    let sentTo: ElementOwner?
}

struct ElementOwner: Encodable, Equatable {
    let pid: pid_t
    let app: String?
    let bundleID: String?
}

extension ElementOwner {
    /// Name and bundle ID are fixed for a process's lifetime, so this is safe off the main
    /// actor (unlike `AppManager.runningApps`); both are nil once the process exits.
    init(pid: pid_t) {
        let app = AppManager.application(pid: pid)
        self.init(pid: pid, app: app?.localizedName, bundleID: app?.bundleIdentifier)
    }

    init(_ app: NSRunningApplication) {
        self.init(pid: app.processIdentifier, app: app.localizedName, bundleID: app.bundleIdentifier)
    }

    /// "'Notes' (pid 123)", for messages.
    var label: String {
        app.map { "'\($0)' (pid \(pid))" } ?? "pid \(pid)"
    }
}
