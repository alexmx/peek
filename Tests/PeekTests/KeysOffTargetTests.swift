@testable import peek
import Testing

@Suite("Keys only go to the target app")
struct KeysOffTargetTests {
    private let front = ElementOwner(pid: 1, app: "Front", bundleID: nil)
    private let target = ElementOwner(pid: 2, app: "Target", bundleID: nil)

    private func message(target: ElementOwner?, receiver: ElementOwner?) throws -> String? {
        try #require(throws: PeekError.self) { try KeyDestination(target: target, receiver: receiver) }.errorDescription
    }

    /// Also the case where activation failed because only the window order was unconfirmed.
    @Test
    func targetHasTheKeyboard() throws {
        #expect(try KeyDestination(target: front, receiver: front).receiver == front)
    }

    @Test
    func anotherAppHasTheKeyboard() throws {
        let message = try #require(try message(target: target, receiver: front))
        #expect(message.contains("'Front' (pid 1) has the keyboard, not the target 'Target' (pid 2)"))
    }

    @Test
    func nothingKnownToHaveTheKeyboard() throws {
        let message = try #require(try message(target: target, receiver: nil))
        #expect(message.contains("no app has the keyboard, not the target 'Target' (pid 2)"))
    }

    @Test
    func noTarget() throws {
        #expect(try KeyDestination(target: nil, receiver: front).receiver == front)
        #expect(try KeyDestination(target: nil, receiver: nil).receiver == nil)
    }
}
