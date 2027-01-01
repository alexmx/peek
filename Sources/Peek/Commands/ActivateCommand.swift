import ArgumentParser
import Foundation

struct ActivateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "activate",
        abstract: "Bring an app to the foreground and raise its window",
        discussion: """
        With a window ID, a background tab is selected first. Its tab is found by title, so when \
        another tab or window of the app has the same title, nothing is selected and it's an error.
        """
    )

    @OptionGroup var target: WindowTarget

    @Option(name: .long, help: "Output format")
    var format: OutputFormat = .default

    func run() async throws {
        let resolved = try await target.resolve()

        let result = try await InteractionManager.activate(pid: resolved.pid, windowID: resolved.windowID)

        try emit(result, as: format) {
            print("Activated \(result.app) (pid \(result.pid), window \(result.windowID))")
        }
    }
}
