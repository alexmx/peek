import ApplicationServices
import ArgumentParser
import CoreGraphics
import Foundation

/// What a run does to the app. Closures, so the runner's order, stopping and waiting can be
/// tested without one; `live` is the real thing.
struct RunActions {
    /// A matched element, and the labels of the other elements the filter matched.
    struct Found {
        let node: AXNode
        let element: AXUIElement
        var alsoMatched: [String] = []
    }

    /// Look for an element in the app's front window; nil when it isn't there.
    var find: (ElementFilter, AXDeadline) async throws -> Found?
    var press: (AXUIElement) async throws -> AXBridge.ActionReply
    /// Look for an element in all the app's windows, to see that it has gone (see
    /// `AccessibilityManager.findInAnyWindow`).
    var findInAnyWindow: (ElementFilter, AXDeadline) async throws -> AXNode?
    var click: (_ x: Int, _ y: Int, RunStep.Click) async throws -> Void
    var scroll: (_ x: Int, _ y: Int, _ deltaX: Int, _ deltaY: Int) async throws -> Void
    var type: (_ text: String, _ requireFocus: Bool) async throws -> Void
    var key: (CGKeyCode, CGEventFlags, _ requireFocus: Bool) async throws -> Void
    /// Save a screenshot of the front window to `output`, or to a file named after `label`.
    var capture: (_ output: String?, _ label: String) async throws -> String
    /// Let the app show the effect of a step, and forget what was known about its windows.
    var settle: () async -> Void
    /// The elements on screen, for suggestions after a failed match.
    var elements: () async throws -> [AXNode]
}

/// Runs steps in order and stops at the first one that fails.
enum StepRunner {
    /// After this many seconds no step starts, nor acts on the app. A step already acting
    /// (typing) finishes, and a failure is still described.
    static let timeLimit: TimeInterval = 120

    private static let pollInterval: TimeInterval = 0.1

    private struct StepError: Error {
        let reason: RunReport.Reason
        let message: String
    }

    private struct Outcome {
        var detail: String?
        var capture: String?
    }

    /// Run `steps`. Nothing acts on the app after the run is cancelled or `limit` passes.
    static func run(_ steps: [RunStep], limit: TimeInterval = timeLimit, actions: RunActions) async -> RunReport {
        let deadline = AXDeadline(limit: limit)
        var results: [RunReport.Step] = []
        var seen: [AXNode] = []

        for (index, step) in steps.enumerated() {
            let number = index + 1
            func result(_ status: RunReport.Status, _ outcome: Outcome = Outcome()) -> RunReport.Step {
                RunReport.Step(
                    step: number, do: step.kind, status: status, detail: outcome.detail, capture: outcome.capture
                )
            }

            var started = false
            do {
                try checkMayGoOn(deadline, limit: limit)
                started = true
                let outcome = try await perform(
                    step, number: number, deadline: deadline, limit: limit, seen: &seen, actions: actions
                )
                results.append(result(.ok, outcome))
                if step.changesUI { await actions.settle() }
            } catch {
                results.append(result(started ? .failed : .notRun))
                for (later, step) in steps.enumerated().dropFirst(number) {
                    results.append(RunReport.Step(
                        step: later + 1, do: step.kind, status: .notRun, detail: nil, capture: nil
                    ))
                }
                let failure = await describe(error, step: step, number: number, actions: actions)
                return RunReport(ok: false, failure: failure, steps: results)
            }
        }
        return RunReport(ok: true, failure: nil, steps: results)
    }

    // MARK: - Steps

    /// Throws if the run was cancelled or ran out of time, so nothing more acts on the app.
    private static func checkMayGoOn(_ deadline: AXDeadline, limit: TimeInterval) throws {
        if Task.isCancelled { throw CancellationError() }
        if deadline.hasPassed { throw ranOutOfTime(limit) }
    }

    private static func ranOutOfTime(_ limit: TimeInterval) -> StepError {
        StepError(reason: .timeLimit, message: "The run's \(seconds(limit)) were used up.")
    }

    private static func perform(
        _ step: RunStep,
        number: Int,
        deadline: AXDeadline,
        limit: TimeInterval,
        seen: inout [AXNode],
        actions: RunActions
    ) async throws -> Outcome {
        /// Finding an element can take seconds; check again before acting on it.
        func locate(_ query: RunStep.Query) async throws -> RunActions.Found {
            let found = try await wait(for: query, deadline: deadline, limit: limit) {
                try await actions.find(query.filter, $0)
            }
            try checkMayGoOn(deadline, limit: limit)
            return found
        }
        func point(of spot: RunStep.Spot) async throws -> (x: Int, y: Int, detail: String) {
            switch spot {
            case let .point(x, y):
                return (x, y, "at (\(x), \(y))")
            case let .element(query, dx, dy):
                let found = try await locate(query)
                seen.append(found.node)
                guard let frame = found.node.frame else {
                    throw StepError(reason: .error, message: "\(label(of: found.node)) has no position on screen.")
                }
                let x = frame.x + frame.width / 2 + dx
                let y = frame.y + frame.height / 2 + dy
                return (x, y, "\(describe(found)) at (\(x), \(y))")
            }
        }

        switch step.action {
        case let .expect(query, absent: false):
            let found = try await locate(query)
            seen.append(found.node)
            return Outcome(detail: describe(found))
        case let .expect(query, absent: true):
            let sawItGo = try await waitForAbsence(of: query, deadline: deadline, limit: limit, actions: actions)
            let label = query.filter.ignoringFocus
            let known = sawItGo || label.isEmpty || seen.contains(where: label.matches)
            return Outcome(
                detail: "\(query.description) is gone"
                    + (known ? "" : " (it never matched earlier in this run: check the spelling)")
            )
        case let .press(query):
            let found = try await locate(query)
            seen.append(found.node)
            let note = switch try await actions.press(found.element) {
            case .accepted: ""
            case .unconfirmed:
                " (the app answered with a general failure, but it may have worked: check with an expect step)"
            }
            return Outcome(detail: describe(found) + note)
        case let .click(spot, click):
            let target = try await point(of: spot)
            try await actions.click(target.x, target.y, click)
            return Outcome(detail: target.detail)
        case let .scroll(spot, deltaX, deltaY):
            let target = try await point(of: spot)
            try await actions.scroll(target.x, target.y, deltaX, deltaY)
            return Outcome(detail: target.detail)
        case let .type(text, requireFocus):
            try await actions.type(text, requireFocus)
            return Outcome(detail: "\(text.count) character(s)")
        case let .key(name, code, flags, requireFocus):
            try await actions.key(code, flags, requireFocus)
            return Outcome(detail: name)
        case let .capture(output):
            return try await Outcome(capture: actions.capture(output, "step\(number)"))
        }
    }

