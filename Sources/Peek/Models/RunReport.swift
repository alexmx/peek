import Foundation

/// The result of `peek run`: what happened at each step, and why it stopped if it did.
struct RunReport: Encodable {
    enum Status: String, Encodable {
        case ok, failed
        case notRun = "not run"
    }

    enum Reason: String, Encodable {
        case elementNotFound = "element not found"
        case stillPresent = "element still present"
        case unreadable = "window not fully read"
        case appNotResponding = "app not responding"
        case timeLimit = "time limit reached"
        case cancelled
        case error
    }

    struct Step: Encodable {
        let step: Int
        let `do`: RunStep.Kind
        let status: Status
        let detail: String?
        /// Path of the image a `capture` step took.
        let capture: String?
    }

    struct Failure: Encodable {
        let step: Int
        let reason: Reason
        let message: String
        /// What the step was looking for.
        let lookedFor: String?
        /// Elements on screen with text that resembles it, best first, each naming the field
        /// that holds the text.
        let similar: [LabelSimilarity.Suggestion]?
        /// Path of a screenshot taken after the failure, or why there is none.
        let screenshot: String?
        let screenshotError: String?
    }

    let ok: Bool
    let failure: Failure?
    let steps: [Step]

    /// The outcome in one line: whether it passed, and if not, which step failed and why.
    var summary: String {
        guard let failure else { return "OK, \(steps.count) step(s)" }
        return "FAILED at step \(failure.step): \(failure.reason.rawValue). \(failure.message)"
    }

    /// The summary, the failure's details, then one line per step.
    var formatted: String {
        var lines = [summary]
        if let failure {
            if let lookedFor = failure.lookedFor { lines.append("  looked for: \(lookedFor)") }
            if let similar = failure.similar {
                lines.append("  similar on screen: " + similar.map(\.description).joined(separator: ", "))
            }
            if let path = failure.screenshot { lines.append("  screenshot: \(path)") }
            if let error = failure.screenshotError { lines.append("  no screenshot: \(error)") }
        }
        for step in steps {
            let detail = [step.detail, step.capture].compactMap(\.self).joined(separator: "  ")
            lines.append(
                "\(step.step). \(step.do.rawValue): \(step.status.rawValue)"
                    + (detail.isEmpty ? "" : "  \(detail)")
            )
        }
        return lines.joined(separator: "\n")
    }
}
