import ArgumentParser
import CoreGraphics
import Foundation

struct WindowCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tree",
        abstract: "Inspect the accessibility tree of a window"
    )

    @OptionGroup var target: WindowTarget

    @Option(name: .long, help: "Maximum tree depth to traverse")
    var depth: Int?

    @Option(name: .long, help: "Output format")
    var format: OutputFormat = .default

    func run() async throws {
        let resolved = try await target.resolve()

        let tree = try AccessibilityManager.inspect(pid: resolved.pid, windowID: resolved.windowID, maxDepth: depth)

        try emit(tree, as: format) {
            print(tree.formattedTree)
        }
    }
}
