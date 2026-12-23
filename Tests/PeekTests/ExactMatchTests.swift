@testable import peek
import Testing

/// Which match `action` and a run's `press` act on: an exact label beats an earlier partial one.
@Suite("Exact Match Tests")
struct ExactMatchTests {
    private func button(_ title: String?, value: String? = nil, desc: String? = nil) -> AXNode {
        AXNode(role: "Button", title: title, value: value, description: desc, enabled: true, frame: nil, children: [])
    }

    /// The Ark report: "Remove check…" on the sheet comes before the alert's "Remove".
    @Test
    func exactTitleBeatsAnEarlierPartialMatch() {
        let nodes = [button("Remove check…"), button("Cancel"), button("Remove")]
        let ordered = ElementFilter(title: "remove").exactFirst(nodes) { $0 }
        #expect(ordered.map(\.title) == ["Remove", "Remove check…", "Cancel"])
    }

    @Test
    func titleIsExactThroughTheDescription() {
        let nodes = [button(nil, desc: "Remove check…"), button(nil, desc: "Remove")]
        #expect(ElementFilter(title: "Remove").exactFirst(nodes) { $0 }.first?.description == "Remove")
    }

    @Test
    func exactValueAndDescription() {
        let values = [button(nil, value: "10%"), button(nil, value: "1")]
        #expect(ElementFilter(value: "1").exactFirst(values) { $0 }.first?.value == "1")
        let descs = [button(nil, desc: "Close tab"), button(nil, desc: "Close")]
        #expect(ElementFilter(description: "close").exactFirst(descs) { $0 }.first?.description == "Close")
    }

    /// Every text filter given must be exact, not just one of them.
    @Test
    func allTextFiltersMustBeExact() {
        let nodes = [button("Save", value: "draft copy"), button("Save as", value: "draft")]
        let ordered = ElementFilter(title: "Save", value: "draft").exactFirst(nodes) { $0 }
        #expect(ordered.map(\.title) == ["Save", "Save as"])
    }

    @Test
    func keepsOrderWithoutAnExactMatch() {
        let nodes = [button("Remove check…"), button("Remove all")]
        #expect(ElementFilter(title: "Remove").exactFirst(nodes) { $0 }.map(\.title) == ["Remove check…", "Remove all"])
    }

    @Test
    func roleOnlyKeepsOrder() {
        let nodes = [button("A"), button("B")]
        #expect(ElementFilter(role: "Button").exactFirst(nodes) { $0 }.map(\.title) == ["A", "B"])
    }
}
