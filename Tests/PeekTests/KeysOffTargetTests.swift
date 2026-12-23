@testable import peek
import Testing

@Suite("Keys only go to the target app")
struct KeysOffTargetTests {
    private let front = ElementOwner(pid: 1, app: "Front", bundleID: nil)
    private let target = ElementOwner(pid: 2, app: "Target", bundleID: nil)

    private func message(target: ElementOwner?, front: ElementOwner?) throws -> String? {
        try #require(throws: PeekError.self) { try KeyDestination(target: target, front: front) }.errorDescription
    }

    /// Also the case where activation failed because only the window order was unconfirmed.
    @Test
    func targetInFront() throws {
        #expect(try KeyDestination(target: front, front: front).front == front)
    }

    @Test
    func anotherAppInFront() throws {
        let message = try #require(try message(target: target, front: front))
        #expect(message.contains("'Front' (pid 1) is in front, not the target 'Target' (pid 2)"))
    }

    @Test
    func nothingKnownInFront() throws {
        let message = try #require(try message(target: target, front: nil))
        #expect(message.contains("no app is in front, not the target 'Target' (pid 2)"))
    }

    @Test
    func noTarget() throws {
        #expect(try KeyDestination(target: nil, front: front).front == front)
        #expect(try KeyDestination(target: nil, front: nil).front == nil)
    }
}