    /// Wait for `look` to find the element. Distinguishes "looked everywhere, not there" from
    /// "never got to the end of the window", and both from the run running out of time.
    private static func wait<T>(
        for query: RunStep.Query,
        deadline: AXDeadline,
        limit: TimeInterval,
        _ look: (AXDeadline) async throws -> T?
    ) async throws -> T {
        let timeout = min(query.timeout, max(0, deadline.remaining))
        var lookedEverywhere = false
        do {
            return try await AccessibilityManager.waitFor("find", timeout: timeout, interval: pollInterval) {
                lookedEverywhere = false
                let found = try await look($0)
                lookedEverywhere = true
                return found
            }
        } catch PeekError.timeout {
            if deadline.hasPassed { throw ranOutOfTime(limit) }
            throw lookedEverywhere
                ? StepError(reason: .elementNotFound, message: "Nothing matched within \(seconds(timeout)).")
                : unreadable(timeout)
        }
    }

    /// Wait until no window has the element. Returns whether it was seen on the way.
    private static func waitForAbsence(
        of query: RunStep.Query,
        deadline: AXDeadline,
        limit: TimeInterval,
        actions: RunActions
    ) async throws -> Bool {
        let timeout = min(query.timeout, max(0, deadline.remaining))
        var present: AXNode?
        var seen = false
        do {
            try await AccessibilityManager.waitFor("find", timeout: timeout, interval: pollInterval) { walk -> Void? in
                present = nil
                present = try await actions.findInAnyWindow(query.filter, walk)
                if present != nil { seen = true }
                return present == nil ? () : nil
            }
            return seen
        } catch PeekError.timeout {
            if deadline.hasPassed { throw ranOutOfTime(limit) }
            guard let present else { throw unreadable(timeout) }
            throw StepError(
                reason: .stillPresent,
                message: "\(label(of: present)) was still there after \(seconds(timeout))."
            )
        }
    }

    private static func unreadable(_ timeout: TimeInterval) -> StepError {
        StepError(
            reason: .unreadable,
            message: "Part of the app didn't answer within \(seconds(timeout)), so it isn't known whether the element is there."
        )
    }

    // MARK: - Failures

    private static func describe(
        _ error: any Error,
        step: RunStep,
        number: Int,
        actions: RunActions
    ) async -> RunReport.Failure {
        var (reason, message): (RunReport.Reason, String) = switch error {
        case let error as StepError: (error.reason, error.message)
        case is CancellationError: (.cancelled, "The run was cancelled.")
        case PeekError.appNotResponding: (.appNotResponding, error.localizedDescription)
        default: (.error, text(of: error))
        }

        var similar: [LabelSimilarity.Suggestion] = []
        if reason == .elementNotFound, let query = step.query {
            let elements = try? await actions.elements()
            similar = elements.map { LabelSimilarity.closest(to: query.filter, in: $0) } ?? []
            if query.filter.focused == true, let elements {
                message += elements.first(where: \.focused).map { " The focus is on \(label(of: $0))." }
                    ?? " peek found no focused element in the window."
            }
        }

        var screenshot: String?
        var screenshotError: String?
        if reason != .cancelled {
            do {
                screenshot = try await actions.capture(nil, "step\(number)_failed")
            } catch {
                screenshotError = text(of: error)
            }
        }
        return RunReport.Failure(
            step: number, reason: reason, message: message,
            lookedFor: step.query?.description, similar: similar.isEmpty ? nil : similar,
            screenshot: screenshot, screenshotError: screenshotError
        )
    }

    /// ArgumentParser's ValidationError, which targeting throws, has its message in
    /// `description` only.
    private static func text(of error: any Error) -> String {
        (error as? ValidationError)?.message ?? error.localizedDescription
    }

    private static func describe(_ found: RunActions.Found) -> String {
        guard !found.alsoMatched.isEmpty else { return label(of: found.node) }
        let others = found.alsoMatched.prefix(3).map { "\"\(short($0))\"" }.joined(separator: ", ")
        let more = found.alsoMatched.count > 3 ? ", …" : ""
        return "\(label(of: found.node)) (one of \(found.alsoMatched.count + 1) matches; others: \(others)\(more))"
    }

    private static func label(of node: AXNode) -> String {
        node.label.map { "\(node.role) \"\(short($0))\"" } ?? node.role
    }

    private static func short(_ text: String) -> String {
        text.count > 200 ? text.prefix(200) + "…" : text
    }

    private static func seconds(_ value: TimeInterval) -> String {
        "\(value.formatted(.number.precision(.significantDigits(1...3)).locale(Locale(identifier: "en_US_POSIX"))))s"
    }
}
