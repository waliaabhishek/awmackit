import Foundation

/// Orders asynchronous application startup and shutdown so an older startup
/// task cannot resume after the final module stop and persistence flush.
@MainActor
final class ApplicationLifecycleCoordinator {
    typealias Operation = @MainActor () async -> Void

    private let startOperation: Operation
    private let stopOperation: Operation
    private var startupTask: Task<Void, Never>?
    private var terminationTask: Task<Void, Never>?

    private(set) var isTerminationRequested = false

    init(
        startOperation: @escaping Operation,
        stopOperation: @escaping Operation
    ) {
        self.startOperation = startOperation
        self.stopOperation = stopOperation
    }

    func beginStartup(onReady: @escaping @MainActor () -> Void) {
        guard startupTask == nil, !isTerminationRequested else { return }
        let startOperation = startOperation
        startupTask = Task { @MainActor [weak self] in
            await startOperation()
            guard let self, !self.isTerminationRequested else { return }
            onReady()
        }
    }

    func prepareForTermination() async {
        isTerminationRequested = true
        if let terminationTask {
            await terminationTask.value
            return
        }

        let startupTask = startupTask
        let stopOperation = stopOperation
        let task = Task { @MainActor in
            await startupTask?.value
            await stopOperation()
        }
        terminationTask = task
        await task.value
    }
}
