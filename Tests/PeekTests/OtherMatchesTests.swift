import CoreGraphics
@testable import peek
import Testing

/// Which other matches a step mentions, so an agent can tell when the first wasn't the one meant.
@Suite("Other Matches Tests")
struct OtherMatchesTests {
    private func node(_ title: String, _ x: Int, _ y: Int, _ width: Int = 80, _ height: Int = 20) -> AXNode {
        AXNode(
            role: "Button", title: title, value: nil, description: nil, enabled: true,
            frame: AXNode.FrameInfo(CGRect(x: x, y: y, width: width, height: height)), children: []
        )
    }

    /// Two rows' "Delete" buttons: equal labels, different elements.
    @Test
    func reportsAMatchWithTheSameLabelElsewhere() {
        let others = RunActions.Found.otherMatches([node("Delete", 10, 10), node("Delete", 10, 50)])
        #expect(others.map(\.title) == ["Delete"])
    }

    /// A button and the text inside it share a label but are one control.
    @Test
    func leavesOutAnElementInsideAnEarlierMatch() {
        let others = RunActions.Found.otherMatches([node("Save", 10, 10), node("Save", 15, 12, 40, 16)])
        #expect(others.isEmpty)
    }

    @Test
    func keepsMatchesWithoutAFrame() {
        let noFrame = AXNode(
            role: "Cell", title: "Save", value: nil, description: nil, enabled: true, frame: nil, children: []
        )
        #expect(RunActions.Found.otherMatches([node("Save", 10, 10), noFrame]).count == 1)
    }
}
