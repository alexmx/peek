import Foundation
@testable import peek
import Testing

@Suite("LabelSimilarity Tests")
struct LabelSimilarityTests {
    private typealias Suggestion = LabelSimilarity.Suggestion

    private func node(_ role: String = "Button", title: String? = nil, value: String? = nil, desc: String? = nil)
        -> AXNode {
        AXNode(role: role, title: title, value: value, description: desc, enabled: true, frame: nil, children: [])
    }

    private func buttons(_ titles: String...) -> [AXNode] {
        titles.map { node(title: $0) }
    }

    private func texts(_ suggestions: [Suggestion]) -> [String] {
        suggestions.map(\.text)
    }

    @Test
    func ranksCloseLabelsFirstAndDropsUnrelatedOnes() {
        let nodes = buttons("Quit", "Expand the review, Round 1", "Collapse the review, Round 2", "Quit")
        let closest = LabelSimilarity.closest(to: ElementFilter(title: "Colapse the review, Round 2"), in: nodes)
        #expect(texts(closest) == ["Collapse the review, Round 2", "Expand the review, Round 1"])
    }

    @Test
    func listsEachLabelOnceUpToTheLimit() {
        let nodes = buttons("Save", "Save", "Save 1", "Save 2", "Save 3")
        let closest = LabelSimilarity.closest(to: ElementFilter(title: "save"), in: nodes, limit: 2)
        #expect(texts(closest) == ["Save", "Save 1"])
    }

    @Test
    func aRoleAloneHasNoSimilarLabels() {
        #expect(LabelSimilarity.closest(to: ElementFilter(role: "Button"), in: buttons("Button")).isEmpty)
    }

    /// Swapped letters leave short labels with almost no letter pairs in common.
    @Test
    func suggestsALabelWithSwappedOrMissingLetters() {
        let nodes = buttons("Show Later", "Count", "Quit Soon")
        #expect(texts(LabelSimilarity.closest(to: ElementFilter(title: "Cuont"), in: nodes)) == ["Count"])
        #expect(texts(LabelSimilarity.closest(to: ElementFilter(title: "Cont"), in: nodes)) == ["Count"])
        #expect(texts(LabelSimilarity.closest(to: ElementFilter(title: "Shwo Later"), in: nodes)).first == "Show Later")
    }

    /// AppKit static text keeps its text in AXValue, which a title search doesn't look in.
    @Test
    func namesTheFieldHoldingTheText() {
        let nodes = [node("StaticText", value: "Idle"), node(title: "Idler"), node("Image", desc: "Idle icon")]
        #expect(LabelSimilarity.closest(to: ElementFilter(title: "Idle"), in: nodes) == [
            Suggestion(role: "StaticText", field: .value, text: "Idle"),
            Suggestion(role: "Button", field: .title, text: "Idler"),
            Suggestion(role: "Image", field: .desc, text: "Idle icon")
        ])
    }

    @Test
    func picksTheFieldMostLikeTheQuery() {
        let field = node("TextField", title: "Name", value: "Jonathan")
        let closest = LabelSimilarity.closest(to: ElementFilter(title: "Jonathon"), in: [field])
        #expect(closest == [Suggestion(role: "TextField", field: .value, text: "Jonathan")])
    }

    @Test
    func aSuggestionReadsAndEncodesAsAStepQuery() throws {
        let suggestion = Suggestion(role: "StaticText", field: .value, text: "Idle")
        #expect(suggestion.description == #"StaticText value "Idle""#)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(suggestion)) as? [String: String]
        #expect(json == ["role": "StaticText", "value": "Idle"])
    }

    @Test
    func scoresEqualAndUnrelatedTexts() {
        #expect(LabelSimilarity.score("OK", "ok") == 1)
        #expect(LabelSimilarity.score("abc", "xyz") == 0)
        #expect(LabelSimilarity.score("", "abc") == 0)
    }
}
