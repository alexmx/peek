/// Lets callers take turns, in the order they arrived.
actor Turns {
    /// Run `body` once everyone who arrived earlier has finished.
    nonisolated func withTurn<T>(_ body: () async throws -> T) async throws -> T {
        await take()
        do {
            let value = try await body()
            await pass()
            return value
        } catch {
            await pass()
            throw error
        }
    }

    private var taken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func take() async {
        guard taken else {
            taken = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func pass() {
        if waiting.isEmpty {
            taken = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
