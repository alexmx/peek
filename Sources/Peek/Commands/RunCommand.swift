import ArgumentParser
import Foundation

struct RunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run several UI steps in order, stopping at the first that fails",
        discussion: """
        Steps are JSON, from a file or stdin:
        
          { "app": "TextEdit", "steps": [
            { "do": "press",   "title": "New Document" },
            { "do": "expect",  "title": "Untitled", "timeout": 5 },
            { "do": "click",   "role": "TextArea" },
            { "do": "type",    "text": "Hello" },
            { "do": "key",     "key": "s", "modifiers": ["cmd"] },
            { "do": "expect",  "title": "Open", "absent": true },
            { "do": "capture", "output": "result.png" } ] }
        
        Target: exactly one of app, pid or window_id.
        expect, press: role, title, value, desc; timeout in seconds (default 2). expect takes \
        absent: true to wait until none of the app's windows has the element (background \
        tabs and windows on another Space can't be read; a window macOS lists but can't read, \
        such as an app's last window closed but kept, fails the step), and focused: true for the \
        element the app has focused, alone or with the others.
        click, scroll: an element as above, at its centre plus dx/dy, or x and y. click also takes \
        button, count and modifiers; scroll takes delta_y and delta_x. Scroll a ScrollArea, not its \
        content: the centre of long content is usually off screen.
        
        type, key: text, or key and modifiers; require_focus: true sends only if the app already \
        has the keyboard, without activating it.
        
        Exits 1 when a step fails, with a screenshot of the window at that point. Nothing \
        acts on the app after two minutes.
        """
    )

    @Argument(help: "JSON file with the steps (omit or use - for stdin)")
    var file: String?

    @Option(name: .long, help: "Output format")
    var format: OutputFormat = .default

    func run() async throws {
        let plan = try RunPlan.decode(readInput())
        let report = try await StepRunner.run(plan.steps, actions: .live(for: plan))
        try emit(report, as: format) { print(report.formatted) }
        if !report.ok { throw ExitCode.failure }
    }

    private func readInput() throws -> Data {
        guard let file, file != "-" else { return FileHandle.standardInput.readDataToEndOfFile() }
        return try Data(contentsOf: URL(fileURLWithPath: file))
    }
}
