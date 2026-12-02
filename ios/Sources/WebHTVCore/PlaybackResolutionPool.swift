import Foundation

/// Coalesce only work that is currently running. Never keep resolved addresses or failures:
/// a later explicit retry must obtain a fresh URL, headers and proxy state.
actor PlaybackResolutionPool<Key: Equatable & Sendable, Value: Sendable> {
    private struct Flight {
        let key: Key
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Value, any Error>]
    }
    private var flights: [Flight] = []

    func resolve(key: Key, operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            let value: Value = try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                if let index = flights.firstIndex(where: { $0.key == key }) {
                    flights[index].waiters[waiter] = continuation
                    return
                }
                let id = UUID()
                let task = Task {
                    let result: Result<Value, any Error>
                    do { try Task.checkCancellation(); result = .success(try await operation()) }
                    catch { result = .failure(error) }
                    self.finish(id: id, result: result)
                }
                flights.append(Flight(key: key, id: id, task: task, waiters: [waiter: continuation]))
            }
            try Task.checkCancellation()
            return value
        } onCancel: {
            Task { await self.cancel(waiter: waiter) }
        }
    }

    private func finish(id: UUID, result: Result<Value, any Error>) {
        guard let index = flights.firstIndex(where: { $0.id == id }) else { return }
        let flight = flights.remove(at: index)
        for waiter in flight.waiters.values { waiter.resume(with: result) }
    }

    private func cancel(waiter: UUID) {
        guard let index = flights.firstIndex(where: { $0.waiters[waiter] != nil }),
              let continuation = flights[index].waiters.removeValue(forKey: waiter) else { return }
        if flights[index].waiters.isEmpty { flights.remove(at: index).task.cancel() }
        continuation.resume(throwing: CancellationError())
    }
}
