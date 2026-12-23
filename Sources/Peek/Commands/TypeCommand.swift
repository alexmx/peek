import ArgumentParser
import Foundation

struct TypeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "type",
        abstract: "Type text via keyboard events"
    )

    @OptionGroup var target: WindowTarget

    @Option(name: .long, help: "The text to type")
    var text: String

    @Option(
        name: .long,
        help: "Per-character delay in milliseconds (default: 5). Bump to 10-20 if a lazy text field drops or duplicates characters."
    )
    var delayMs: UInt32 = 5

    @Flag(
        name: .long,
        help: "Send only if the target already has the keyboard; never activate it. For a panel that takes keys while another app stays in front."
    )
    var requireFocus = false

    @Option(name: .long, help: "Output format")
    var format: OutputFormat = .default

    func run() async throws {
        let destination = try await target.prepareForKeys(requireFocus: requireFocus)

        try await InteractionManager.type(text: text, delayMs: delayMs, into: destination.target)

        try emit(TypeResult(characters: text.count, sentTo: destination.receiver), as: format) {
            print("Typed \(text.count) character(s) into \(destination.receiver?.label ?? "an unknown app")")
        }
    }
}
