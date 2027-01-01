import ApplicationServices
import Foundation
@testable import peek
import Testing

/// The rules that keep `expect absent` from passing while the element may still be there.
@Suite("Absence Tests")
struct AbsenceTests {
    private let node = AXNode(
        role: "Button", title: "Sheet", value: nil, description: nil, enabled: true, frame: nil, children: []
    )

    @Test
    func searchesEveryRootNotJustTheFirst() throws {
        var searched: [String] = []
        let found = try AccessibilityManager.firstMatch(in: ["front", "behind"], skippedAny: { false }) { root in
            searched.append(root)
            return root == "behind" ? node : nil
        }
        #expect(found == node)
        #expect(searched == ["front", "behind"])
    }

    @Test
    func nothingFoundWhilePartWentUnreadIsNotAbsence() {
        #expect(throws: PeekError.self) {
            try AccessibilityManager.firstMatch(in: ["window"], skippedAny: { true }) { _ in nil }
        }
        #expect(throws: Never.self) {
            try AccessibilityManager.firstMatch(in: ["window"], skippedAny: { false }) { _ in nil }
        }
    }

    @Test
    func aMatchCountsEvenIfPartWentUnread() throws {
        #expect(try AccessibilityManager.firstMatch(in: ["window"], skippedAny: { true }) { _ in node } == node)
    }

    // MARK: - Where it looks

    private func roots(windows: [String], listsWindow: Bool) throws -> [String] {
        try AccessibilityManager.searchableRoots(
            windows: windows, listsWindow: listsWindow,
            appChildren: { ["MenuBar", "List"] }, role: { $0 }
        )
    }

    @Test
    func looksInTheAppsWindows() throws {
        #expect(try roots(windows: ["front", "behind"], listsWindow: true) == ["front", "behind"])
    }

    /// The Dock has no windows: its UI sits directly under the application.
    @Test
    func looksUnderAWindowlessAppButNotInItsMenuBar() throws {
        #expect(try roots(windows: [], listsWindow: false) == ["List"])
    }

    /// Windows on another Space, or closed but kept, are listed but can't be read.
    @Test
    func windowsThatCannotBeReadAreNotAbsence() {
        #expect(throws: PeekError.self) { try roots(windows: [], listsWindow: true) }
    }

    @Test
    func anAppThatQuitIsNotAbsence() throws {
        let process = try Process.run(URL(fileURLWithPath: "/usr/bin/true"), arguments: [])
        process.waitUntilExit()
        #expect {
            try AccessibilityManager.findInAnyWindow(
                ElementFilter(title: "Sheet"), pid: process.processIdentifier, windowID: nil, deadline: AXDeadline()
            )
        } throws: { error in
            if case PeekError.appQuit = error { true } else { false }
        }
    }

    // MARK: - What the reader passed over

    private let target: pid_t = 1001
    private let other: pid_t = 1002

    private func element(of pid: pid_t) -> AXUIElement {
        AXUIElementCreateApplication(pid)
    }

    @Test
    func aReaderThatReadEverythingSkippedNothing() throws {
        let reader = AXReader(target: target)
        #expect(try reader.read(element(of: target), otherwise: 0) { _ in 1 } == 1)
        #expect(!reader.skippedAny)
    }

    @Test
    func anElementThatDidNotAnswerIsSkipped() throws {
        let reader = AXReader(target: target)
        #expect(try reader.read(element(of: target), otherwise: 0) { _ in throw PeekError.elementNotResponding } == 0)
        #expect(reader.skippedAny)
    }

    @Test
    func anotherSilentProcessIsSkipped() throws {
        let reader = AXReader(target: target)
        let read = try reader.read(element(of: other), otherwise: 0) { _ in
            throw PeekError.appNotResponding(other, "Helper")
        }
        #expect(read == 0)
        #expect(reader.skippedAny)
    }

    @Test
    func theTargetGoingSilentEndsTheWalk() {
        let reader = AXReader(target: target)
        #expect(throws: PeekError.self) {
            try reader.read(element(of: target), otherwise: 0) { _ in
                throw PeekError.appNotResponding(target, "App")
            }
        }
    }

    @Test
    func shorteningTheDeadlineNeverExtendsIt() {
        let reader = AXReader(target: target, deadline: AXDeadline(limit: 1))
        reader.shortenDeadline(to: 60)
        #expect(reader.deadline.remaining <= 1)
        reader.shortenDeadline(to: 0)
        #expect(reader.deadline.hasPassed)
    }

    // MARK: - Focus

    private func node(focusOf reader: AXReader) throws -> AXNode {
        try reader.markingFocus(node, of: element(of: target))
    }

    @Test
    func theFocusIsReadOnceAndOnlyWhenAskedFor() throws {
        var reads = 0
        let reader = AXReader(target: target, readNode: { _, _, _ in node }, readFocus: { app, _ in
            reads += 1
            return app
        })
        #expect(try reader.node(of: element(of: target)) == node)
        #expect(reads == 0)
        #expect(try node(focusOf: reader).focused)
        #expect(try !reader.markingFocus(node, of: element(of: other)).focused)
        #expect(try !reader.matches(element(of: target), ElementFilter(focused: false)))
        #expect(reads == 1)
    }

    @Test
    func aFocusReadBeforeASearchCanBeMarkedAfterItsTimeIsUp() throws {
        let reader = AXReader(target: target, readFocus: { app, _ in app })
        try reader.loadFocus()
        reader.shortenDeadline(to: 0)
        #expect(try node(focusOf: reader).focused)
    }

    /// Neither "focused" nor "not focused" may match on a guess.
    @Test(arguments: [true, false])
    func anUnansweredFocusIsNotTakenForBeingElsewhere(focused: Bool) throws {
        let reader = AXReader(target: target, readFocus: { _, _ in throw PeekError.elementNotResponding })
        #expect(throws: PeekError.self) {
            try reader.matches(element(of: target), ElementFilter(focused: focused))
        }
        #expect(try !node(focusOf: reader).focused)
        #expect(!reader.skippedAny)
    }
}
