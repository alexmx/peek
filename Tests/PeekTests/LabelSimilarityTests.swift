@testable import peek
import Testing

@Suite("LabelSimilarity Tests")
struct LabelSimilarityTests {
    @Test
    func ranksCloseLabelsFirstAndDropsUnrelatedOnes() {
        let labels = ["Quit", "Expand the review, Round 1", "Collapse the review, Round 2", "Quit"]
        let closest = LabelSimilarity.closest(to: ElementFilter(title: "Colapse the review, Round 2"), in: labels)
        #expect(closest == ["Collapse the review, Round 2", "Expand the review, Round 1"])
    }

    @Test
    func listsEachLabelOnceUpToTheLimit() {
        let labels = ["Save", "Save", "Save 1", "Save 2", "Save 3"]
        #expect(LabelSimilarity.closest(to: ElementFilter(title: "save"), in: labels, limit: 2).first == "Save")
        #expect(LabelSimilarity.closest(to: ElementFilter(title: "save"), in: labels, limit: 2).count == 2)
    }

    @Test
    func aRoleAloneHasNoSimilarLabels() {
        #expect(LabelSimilarity.closest(to: ElementFilter(role: "Button"), in: ["Button"]).isEmpty)
    }

    /// Swapped letters leave short labels with almost no letter pairs in common.
    @Test
    func suggestsALabelWithSwappedOrMissingLetters() {
        let labels = ["Show Later", "Count", "Quit Soon"]
        #expect(LabelSimilarity.closest(to: ElementFilter(title: "Cuont"), in: labels) == ["Count"])
        #expect(LabelSimilarity.closest(to: ElementFilter(title: "Cont"), in: labels) == ["Count"])
        #expect(LabelSimilarity.closest(to: ElementFilter(title: "Shwo Later"), in: labels).first == "Show Later")
    }

    @Test
    func scoresEqualAndUnrelatedTexts() {
        #expect(LabelSimilarity.score("OK", "ok") == 1)
        #expect(LabelSimilarity.score("abc", "xyz") == 0)
        #expect(LabelSimilarity.score("", "abc") == 0)
    }
}
