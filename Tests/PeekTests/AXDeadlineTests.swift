import ApplicationServices
import Foundation
@testable import peek
import Testing

@Suite("AXDeadline Tests")
struct AXDeadlineTests {
    /// Runs `body` and returns the PeekError it throws, if any.
    private func peekError(_ body: () throws -> Void) -> PeekError? {
        do {
            try body()
            return nil
        } catch {
            return error as? PeekError
        }
    }

    private func isTimeout(_ error: PeekError?) -> Bool {
        if case .timeout = error { true } else { false }
    }

    private func isNotResponding(_ error: PeekError?) -> Bool {
        if case .appNotResponding = error { true } else { false }
    }

    private func isElementNotResponding(_ error: PeekError?) -> Bool {
        if case .elementNotResponding = error { true } else { false }
    }

    @Test
    func checkThrowsOnlyOncePassed() {
        #expect(peekError { try AXDeadline(limit: 60).check() } == nil)
        #expect(isTimeout(peekError { try AXDeadline(limit: 0).check() }))
    }

    @Test
    func remainingCountsDownFromTheLimit() {
        let remaining = AXDeadline(limit: 60).remaining
        #expect(remaining > 50 && remaining <= 60)
        #expect(AXDeadline(limit: 0).remaining <= 0)
    }

    // MARK: - Retry

    private let notResponding = PeekError.appNotResponding(1, "App")

    /// Each read of a frozen app takes seconds to fail, so counting tries overran the limit
    /// many times over.
    @Test
    func retryStopsByTheClockWhenEachFetchIsSlow() {
        var calls = 0
        let result: Int? = AccessibilityManager.retry(until: AXDeadline(limit: 0.3), activate: {}) {
            calls += 1
            Delay.blockingMilliseconds(250)
            return nil
        }
        #expect(result == nil)
        #expect(calls == 2)
    }

    @Test
    func retryActivatesOnceWhenNothingIsFound() {
        var calls = 0
        var activations = 0
        let result = AccessibilityManager.retry(until: AXDeadline(limit: 60), activate: { activations += 1 }) {
            calls += 1
            return calls == 3 ? "window" : nil
        }
        #expect(result == "window")
        #expect(activations == 1)
    }

    /// A slow first read can use up the whole limit before the app is activated.
    @Test
    func retryFetchesAgainAfterActivatingEvenPastTheDeadline() {
        var activated = false
        let result = AccessibilityManager.retry(until: AXDeadline(limit: 0), activate: { activated = true }) {
            activated ? 1 : nil
        }
        #expect(result == 1)
    }

    @Test
    func retryNeverActivatesAnUnresponsiveApp() {
        var activations = 0
        let error = peekError {
            _ = try AccessibilityManager.retry(until: AXDeadline(limit: 60), activate: { activations += 1 }) {
                throw notResponding
            } as Int?
        }
        #expect(isNotResponding(error))
        #expect(activations == 0)
    }

    // MARK: - Unanswered reads

    @Test
    func answeredReadsNeverProbeTheApp() throws {
        for answer in [AXError.success, .attributeUnsupported] {
            let result = try AXBridge.answer(from: 1, isResponding: { _ in
                Issue.record("probed after \(answer)")
                return false
            }, { answer })
            #expect(result == answer)
        }
    }

