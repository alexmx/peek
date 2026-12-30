@testable import peek
import Testing

@Suite("InteractionManager Tests")
struct InteractionManagerTests {
    // MARK: - distributeDelta

    /// The ease-in-out weight curve used by the smooth-scroll path (∝ t·(1−t)).
    private func easeWeights(_ steps: Int) -> [Double] {
        (1...steps).map { i in
            let t = (Double(i) - 0.5) / Double(steps)
            return t * (1 - t)
        }
    }

    @Test
    func sumsToTotal() {
        let totals: [Int32] = [1200, -600, 1, -1, 7, 999, -1000]
        let stepCounts = [2, 3, 5, 10, 30, 40, 100]
        for total in totals {
            for steps in stepCounts {
                let parts = InteractionManager.distributeDelta(total, across: easeWeights(steps))
                #expect(parts.count == steps)
                #expect(parts.reduce(0, +) == total)
            }
        }
    }

    @Test
    func zeroTotal() {
        let parts = InteractionManager.distributeDelta(0, across: easeWeights(10))
        #expect(parts.count == 10)
        #expect(parts.allSatisfy { $0 == 0 })
    }

    @Test
    func zeroWeights() {
        let parts = InteractionManager.distributeDelta(500, across: [0, 0, 0])
        #expect(parts == [0, 0, 0])
    }

    @Test
    func easeShape() throws {
        let parts = InteractionManager.distributeDelta(1000, across: easeWeights(10))
        // The first/last step move less than a middle step — that asymmetry is what
        // renders as accel/decel rather than a constant-velocity scroll.
        #expect(try #require(parts.first) < parts[parts.count / 2])
        #expect(try #require(parts.last) < parts[parts.count / 2])
        #expect(parts.reduce(0, +) == 1000)
    }

    @Test
    func singleStep() {
        let parts = InteractionManager.distributeDelta(742, across: [0.25])
        #expect(parts == [742])
    }

    // MARK: - scrollMode(forBundleID:)

    @Test
    func touchHostsScrollByDrag() {
        #expect(InteractionManager.scrollMode(forBundleID: "com.apple.dt.Devices") == .drag)
        #expect(InteractionManager.scrollMode(forBundleID: "com.apple.iphonesimulator") == .drag)
    }

    @Test
    func otherAppsScrollByWheel() {
        #expect(InteractionManager.scrollMode(forBundleID: "com.apple.TextEdit") == .wheel)
        #expect(InteractionManager.scrollMode(forBundleID: nil) == .wheel)
    }

    // MARK: - clampHoldMs

    @Test
    func holdWithinRangeIsUnchanged() {
        #expect(InteractionManager.clampHoldMs(0) == 0)
        #expect(InteractionManager.clampHoldMs(600) == 600)
        #expect(InteractionManager.clampHoldMs(5000) == 5000)
    }

    @Test
    func negativeHoldClampsToZero() {
        #expect(InteractionManager.clampHoldMs(-1) == 0)
    }

    // MARK: - Gesture limits

    @Test
    func gestureDurationIsCapped() {
        #expect(InteractionManager.clampDurationMs(-1) == 0)
        #expect(InteractionManager.clampDurationMs(1200) == 1200)
        #expect(InteractionManager.clampDurationMs(300_000) == 30000)
        #expect(InteractionManager.clampDurationMs(.max) == 30000)
    }

    @Test
    func gestureStepsAreCapped() {
        #expect(InteractionManager.clampSteps(0) == 1)
        #expect(InteractionManager.clampSteps(40) == 40)
        #expect(InteractionManager.clampSteps(1_000_000) == 3000)
    }

    // MARK: - Modifier keys

    typealias KeyEvent = InteractionManager.KeyEvent

    @Test
    func modifierPressesFollowHandOrderAndAccumulateFlags() {
        #expect(InteractionManager.modifierPresses(for: [.maskCommand, .maskShift]) == [
            KeyEvent(keyCode: 56, isDown: true, flags: .maskShift),
            KeyEvent(keyCode: 55, isDown: true, flags: [.maskShift, .maskCommand])
        ])
    }

    @Test
    func modifierReleasesReverseThePressesAndEndWithNoFlags() {
        #expect(InteractionManager.modifierReleases(for: [.maskCommand, .maskShift]) == [
            KeyEvent(keyCode: 55, isDown: false, flags: .maskShift),
            KeyEvent(keyCode: 56, isDown: false, flags: [])
        ])
    }

    @Test
    func noModifiersPostNoModifierEvents() {
        #expect(InteractionManager.modifierPresses(for: []).isEmpty)
        #expect(InteractionManager.modifierReleases(for: []).isEmpty)
    }

    @Test
    func shiftRunsGroupConsecutiveCapitals() {
        let runs = InteractionManager.shiftRuns("Hello WORLD")
        #expect(runs.map(\.shift) == [true, false, true])
        #expect(runs.map { String($0.characters) } == ["H", "ello ", "WORLD"])
    }

    @Test
    func emptyTextHasNoShiftRuns() {
        #expect(InteractionManager.shiftRuns("").isEmpty)
    }

    @Test
    func holdAboveCapClampsToMax() {
        #expect(InteractionManager.clampHoldMs(5001) == 5000)
        #expect(InteractionManager.clampHoldMs(60000) == 5000)
    }

    // MARK: - sendAction() Tests

    @Test
    func sendActionGoesOnPastUnconfirmedReplies() throws {
        var sent: [Int] = []
        let count = try InteractionManager.sendAction("Press", to: [1, 2, 3]) {
            sent.append($0)
            return $0 == 2 ? .accepted : .unconfirmed
        }
        #expect(sent == [1, 2, 3])
        #expect(count == 2)
    }

    @Test
    func sendActionSaysHowManyWereDoneBeforeAnError() {
        var sent: [Int] = []
        #expect {
            try InteractionManager.sendAction("Press", to: [1, 2, 3]) {
                sent.append($0)
                if $0 == 2 { throw PeekError.elementNotFound }
                return .unconfirmed
            }
        } throws: { error in
            let text = error.localizedDescription
            return text.contains("1 of 3 elements") && text.contains("Don't repeat")
                && text.contains("No matching element")
        }
        #expect(sent == [1, 2])
    }

    @Test
    func sendActionPassesOnAnErrorFromTheFirstElement() {
        #expect {
            try InteractionManager.sendAction("Press", to: [1, 2]) { _ in throw PeekError.elementNotFound }
        } throws: { error in
            guard case PeekError.elementNotFound = error else { return false }
            return true
        }
    }
}
