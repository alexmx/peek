import ArgumentParser
import Foundation

struct MenuCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "menu",
        abstract: "Inspect the menu bar structure of an application"
    )

    @OptionGroup var target: WindowTarget

    @Option(
        name: .long,
        help: "Click a menu item by title (case-insensitive substring, exact match preferred) or full path ('File > Open Recent > Clear Menu'). Combine with --path to scope the search."
    )
    var click: String?

    @Option(name: .long, help: "Search for menu items by title (case-insensitive substring)")
    var find: String?

    @Option(
        name: .long,
        help: "Return only the submenu at this path (e.g. 'Debug' or 'Edit > Find'). With --click, scopes the click to this submenu."
    )
    var path: String?

    @Flag(
        name: .long,
        help: "Operate on the status-item (menu bar extra) bar instead of the main menu bar. Lists where each item is, or that it's hidden. --click leaves the item's app active; for a click like a user's, use `peek click` at the item's centre, without --app or --pid."
    )
    var extras = false

    @Option(name: .long, help: "Output format")
    var format: OutputFormat = .default

    struct ClickResult: Encodable {
        let title: String
        let path: String
    }

    func run() async throws {
        let pid = try await target.resolvePID()

        if let click {
            let clicked = try await MenuBarManager.clickMenuItem(pid: pid, title: click, path: path, extras: extras)
            try emit(ClickResult(title: clicked.title, path: clicked.path), as: format) {
                print("Clicked menu item: \(clicked.path)")
            }
            return
        }

        if let find {
            let items = try MenuBarManager.findMenuItems(pid: pid, title: find, extras: extras)
            try emit(items, as: format) {
                for item in items {
                    var line = item.title
                    if !item.enabled { line += "  (disabled)" }
                    if let shortcut = item.shortcut { line += "  \(shortcut)" }
                    if let frame = item.frame { line += "  \(frame.text)" }
                    if item.visible == false { line += "  (hidden)" }
                    if let path = item.path { line += "  [\(path)]" }
                    print(line)
                }
                print("\n\(items.count) item(s) found.")
            }
            return
        }

        let tree: MenuNode = if let path {
            try MenuBarManager.menuSubtree(pid: pid, path: path, extras: extras)
        } else {
            try MenuBarManager.menuBar(pid: pid, extras: extras)
        }

        try emit(tree, as: format) {
            tree.textLines().forEach { print($0) }
        }
    }
}