    @Test
    func unansweredReadThrowsWhenTheAppStaysSilent() {
        var reads = 0
        #expect(isNotResponding(peekError {
            _ = try AXBridge.answer(from: 1, patience: 0.2, isResponding: { _ in false }, {
                reads += 1
                return .cannotComplete
            })
        }))
        #expect(reads == 1)
    }

    /// An app that is busy for a moment, or starting up, isn't frozen.
    @Test
    func unansweredReadIsRepeatedOnceTheAppAnswersAgain() throws {
        var reads: [AXError] = [.cannotComplete, .success]
        var probes = [false, false, true]
        let result = try AXBridge.answer(
            from: 1, patience: 60, isResponding: { _ in probes.removeFirst() }, { reads.removeFirst() }
        )
        #expect(result == .success)
        #expect(probes.isEmpty)
    }

    /// Reported as quit, at once: waiting for it to answer again would be pointless.
    @Test
    func unansweredReadInAnAppThatQuitSaysSo() throws {
        let process = try Process.run(URL(filePath: "/usr/bin/true"), arguments: [])
        process.waitUntilExit()
        let pid = process.processIdentifier
        let error = peekError {
            _ = try AXBridge.answer(from: pid, patience: 0.2, isResponding: { _ in false }, { .cannotComplete })
        }
        #expect(error?.errorDescription == PeekError.appQuit(pid).errorDescription)
    }

    /// An app its launcher hasn't waited for lingers as a zombie, which still has a process ID.
    @Test
    func anAppThatQuitButWasNotReapedCountsAsQuit() {
        var pid: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("true"), nil]
        defer { free(arguments[0]) }
        #expect(posix_spawn(&pid, "/usr/bin/true", nil, nil, &arguments, nil) == 0)
        var info = siginfo_t()
        #expect(waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == 0) // Exited, left unreaped.
        defer { waitpid(pid, nil, 0) }
        let error = peekError {
            _ = try AXBridge.answer(from: pid, patience: 0.2, isResponding: { _ in false }, { .cannotComplete })
        }
        #expect(error?.errorDescription == PeekError.appQuit(pid).errorDescription)
    }

    /// Not turned into "found nothing", which callers report as a missing menu bar or window.
    @Test
    func aFetchFromAnAppThatQuitSaysSo() throws {
        let process = try Process.run(URL(filePath: "/usr/bin/true"), arguments: [])
        process.waitUntilExit()
        let pid = process.processIdentifier
        let error = peekError {
            let _: Int? = try AccessibilityManager.retryAfterActivating(pid: pid) { throw PeekError.appQuit(pid) }
        }
        #expect(error?.errorDescription == PeekError.appQuit(pid).errorDescription)
    }

    @Test
    func readThatStaysUnansweredInARespondingAppBlamesTheElement() {
        #expect(isElementNotResponding(peekError {
            _ = try AXBridge.answer(from: 1, isResponding: { _ in true }, { .cannotComplete })
        }))
    }

    // MARK: - Reader

    private let target = AXBridge.application(pid: 2)
    private let helper = AXBridge.application(pid: 1)

    @Test
    func readerStopsWhenTheTargetDoesNotRespond() {
        #expect(isNotResponding(peekError {
            _ = try AXReader(target: 1).read(helper, otherwise: "unknown") { _ in throw notResponding }
        }))
    }

    @Test
    func readerSkipsAnotherProcessThatQuitButNotTheTarget() throws {
        let reader = AXReader(target: 2)
        #expect(try reader.read(helper, otherwise: "unknown") { _ in throw PeekError.appQuit(1) } == "unknown")
        #expect(reader.skippedAny)
        let error = peekError {
            _ = try AXReader(target: 1).read(helper, otherwise: "unknown") { _ in throw PeekError.appQuit(1) }
        }
        #expect(error?.errorDescription == PeekError.appQuit(1).errorDescription)
    }

    /// One frozen status-bar app must not stop a walk through MenuBarAgent, nor cost a wait
    /// for each of its elements.
    @Test
    func readerSkipsAnotherProcessOnceItDoesNotRespond() throws {
        let reader = AXReader(target: 2)
        #expect(try reader.read(helper, otherwise: "unknown") { _ in throw notResponding } == "unknown")
        #expect(try reader.read(helper, otherwise: "unknown") { _ in
            Issue.record("asked a process that doesn't respond again")
            return "read"
        } == "unknown")
        #expect(try reader.read(target, otherwise: "unknown") { _ in "read" } == "read")
    }

    @Test
    func readerPassesOverAnElementThatDoesNotAnswer() throws {
        let reader = AXReader(target: 2)
        #expect(try reader.read(target, otherwise: "unknown") { _ in
            throw PeekError.elementNotResponding
        } == "unknown")
        #expect(try reader.read(target, otherwise: "unknown") { _ in "children" } == "children")
    }

    @Test
    func readerWaitsForTheTargetOnly() throws {
        let reader = AXReader(target: 2)
        #expect(try reader.read(target, otherwise: 0) { $0 } == AXBridge.defaultPatience)
        #expect(try reader.read(helper, otherwise: 1) { $0 } == 0)
    }

    @Test
    func readerPassesOtherErrorsOn() {
        #expect(peekError {
            _ = try AXReader(target: 2).read(helper, otherwise: "unknown") { _ in throw PeekError.elementNotFound }
        } != nil)
    }

    // MARK: - Tree walks

    @Test
    func treeWalksStopOnceTheDeadlineHasPassed() {
        let app = AXBridge.application(pid: getpid())
        let passed = AXDeadline(limit: 0)
        #expect(isTimeout(peekError {
            _ = try AccessibilityManager.buildTree(from: app, deadline: passed)
        }))
        #expect(isTimeout(peekError {
            _ = try AccessibilityManager.findAll(in: app, filter: ElementFilter(title: "x"), deadline: passed)
        }))
    }

    @Test
    func menuWalksStopOnceTheDeadlineHasPassed() {
        let app = AXBridge.application(pid: getpid())
        let passed = AXReader(target: getpid(), deadline: AXDeadline(limit: 0))
        #expect(isTimeout(peekError {
            _ = try MenuBarManager.buildMenuNode(from: app, reader: passed)
        }))
        #expect(isTimeout(peekError {
            _ = try MenuBarManager.findElementByPath(among: [app], segments: ["File"], depth: 0, reader: passed)
        }))
        #expect(isTimeout(peekError {
            var results: [MenuNode] = []
            try MenuBarManager.searchMenuElements(
                in: app, title: "x", path: [], depth: 0, extras: false, reader: passed, results: &results
            )
        }))
        #expect(isTimeout(peekError {
            var fallback: (element: AXUIElement, path: [String])?
            _ = try MenuBarManager.findClickTarget(
                among: [app], title: "x", path: [], depth: 0, extras: false, reader: passed, fallback: &fallback
            )
        }))
    }

    // MARK: - Waiting

    /// Waits with a short poll; `read` gets the 1-based attempt number.
    private func wait(timeout: TimeInterval, read: (Int) throws -> String?) async -> Result<String, PeekError> {
        var attempt = 0
        do {
            return try await .success(AccessibilityManager.waitFor(
                "peek_wait", timeout: timeout, interval: 0.01,
                read: { _ in
                    attempt += 1
                    return try read(attempt)
                }
            ))
        } catch {
            return .failure(error as? PeekError ?? .encodingFailed)
        }
    }

    private func error(of result: Result<String, PeekError>) -> PeekError? {
        if case .failure(let error) = result { error } else { nil }
    }

    /// An app often stops answering while doing the work being waited for.
    @Test
    func waitSurvivesAnAppThatIsBrieflyBusy() async throws {
        let result = await wait(timeout: 60) { attempt in
            switch attempt {
            case 1: throw PeekError.appNotResponding(1, "App")
            case 2: throw PeekError.timeout("read accessibility tree", 10)
            case 3: throw PeekError.elementNotResponding
            case 4: nil
            default: "Done"
            }
        }
        #expect(try result.get() == "Done")
    }

    @Test
    func waitReportsTheTimeoutOrAnAppStillNotResponding() async {
        #expect(await isTimeout(error(of: wait(timeout: 0.05) { _ in nil })))
        #expect(await isNotResponding(error(of: wait(timeout: 0.05) { _ in
            throw PeekError.appNotResponding(1, "App")
        })))
    }

    @Test
    func waitStopsAtOnceOnOtherErrors() async {
        var attempts = 0
        let result = await wait(timeout: 60) { attempt in
            attempts = attempt
            throw PeekError.windowNotAccessible(7)
        }
        guard case .windowNotAccessible = error(of: result) else {
            Issue.record("expected windowNotAccessible")
            return
        }
        #expect(attempts == 1)
    }

    @Test
    func waitGivesEachWalkTheTimeLeftWithinBounds() async throws {
        func firstLimit(timeout: TimeInterval) async throws -> TimeInterval {
            try await AccessibilityManager.waitFor("peek_wait", timeout: timeout, interval: 0.01) { $0.remaining }
        }
        #expect(try await firstLimit(timeout: 5) <= 5)
        #expect(try await firstLimit(timeout: 60) <= AXDeadline.walkLimit)
        #expect(try await firstLimit(timeout: 0) > 0)
    }

    /// A poll interval longer than the timeout used to delay the result by a whole interval
    /// and skip the last look.
    @Test
    func waitLooksOnceMoreAtTheTimeoutInsteadOfSleepingPastIt() async throws {
        var reads = 0
        let start = ContinuousClock.now
        let value = try await AccessibilityManager.waitFor("peek_wait", timeout: 0.1, interval: 60) { _ in
            reads += 1
            return reads == 2 ? "Done" : nil
        }
        #expect(value == "Done")
        #expect(start.duration(to: .now) < .seconds(30))
    }
}
