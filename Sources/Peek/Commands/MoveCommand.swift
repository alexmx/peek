import ArgumentParser
import CoreGraphics
import Foundation

struct MoveCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "move",
        abstract: "Move the cursor (no click) — drives hover state, tooltips, cursor updates"
    )

    @OptionGroup var target: WindowTarget

    @Option(name: .long, parsing: .unconditional, help: "Destination X screen coordinate")
    var x: Int

    @Option(name: .long, parsing: .unconditional, help: "Destination Y screen coordinate")
    var y: Int

    @Option(
        name: .long,
        parsing: .unconditional,
        help: "Optional start X for smoothed motion (requires --from-y and --steps > 1)"
    )
    var fromX: Int?

    @Option(
        name: .long,
        parsing: .unconditional,
        help: "Optional start Y for smoothed motion (requires --from-x and --steps > 1)"
    )
    var fromY: Int?

    @Option(
        name: .long,
        help: "Number of intermediate moves between --from-* and --x/--y (default 1 = single jump, max 3000). Only used when --from-x/--from-y are set."
    )
    var steps: Int = 1

    @Option(
        name: .long,
        help: "Milliseconds to sleep after the final move so hover state can settle / be captured (max 30000). Default 0."
    )
    var dwellMs: Int = 0

    @Option(name: .long, help: "Output format")
    var format: OutputFormat = .default

    func run() async throws {
        try await target.activate()

        let clampedSteps = InteractionManager.clampSteps(steps)
        let clampedDwell = InteractionManager.clampDurationMs(dwellMs)

        await InteractionManager.move(
            fromX: fromX.map(Double.init),
            fromY: fromY.map(Double.init),
            toX: Double(x),
            toY: Double(y),
            steps: clampedSteps,
            dwellMs: clampedDwell
        )

        // Readbacks: OS-reported cursor position (verifies the synthetic event actually
        // landed at the window-server level) + the topmost AX element under that point
        // (verifies the caller is hovering what they intended).
        let (cursor, element, owner) = InteractionManager.cursorReadback()

        let result = MoveResult(
            x: x,
            y: y,
            fromX: fromX,
            fromY: fromY,
            steps: clampedSteps,
            dwellMs: Int(clampedDwell),
            cursor: cursor,
            element: element,
            owner: owner
        )
        try emit(result, as: format) {
            let cursorStr = cursor.map { " (cursor at \($0.x), \($0.y))" } ?? ""
            let ownerStr = owner.map { " in \($0.app ?? "pid") (\($0.pid))" } ?? ""
            let elementStr = element.map { " over \($0.role)\($0.title.map { " \"\($0)\"" } ?? "")\(ownerStr)" } ?? ""
            if let fx = fromX, let fy = fromY, clampedSteps > 1 {
                print(
                    "Moved from (\(fx), \(fy)) to (\(x), \(y)) in \(clampedSteps) steps, dwell \(clampedDwell)ms\(cursorStr)\(elementStr)"
                )
            } else {
                print("Moved to (\(x), \(y)), dwell \(clampedDwell)ms\(cursorStr)\(elementStr)")
            }
        }
    }
}
