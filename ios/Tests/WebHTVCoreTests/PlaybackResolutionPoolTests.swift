import Foundation
import Testing
@testable import WebHTVCore

private actor ResolutionTestWork {
    private(set) var calls = 0
    func run() async throws -> Int {
        calls += 1
        let value = calls
        try await Task.sleep(for: .milliseconds(200))
        return value
    }
}

@Suite struct PlaybackResolutionPoolTests {
    @Test func mergesMatchingRequestsWithoutCachingCompletedResults() async throws {
        let pool = PlaybackResolutionPool<String, Int>()
        let work = ResolutionTestWork()
        async let a = pool.resolve(key: "episode") { try await work.run() }
        async let b = pool.resolve(key: "episode") { try await work.run() }
        let results = try await [a, b]
        #expect(results == [1, 1])
        let fresh = try await pool.resolve(key: "episode") { try await work.run() }
        #expect(fresh == 2)
    }

    @Test func isolatesDifferentKeys() async throws {
        let pool = PlaybackResolutionPool<String, Int>()
        let work = ResolutionTestWork()
        async let a = pool.resolve(key: "site-a") { try await work.run() }
        async let b = pool.resolve(key: "site-b") { try await work.run() }
        let results = try await [a, b]
        #expect(Set(results) == Set([1, 2]))
    }

    @Test func cancelledRequestCanBeResolvedAgain() async throws {
        let pool = PlaybackResolutionPool<String, Int>()
        let work = ResolutionTestWork()
        let first = Task { try await pool.resolve(key: "episode") { try await work.run() } }
        while await work.calls == 0 { await Task.yield() }
        first.cancel()
        await #expect(throws: CancellationError.self) { _ = try await first.value }
        let fresh = try await pool.resolve(key: "episode") { try await work.run() }
        #expect(fresh == 2)
    }
}
