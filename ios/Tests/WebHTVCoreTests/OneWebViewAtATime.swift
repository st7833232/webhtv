import Testing

/// W-354: the tests that open a web view run one at a time, the way the app does.
///
/// The app sniffs through `MediaSniffer.shared`, which keeps one web view: a new sniff cancels or
/// queues behind the live one. These tests each make their own sniffer (or page probe), so in a
/// parallel `swift test` some twenty web views started together, and a page's few-second budget went
/// on starting web processes and waiting for a main actor the other ones kept busy. Each test then
/// had the time it was written for only when the run was quiet.
struct OneWebViewAtATime: TestTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        // Already holding the turn: a scope Swift Testing asks for again must not wait on itself.
        if WebViewTurn.held.get() { return try await function() }
        await WebViewTurn.shared.take()
        do {
            try await WebViewTurn.held.withValue(true) { try await function() }
        } catch {
            await WebViewTurn.shared.give()
            throw error
        }
        await WebViewTurn.shared.give()
    }
}

extension Trait where Self == OneWebViewAtATime {
    static var oneWebViewAtATime: Self { Self() }
}

private actor WebViewTurn {
    static let shared = WebViewTurn()
    static let held = TaskLocal(wrappedValue: false)
    private var busy = false
    private var waiting = [CheckedContinuation<Void, Never>]()

    func take() async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func give() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
}
