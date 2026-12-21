@testable import peek
import Testing

@Suite("Turns Tests")
struct TurnsTests {
    /// peek_run calls share the keyboard, so they must not overlap.
    @Test
    func callersNeverOverlap() async throws {
        let turns = Turns()
        let log = Log()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<5 {
                group.addTask {
                    try await turns.withTurn {
                        await log.append("start \(index)")
                        try await Task.sleep(for: .milliseconds(10))
                        await log.append("end \(index)")
                    }
                }
            }
            try await group.waitForAll()
        }
        let entries = await log.entries
        #expect(entries.count == 10)
        for pair in stride(from: 0, to: entries.count, by: 2) {
            #expect(entries[pair].dropFirst(6) == entries[pair + 1].dropFirst(4))
        }
    }

    /// A run that throws must still let the next one go, or every later peek_run waits forever.
    @Test
    func aTurnThatThrowsStillPassesOn() async throws {
        let turns = Turns()
        await #expect(throws: PeekError.self) {
            try await turns.withTurn { throw PeekError.elementNotFound }
        }
        let next = Task { try await turns.withTurn { "next" } }
        let finished = Task {
            try await Task.sleep(for: .seconds(5))
            next.cancel()
        }
        #expect(try await next.value == "next")
        finished.cancel()
    }

    private actor Log {
        var entries: [String] = []
        func append(_ entry: String) {
            entries.append(entry)
        }
    }
}
