import ArgumentParser
import CoreGraphics
import Foundation

struct AppsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apps",
        abstract: "List running applications and their windows"
    )

    @Option(name: .long, help: "Filter by app name (case-insensitive substring)")
    var app: String?

    @Flag(
        name: .long,
        help: "Include non-standard windows (menu-bar panels, status items, small utility windows) and the accessory apps that own them; each window reports its layer"
    )
    var includePanels = false

    @Option(name: .long, help: "Output format")
    var format: OutputFormat = .default

    func run() async throws {
        let listing = try await AppManager.listing(named: app, includePanels: includePanels)
        try emit(listing.apps, as: format) {
            printAppList(listing)
        }
        // JSON and TOON output is only the list, so the note goes beside it.
        if format != .default, let note = listing.note {
            FileHandle.standardError.write(Data("\(note)\n".utf8))
        }
    }

    private func printAppList(_ listing: AppManager.Listing) {
        let apps = listing.apps
        if apps.isEmpty {
            print(listing.note ?? "No applications found.")
            return
        }

        for (index, app) in apps.enumerated() {
            var header = "\(app.name) (\(app.pid))"
            if let bundle = app.bundleID { header += "  \(bundle)" }
            if app.isActive { header += "  [active]" }
            if app.isHidden { header += "  [hidden]" }
            print(header)

            if app.windows.isEmpty {
                print("  (no windows)")
            } else {
                for w in app.windows {
                    let title = w.title.isEmpty ? "(untitled)" : w.title
                    let id = "\(w.windowID)".padding(toLength: 8, withPad: " ", startingAt: 0)
                    let ttl = String(title.prefix(30)).padding(toLength: 31, withPad: " ", startingAt: 0)
                    let frame = "(\(w.frame.x), \(w.frame.y)) \(w.frame.width)x\(w.frame.height)"
                    let onScreen = w.isOnScreen ? "" : "  [offscreen]"
                    let layer = w.layer == 0 ? "" : "  [layer \(w.layer)]"
                    print("  \(id)\(ttl)\(frame)\(onScreen)\(layer)")
                }
            }

            if index < apps.count - 1 { print("") }
        }

        let windowCount = apps.reduce(0) { $0 + $1.windows.count }
        print("\n\(apps.count) app(s), \(windowCount) window(s).")
    }
}
