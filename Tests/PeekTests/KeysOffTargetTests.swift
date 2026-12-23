@testable import peek
import Testing

@Suite("Keys only go to the target app")
struct KeysOffTargetTests {
    private let front = ElementOwner(pid: 1, app: "Front", bundleID: nil)

    /// Also the case where activation failed because only the window order was unconfirmed.
    @Test
    func targetInFront() throws {
        try WindowTarget.checkKeysReach((pid: 1, name: "Front"), front: front)
    }

    @Test
    func anotherAppInFront() throws {
        let error = try #require(throws: PeekError.self) {
            try WindowTarget.checkKeysReach((pid: 2, name: "Target"), front: front)
        }
        let message = try #require(error.errorDescription)
        #expect(message.contains("'Front' (pid 1) is in front, not the target 'Target' (pid 2)"))
    }

    @Test
    func nothingKnownInFront() {
        #expect(throws: PeekError.self) {
            try WindowTarget.checkKeysReach((pid: 2, name: "Target"), front: nil)
        }
    }

    @Test
    func noTarget() throws {
        try WindowTarget.checkKeysReach(nil, front: front)
        try WindowTarget.checkKeysReach(nil, front: nil)
    }
}
