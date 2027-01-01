import CoreGraphics
import Foundation
@testable import peek
import Testing

@Suite("RunStep Tests")
struct RunStepTests {
    private func plan(_ steps: String, target: String = #""app": "Demo""#) throws -> RunPlan {
        try RunPlan.decode(Data("{ \(target), \"steps\": [\(steps)] }".utf8))
    }

    private func step(_ json: String) throws -> RunStep {
        try #require(try plan(json).steps.first)
    }

    /// The message a plan is rejected with, or nil if it's accepted.
    private func rejection(_ steps: String, target: String = #""app": "Demo""#) -> String? {
        do {
            _ = try plan(steps, target: target)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Accepted

    @Test
    func decodesEveryKindInOrder() throws {
        let steps = try plan("""
        { "do": "expect", "title": "A" }, { "do": "press", "title": "A" }, { "do": "click", "x": 1, "y": 2 },
        { "do": "scroll", "x": 1, "y": 2, "delta_y": 30 }, { "do": "type", "text": "hi" },
        { "do": "key", "key": "return" }, { "do": "capture" }
        """).steps
        #expect(steps.map(\.kind) == [.expect, .press, .click, .scroll, .type, .key, .capture])
    }

    @Test
    func expectWaitsTwoSecondsForPresenceByDefault() throws {
        guard case let .expect(query, absent) = try step(#"{ "do": "expect", "title": "Save" }"#).action else {
            Issue.record("not an expect")
            return
        }
        #expect(query.timeout == 2)
        #expect(query.filter.title == "Save")
        #expect(!absent)
    }

    @Test
    func expectCanAskForTheFocusAlone() throws {
        guard case let .expect(query, _) = try step(#"{ "do": "expect", "focused": true }"#).action else {
            Issue.record("not an expect")
            return
        }
        #expect(query.filter.focused == true)
        #expect(query.description == "focused")

        let gone = #"{ "do": "expect", "title": "A", "focused": true, "absent": true }"#
        guard case let .expect(query, absent: true) = try step(gone).action else {
            Issue.record("absent was dropped")
            return
        }
        #expect(query.filter.focused == true)
    }

    @Test
    func clickOnAnElementKeepsItsOffsetAndOptions() throws {
        let json = """
        { "do": "click", "role": "Cell", "dx": 5, "dy": -3, "timeout": 7, "button": "Right", "count": 2,
          "modifiers": ["cmd", "shift"] }
        """
        guard case let .click(.element(query, dx, dy), click) = try step(json).action else {
            Issue.record("not a click on an element")
            return
        }
        #expect(query.filter.role == "Cell")
        #expect(query.timeout == 7)
        #expect((dx, dy) == (5, -3))
        #expect(click.button == .right)
        #expect(click.count == 2)
        #expect(click.flags == [.maskCommand, .maskShift])
    }

    @Test
    func onlyKeystrokesCanRequireFocus() throws {
        for (json, expected) in [(#""text": "a""#, false), (#""text": "a", "require_focus": true"#, true)] {
            guard case let .type(_, requireFocus) = try step(#"{ "do": "type", \#(json) }"#).action else {
                Issue.record("not a type step")
                return
            }
            #expect(requireFocus == expected)
        }
        guard case .key(_, _, _, requireFocus: true) =
            try step(#"{ "do": "key", "key": "a", "require_focus": true }"#).action else {
            Issue.record("the key step dropped require_focus")
            return
        }
        #expect(throws: PeekError.self) { try step(#"{ "do": "press", "title": "A", "require_focus": true }"#) }
    }

    @Test
    func onlyStepsThatActChangeTheUI() throws {
        #expect(try !step(#"{ "do": "expect", "title": "A" }"#).changesUI)
        #expect(try !step(#"{ "do": "capture" }"#).changesUI)
        #expect(try step(#"{ "do": "press", "title": "A" }"#).changesUI)
        #expect(try step(#"{ "do": "type", "text": "a" }"#).changesUI)
    }

    @Test(arguments: [#""app": "Demo""#, #""pid": 12"#, #""window_id": 34"#])
    func anyTargetIsEnough(target: String) {
        #expect(rejection(#"{ "do": "capture" }"#, target: target) == nil)
    }

    /// Targeting would silently pick one of them and drive that app.
    @Test(arguments: [#""app": "Demo", "pid": 12"#, #""pid": 12, "window_id": 34"#, #""app": "A", "window_id": 34"#])
    func moreThanOneTargetIsRejected(target: String) throws {
        #expect(try #require(rejection(#"{ "do": "capture" }"#, target: target)).contains("exactly one"))
    }

    @Test
    func aBadNumberNamesItsField() throws {
        let rejected = try #require(rejection(#"{ "do": "click", "x": 1.5, "y": 2 }"#))
        #expect(rejected.hasPrefix("Nothing was run. Step 1: click: x must be a whole number"))
        #expect(try #require(rejection(#"{ "do": "click", "x": 1, "y": 2, "count": 1e30 }"#))
            .contains("count is out of range"))
        #expect(rejection(#"{ "do": "click", "x": 1.0, "y": -2 }"#) == nil)
    }

    @Test
    func textThatIsNotJSONSaysWhere() {
        do {
            _ = try RunPlan.decode(Data(#"{ "app" "A" }"#.utf8))
            Issue.record("accepted")
        } catch {
            #expect(error.localizedDescription.contains("column"))
        }
    }

    // MARK: - Rejected

    @Test(arguments: [
        (#"{ "do": "prss", "title": "A" }"#, "Invalid do 'prss'"),
        (#"{ "title": "A" }"#, "Missing do"),
        (#"{ "do": "expect" }"#, "expect: needs role, title, value, desc or focused: true"),
        (#"{ "do": "expect", "focused": false }"#, "expect: needs role"),
        (#"{ "do": "press", "focused": true }"#, "unknown field 'focused'"),
        (#"{ "do": "click", "title": "A", "focused": true }"#, "unknown field 'focused'"),
        (#"{ "do": "scroll", "title": "A", "delta_y": 1, "focused": true }"#, "unknown field 'focused'"),
        (#"{ "do": "press", "timeout": 3 }"#, "timeout only applies to an element"),
        (#"{ "do": "press", "titel": "A" }"#, "unknown field 'titel'"),
        (#"{ "do": "press", "title": "A", "absent": true }"#, "unknown field 'absent'"),
        (#"{ "do": "press", "title": "" }"#, "title is empty"),
        (#"{ "do": "press", "title": 5 }"#, "title has the wrong type"),
        (#"{ "do": "press", "title": "A", "timeout": 0 }"#, "timeout must be above 0"),
        (#"{ "do": "press", "title": "A", "timeout": 121 }"#, "at most 120"),
        (#"{ "do": "click" }"#, "click: needs an element"),
        (#"{ "do": "click", "x": 1 }"#, "both x and y"),
        (#"{ "do": "click", "title": "A", "x": 1, "y": 2 }"#, "not both"),
        (#"{ "do": "click", "x": 1, "y": 2, "dx": 3 }"#, "dx and dy need an element"),
        (#"{ "do": "click", "x": 1, "y": 2, "count": 4 }"#, "count must be 1, 2 or 3"),
        (#"{ "do": "click", "x": 1, "y": 2, "modifiers": ["hyper"] }"#, "hyper"),
        (#"{ "do": "scroll", "x": 1, "y": 2 }"#, "needs delta_y or delta_x"),
        (#"{ "do": "type" }"#, "needs text"),
        (#"{ "do": "key", "key": "retrun" }"#, "unknown key 'retrun'")
    ])
    func rejectsABadStepAndNamesIt(bad: String, message: String) throws {
        let rejected = try #require(rejection(#"{ "do": "capture" }, \#(bad)"#))
        #expect(rejected.hasPrefix("Nothing was run. Step 2: "))
        #expect(rejected.contains(message), "\(rejected)")
    }

    @Test
    func rejectsABadPlan() throws {
        #expect(try #require(rejection("")).contains("no steps"))
        #expect(try #require(rejection(#"{ "do": "capture" }"#, target: #""pdi": 1"#)).contains("unknown field 'pdi'"))
        #expect(try #require(rejection(#"{ "do": "capture" }"#, target: #""app": """#)).contains("app is empty"))
        #expect(try #require(rejection(#"{ "do": "capture" }"#, target: #""pid": 1, "app": """#))
            .contains("app is empty"))
        #expect(try #require(rejection(#"{ "do": "capture" }"#, target: #""pid": 1.5"#))
            .contains("pid must be a whole number"))
        #expect(try #require(rejection(#"{ "do": "capture" }"#, target: #""window_id": -1"#))
            .contains("window_id is out of range"))
        #expect(throws: PeekError.self) { try RunPlan.decode(Data("not json".utf8)) }
        #expect(throws: PeekError.self) { try RunPlan.decode(Data(#"{ "app": "Demo" }"#.utf8)) }
    }
}
