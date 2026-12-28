import Foundation

public struct TimeoutError: LocalizedError {
    public let seconds: Double
    public var errorDescription: String? { "\(Int(seconds))秒以内に終わりませんでした" }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.withLock { on = true } }
    var value: Bool { lock.withLock { on } }
}

/// 時間切れで処理をキャンセルする。推論の途中では止まれないので、戻るのは処理が切れ目に来たとき
public func withLimit<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let expired = Flag()
    let task = Task.detached(priority: .userInitiated, operation: work)
    let watchdog = Task.detached {
        try await Task.sleep(for: .seconds(seconds))
        expired.set()
        task.cancel()
    }
    defer { watchdog.cancel() }
    return try await withTaskCancellationHandler {
        do { return try await task.value }
        catch {
            if expired.value { throw TimeoutError(seconds: seconds) }
            throw error
        }
    } onCancel: { task.cancel() }
}
