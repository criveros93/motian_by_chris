import Foundation

/// Aviso de cancelación para trabajos que corren fuera de las tareas de Swift.
final class Stop: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.withLock { on = true } }
    func check() throws { if lock.withLock({ on }) { throw CancellationError() } }
}

/// Lee o procesa en un hilo propio. Leer un video espera a AVFoundation, que a su vez usa los hilos
/// compartidos de Swift: si esas esperas los ocuparan todos, nada avanzaría.
func onOwnThread<T>(_ body: @escaping (Stop) throws -> T) async throws -> T {
    let stop = Stop()
    nonisolated(unsafe) let work = body
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<T, Error>) in
            let thread = Thread {
                nonisolated(unsafe) let result = Result { try work(stop) }
                done.resume(with: result)
            }
            thread.stackSize = 4 << 20
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    } onCancel: { stop.set() }
}
