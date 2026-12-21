import Foundation
@testable import peek
import SwiftMCP
import Testing

@Suite("peek_run Tool Tests")
struct PeekRunToolTests {
    private func steps(_ json: String) throws -> [RunStep] {
        try RunPlan.decode(Data("{ \"app\": \"Demo\", \"steps\": [\(json)] }".utf8)).steps
    }

    /// What each content block is: its text, or "image".
    private func blocks(_ result: MCPToolResult) -> [String] {
        guard case .content(let content) = result else { return [] }
        return content.map {
            if case .text(let text) = $0 { text } else { "image" }
        }
    }

    private func stepResult(_ number: Int, _ kind: RunStep.Kind, capture: String? = nil) -> RunReport.Step {
        RunReport.Step(step: number, do: kind, status: .ok, detail: nil, capture: capture)
    }

    @Test
    func schemaDescribesEveryFieldAStepAccepts() throws {
        let items = try #require(PeekTools.run.inputSchema.properties?["steps"]?.items)
        #expect(try Set(#require(items.properties).keys) == Set(RunStep.fieldNames))
        #expect(items.properties?["do"]?.enum == RunStep.Kind.allCases.map(\.rawValue))
        #expect(PeekTools.all.contains { $0.name == "peek_run" })
    }

    @Test
    func argumentsAreCheckedLikeTheCommands() {
        func message(_ json: String) -> String? {
            do {
                _ = try JSONDecoder().decode(PeekTools.RunArgs.self, from: Data(json.utf8))
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        #expect(message(#"{ "app": "Demo", "steps": [{ "do": "capture" }] }"#) == nil)
        #expect(message(#"{ "app": "Demo" }"#) == "Nothing was run. Missing steps.")
        #expect(message(#"{ "app": "Demo", "steps": [{ "do": "press", "titel": "A" }] }"#)?
            .contains("Step 1: press: unknown field 'titel'") == true)
    }

    @Test
    func attachesOnlyTheImagesNotAskedForAsFiles() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        try Data([1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let report = RunReport(ok: true, failure: nil, steps: [
            stepResult(1, .capture, capture: file.path), stepResult(2, .capture, capture: file.path)
        ])
        let result = try PeekTools.runResult(
            report, steps: steps(#"{ "do": "capture", "output": "a.png" }, { "do": "capture" }"#)
        )
        #expect(blocks(result).first == "OK, 2 step(s)")
        #expect(blocks(result).dropFirst(2) == ["Step 2 capture:", "image"])
    }

    @Test
    func aFailedRunCarriesItsScreenshotOrSaysItIsMissing() throws {
        let report = RunReport(
            ok: false,
            failure: RunReport.Failure(
                step: 1, reason: .elementNotFound, message: "m", lookedFor: nil, similar: nil,
                screenshot: "/nonexistent/shot.png", screenshotError: nil
            ),
            steps: [stepResult(1, .press)]
        )
        let result = try PeekTools.runResult(report, steps: steps(#"{ "do": "press", "title": "A" }"#))
        #expect(blocks(result).first == "FAILED at step 1: element not found. m")
        #expect(blocks(result).dropFirst().first?.contains(#""ok":false"#) == true)
        #expect(blocks(result).last == "Window after step 1 failed: couldn't read /nonexistent/shot.png")
    }
}
