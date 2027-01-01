import ApplicationServices
import ArgumentParser
import CoreGraphics
import Foundation
@testable import peek
import Testing

@Suite("StepRunner Tests")
struct StepRunnerTests {
    /// A pretend app: what's on screen, and a log of what the runner did to it.
    private final class FakeApp {
        var log: [String] = []
        var nodes: [AXNode] = []
        /// Runs before each look at the screen, with the number of looks so far.
        var onLook: (Int) throws -> Void = { _ in }
        /// Replaces the search for an element that should be gone.
        var findAnywhere: ((Int) throws -> AXNode?)?
        var onAct: () async throws -> Void = {}
        var pressReply = AXBridge.ActionReply.accepted
        var captureError: (any Error)?
        private var looks = 0
        /// The title of what was last found, which a press acts on.
        private var pressable = ""

        func show(_ titles: String...) {
            nodes = titles.map(FakeApp.button)
        }

        static func button(_ title: String) -> AXNode {
            AXNode(
                role: "Button", title: title, value: nil, description: nil, enabled: true,
                frame: AXNode.FrameInfo(CGRect(x: 100, y: 200, width: 40, height: 20)), children: []
            )
        }

        private func look(_ filter: ElementFilter) throws -> RunActions.Found? {
            looks += 1
            try onLook(looks)
            let matches = nodes.filter(filter.matches)
            guard let first = matches.first else { return nil }
            pressable = first.title ?? ""
            return RunActions.Found(
                node: first, element: AXUIElementCreateApplication(1),
                alsoMatched: matches.dropFirst().compactMap(\.label)
            )
        }

        private func act(_ entry: String) async throws {
            log.append(entry)
            try await onAct()
        }

        var actions: RunActions {
            RunActions(
                find: { filter, _ in try self.look(filter) },
                press: { _ in
                    try await self.act("press \(self.pressable)")
                    return self.pressReply
                },
                findInAnyWindow: { filter, _ in
                    self.looks += 1
                    if let findAnywhere = self.findAnywhere { return try findAnywhere(self.looks) }
                    return self.nodes.first(where: filter.matches)
                },
                click: { x, y, _ in try await self.act("click \(x),\(y)") },
                scroll: { x, y, dx, dy in try await self.act("scroll \(x),\(y) by \(dx),\(dy)") },
                type: { text, focused in try await self.act("type \(text)" + (focused ? " if focused" : "")) },
                key: { code, _, focused in try await self.act("key \(code)" + (focused ? " if focused" : "")) },
                capture: { output, label in
                    self.log.append("capture \(label)")
                    if let error = self.captureError { throw error }
                    return output ?? "/tmp/\(label).png"
                },
                settle: { self.log.append("settle") },
                elements: { self.nodes }
            )
        }
    }

    private func steps(_ json: String) throws -> [RunStep] {
        try RunPlan.decode(Data("{ \"app\": \"Demo\", \"steps\": [\(json)] }".utf8)).steps
    }

    private func run(_ app: FakeApp, _ json: String, limit: TimeInterval = 60) async throws -> RunReport {
        try await StepRunner.run(steps(json), limit: limit, actions: app.actions)
    }

    // MARK: - Order and stopping

    @Test
    func keystrokesPassOnWhetherTheyRequireFocus() async throws {
        let app = FakeApp()
        _ = try await run(app, """
        { "do": "type", "text": "hi", "require_focus": true }, { "do": "key", "key": "return", "require_focus": true },
        { "do": "type", "text": "hi" }
        """)
        #expect(app.log.filter { $0 != "settle" } == ["type hi if focused", "key 36 if focused", "type hi"])
    }

