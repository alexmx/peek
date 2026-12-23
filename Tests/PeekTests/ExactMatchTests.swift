@testable import peek
import Testing

/// Which match `action`, `text` and a run's steps act on: an exact label beats an earlier
/// partial one (`AccessibilityManager.candidates` moves the first exact match to the front).
@Suite("Exact Match Tests")
struct ExactMatchTests {
    private func button(_ title: String?, value: String? = nil, desc: String? = nil) -> AXNode {
        AXNode(role: "Button", title: title, value: value, description: desc, enabled: true, frame: nil, children: [])
    }

    /// The Ark report: "Remove check…" on the sheet came before the alert's "Remove".
    @Test
    func aTitleIsExactOnlyWhenItEqualsTheLabel() {
        let filter = ElementFilter(title: "remove")
        #expect(filter.isExact(button("Remove")))
        #expect(!filter.isExact(button("Remove check…")))
    }

    @Test
    func aTitleIsExactThroughTheDescription() {
        let filter = ElementFilter(title: "Remove")
        #expect(filter.isExact(button(nil, desc: "Remove")))
        #expect(!filter.isExact(button(nil, desc: "Remove check…")))
    }

    @Test
    func valueAndDescriptionAreExactOnlyWhenEqual() {
        #expect(ElementFilter(value: "1").isExact(button(nil, value: "1")))
        #expect(!ElementFilter(value: "1").isExact(button(nil, value: "10%")))
        #expect(ElementFilter(description: "close").isExact(button(nil, desc: "Close")))
        #expect(!ElementFilter(description: "close").isExact(button(nil, desc: "Close tab")))
    }

    /// Every text filter given must be exact, not just one of them.
    @Test
    func everyTextFilterMustBeExact() {
        let filter = ElementFilter(title: "Save", value: "draft")
        #expect(filter.isExact(button("Save", value: "draft")))
        #expect(!filter.isExact(button("Save", value: "draft copy")))
        #expect(!filter.isExact(button("Save as", value: "draft")))
    }

    /// Without a text filter every match is exact, so the first one stays in front.
    @Test
    func anyMatchIsExactWithoutATextFilter() {
        #expect(ElementFilter(role: "Button").isExact(button("Anything")))
    }
}