    @Test
    func runsStepsInOrderAndSettlesOnlyAfterOnesThatAct() async throws {
        let app = FakeApp()
        app.show("Save")
        let report = try await run(app, """
        { "do": "press", "title": "Save" }, { "do": "expect", "title": "Save" },
        { "do": "click", "title": "Save", "dx": 5, "dy": -5 },
        { "do": "scroll", "x": 1, "y": 2, "delta_y": 30 }, { "do": "type", "text": "hi" },
        { "do": "key", "key": "return" }, { "do": "capture", "output": "a.png" }
        """)
        #expect(report.ok)
        #expect(report.failure == nil)
        #expect(app.log == [
            "press Save", "settle", "click 125,205", "settle", "scroll 1,2 by 0,30", "settle",
            "type hi", "settle", "key 36", "settle", "capture step7"
        ])
        #expect(report.steps.allSatisfy { $0.status == .ok })
        #expect(report.steps.last?.capture == "a.png")
    }

    @Test
    func anUnconfirmedPressGoesOnAndSaysSo() async throws {
        let app = FakeApp()
        app.show("Save")
        app.pressReply = .unconfirmed
        let report = try await run(app, """
        { "do": "press", "title": "Save" }, { "do": "expect", "title": "Saved", "timeout": 0.05 }
        """)
        #expect(report.steps.map(\.status) == [.ok, .failed])
        #expect(report.steps[0].detail?.contains("may have worked") == true)
        #expect(report.failure?.step == 2)
    }

    @Test
    func stopsAtTheFirstFailureAndTouchesNothingAfterIt() async throws {
        let app = FakeApp()
        app.show("Save", "Unrelated")
        let report = try await run(app, """
        { "do": "press", "title": "Save" }, { "do": "press", "title": "Saved", "timeout": 0.05 },
        { "do": "click", "x": 1, "y": 2 }, { "do": "type", "text": "hi" }
        """)
        #expect(!report.ok)
        #expect(report.steps.map(\.status) == [.ok, .failed, .notRun, .notRun])
        #expect(report.steps.map(\.step) == [1, 2, 3, 4])
        #expect(app.log == ["press Save", "settle", "capture step2_failed"])

        let failure = try #require(report.failure)
        #expect(failure.step == 2)
        #expect(failure.reason == .elementNotFound)
        #expect(failure.lookedFor == #"title "Saved""#)
        #expect(failure.similar == [LabelSimilarity.Suggestion(role: "Button", field: .title, text: "Save")])
        #expect(failure.screenshot == "/tmp/step2_failed.png")
        #expect(report.formatted.hasPrefix("FAILED at step 2: element not found."))
        #expect(report.formatted.contains(#"similar on screen: Button title "Save""#))
    }

    @Test
    func aFailedScreenshotKeepsTheOriginalFailure() async throws {
        let app = FakeApp()
        app.captureError = PeekError.noCapturableWindow
        let failure = try #require(try await run(app, #"{ "do": "expect", "title": "A", "timeout": 0.05 }"#).failure)
        #expect(failure.reason == .elementNotFound)
        #expect(failure.screenshot == nil)
        #expect(failure.screenshotError == PeekError.noCapturableWindow.localizedDescription)
    }

    @Test
    func targetingErrorsKeepTheirMessage() async throws {
        let app = FakeApp()
        app.onAct = { throw ValidationError("No window") }
        app.captureError = ValidationError("No window either")
        let failure = try #require(try await run(app, #"{ "do": "type", "text": "a" }"#).failure)
        #expect(failure.message == "No window")
        #expect(failure.screenshotError == "No window either")
    }

    @Test
    func anActionThatThrowsFailsItsStepOnce() async throws {
        let app = FakeApp()
        app.show("Save")
        app.onAct = { throw PeekError.noCapturableWindow }
        let report = try await run(app, #"{ "do": "press", "title": "Save" }, { "do": "capture" }"#)
        #expect(report.failure?.reason == .error)
        #expect(app.log == ["press Save", "capture step1_failed"])
    }

    // MARK: - Waiting

    @Test(arguments: [
        #"{ "do": "expect", "title": "Late", "timeout": 30 }"#,
        #"{ "do": "press", "title": "Late", "timeout": 30 }"#,
        #"{ "do": "click", "title": "Late", "timeout": 30 }"#,
        #"{ "do": "scroll", "title": "Late", "delta_y": 1, "timeout": 30 }"#
    ])
    func waitsForAnElementThatAppearsLate(step: String) async throws {
        let app = FakeApp()
        app.onLook = { looks in
            if looks == 2 { throw PeekError.appNotResponding(1, "Demo") }
            if looks == 3 { app.show("Late") }
        }
        let report = try await run(app, step)
        #expect(report.ok, "\(report.formatted)")
        let acted = app.log.filter { $0 != "settle" }
        #expect(acted.count == (step.contains("expect") ? 0 : 1), "\(acted)")
    }

    @Test
    func reportsWhyAnElementWasNotFound() async throws {
        func reason(_ error: PeekError) async throws -> RunReport.Reason? {
            let app = FakeApp()
            app.onLook = { _ in throw error }
            return try await run(app, #"{ "do": "expect", "title": "A", "timeout": 0.05 }"#).failure?.reason
        }
        #expect(try await reason(.appNotResponding(1, "Demo")) == .appNotResponding)
        #expect(try await reason(.timeout("read accessibility tree", 2)) == .unreadable)
        #expect(try await reason(.windowNotFound(1)) == .error)
    }

    @Test
    func namesTheOtherElementsThatMatched() async throws {
        let app = FakeApp()
        app.show("Round 2", "Round 20")
        let report = try await run(app, #"{ "do": "expect", "title": "Round 2" }"#)
        #expect(report.steps.first?.detail == #"Button "Round 2" (one of 2 matches; others: "Round 20")"#)
    }

    /// The first thing a reader takes in: did it pass, and if not, which step and why.
    @Test
    func aReportSumsUpTheOutcomeInOneLine() async throws {
        let failed = try await run(FakeApp(), #"{ "do": "expect", "title": "A", "timeout": 0.05 }"#)
        #expect(failed.summary == "FAILED at step 1: element not found. Nothing matched within 0.05s.")
        #expect(failed.formatted.hasPrefix(failed.summary + "\n"))

        let app = FakeApp()
        app.show("A")
        #expect(try await run(app, #"{ "do": "expect", "title": "A" }"#).summary == "OK, 1 step(s)")
    }

    // MARK: - Focused

    /// The label is there, so "nothing matched" alone would read as a contradiction.
    @Test
    func aMissingFocusSaysWhereItIs() async throws {
        let app = FakeApp()
        app.show("Name", "Email")
        let step = #"{ "do": "expect", "title": "Name", "focused": true, "timeout": 0.05 }"#
        let nowhere = try #require(try await run(app, step).failure)
        #expect(nowhere.reason == .elementNotFound)
        #expect(nowhere.message.hasSuffix("peek found no focused element in the window."))

        app.nodes[1].focused = true
        #expect(try await run(app, step).failure?.message.hasSuffix(#"The focus is on Button "Email"."#) == true)

        app.nodes[1].focused = false
        app.nodes[0].focused = true
        #expect(try await run(app, step).ok)
    }

    /// What earlier steps saw says nothing about the focus since, only about the label.
    @Test
    func losingTheFocusDoesNotDoubtTheLabel() async throws {
        let app = FakeApp()
        app.show("Name")
        func detail(_ filter: String) async throws -> String? {
            let gone = #"{ "do": "expect", \#(filter), "focused": true, "absent": true }"#
            return try await run(app, #"{ "do": "press", "title": "Name" }, \#(gone)"#).steps.last?.detail
        }
        #expect(try await detail(#""title": "Name""#)?.contains("spelling") == false)
        #expect(try await detail(#""title": "Nmae""#)?.contains("spelling") == true)

        let alone = #"{ "do": "expect", "focused": true, "absent": true }"#
        #expect(try await run(app, alone).steps.last?.detail?.contains("spelling") == false)
    }

    // MARK: - Absent

    private let absent = #"{ "do": "expect", "title": "Sheet", "absent": true, "timeout": 0.05 }"#

    @Test
    func absentPassesOnceTheElementIsGone() async throws {
        let app = FakeApp()
        app.show("Sheet")
        app.onAct = { app.nodes = [] }
        let report = try await run(app, #"{ "do": "press", "title": "Sheet" }, \#(absent)"#)
        #expect(report.ok)
        #expect(report.steps.last?.detail == #"title "Sheet" is gone"#)
    }

    @Test
    func absentSaysWhenTheLabelWasNeverSeen() async throws {
        let report = try await run(FakeApp(), absent)
        #expect(report.ok)
        #expect(try #require(report.steps.first?.detail).contains("never matched earlier"))
    }

    @Test
    func absentDoesNotPassByAccident() async throws {
        func reason(_ findAnywhere: @escaping (Int) throws -> AXNode?) async throws -> RunReport.Reason? {
            let app = FakeApp()
            app.findAnywhere = findAnywhere
            return try await run(app, absent).failure?.reason
        }
        #expect(try await reason { _ in FakeApp.button("Sheet") } == .stillPresent)
        #expect(try await reason { _ in throw PeekError.elementNotResponding } == .unreadable)
        #expect(try await reason { _ in throw PeekError.appNotResponding(1, "Demo") } == .appNotResponding)
        #expect(try await reason { _ in throw PeekError.appQuit(1) } == .error)
    }

    /// A sheet that animates out is seen by the step itself, never by an earlier one.
    @Test
    func absentDoesNotDoubtALabelItSawGo() async throws {
        let app = FakeApp()
        app.findAnywhere = { looks in looks == 1 ? FakeApp.button("Sheet") : nil }
        let report = try await run(app, #"{ "do": "expect", "title": "Sheet", "absent": true }"#)
        #expect(report.steps.first?.detail == #"title "Sheet" is gone"#)
    }

    // MARK: - Time limit and cancellation

    @Test
    func nothingStartsAfterTheTimeLimitAndFinishedStepsAreReported() async throws {
        let app = FakeApp()
        app.onAct = { try await Delay.seconds(0.2) }
        let report = try await run(app, """
        { "do": "click", "x": 1, "y": 1 }, { "do": "click", "x": 2, "y": 2 }, { "do": "click", "x": 3, "y": 3 }
        """, limit: 0.1)
        #expect(report.failure?.reason == .timeLimit)
        #expect(report.failure?.step == 2)
        #expect(report.steps.map(\.status) == [.ok, .notRun, .notRun])
        #expect(app.log == ["click 1,1", "settle", "capture step2_failed"])
    }

    @Test
    func theTimeLimitCutsAWaitShortAndSaysSo() async throws {
        let start = ContinuousClock.now
        let report = try await run(FakeApp(), #"{ "do": "expect", "title": "A", "timeout": 60 }"#, limit: 0.1)
        #expect(report.failure?.reason == .timeLimit)
        #expect(start.duration(to: .now) < .seconds(30))
    }

    @Test
    func theTimeLimitCutsAnAbsenceWaitShortAndSaysSo() async throws {
        let app = FakeApp()
        app.show("Sheet")
        let report = try await run(
            app,
            #"{ "do": "expect", "title": "Sheet", "absent": true, "timeout": 60 }"#,
            limit: 0.1
        )
        #expect(report.failure?.reason == .timeLimit)
    }

    /// Finding an element takes as long as the app's tree does, so the limit can pass
    /// meanwhile.
    @Test(arguments: [
        #"{ "do": "press", "title": "Save" }"#,
        #"{ "do": "click", "title": "Save" }"#,
        #"{ "do": "scroll", "title": "Save", "delta_y": 5 }"#
    ])
    func nothingActsWhenTheTimeLimitPassesWhileFinding(step: String) async throws {
        let app = FakeApp()
        app.show("Save")
        app.onLook = { _ in Delay.blockingMilliseconds(200) }
        let report = try await run(app, step, limit: 0.1)
        #expect(report.failure?.reason == .timeLimit)
        #expect(app.log == ["capture step1_failed"])
    }

    @Test
    func nothingActsWhenCancelledWhileFinding() async throws {
        let (reason, log) = try await Task {
            let app = FakeApp()
            app.show("Save")
            app.onLook = { _ in withUnsafeCurrentTask { $0?.cancel() } }
            let json = #"{ "app": "Demo", "steps": [{ "do": "press", "title": "Save" }] }"#
            let report = try await StepRunner.run(RunPlan.decode(Data(json.utf8)).steps, actions: app.actions)
            return (report.failure?.reason, app.log)
        }.value
        #expect(reason == .cancelled)
        #expect(log.isEmpty)
    }

    @Test
    func cancellingStopsBeforeTheNextStep() async throws {
        let (reason, log) = try await Task {
            let app = FakeApp()
            app.onAct = { withUnsafeCurrentTask { $0?.cancel() } }
            let json = #"{ "app": "Demo", "steps": [{ "do": "type", "text": "a" }, { "do": "type", "text": "b" }] }"#
            let steps = try RunPlan.decode(Data(json.utf8)).steps
            let report = await StepRunner.run(steps, actions: app.actions)
            return (report.failure?.reason, app.log)
        }.value
        #expect(reason == .cancelled)
        #expect(log == ["type a", "settle"])
    }
}
