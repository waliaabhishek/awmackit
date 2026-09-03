import AppKit
import LinkRouterCore

@MainActor
final class LinkRouterRoutingGateway {
    enum Policy: Equatable, Sendable {
        /// Automatic entry points honor the module's automatic-routing toggle.
        case automatic

        /// Explicit user requests retain the target, picker, and rule behavior
        /// selected by their originating integration.
        case explicit
    }

    enum SubmissionResult: Equatable, Sendable {
        case completed
        case rejected
    }

    typealias Executor = @MainActor (RouteRequest, NSEvent.ModifierFlags) async -> Void

    private enum State {
        case waitingForStart
        case accepting
        case stopping
        case stopped
    }

    private let settingsStore: SettingsStore
    private let logger: RoutingLogger
    private let executor: Executor

    private var state = State.waitingForStart
    private var inFlightCount = 0
    private var startWaiters: [CheckedContinuation<Bool, Never>] = []
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        settingsStore: SettingsStore,
        logger: RoutingLogger,
        executor: @escaping Executor
    ) {
        self.settingsStore = settingsStore
        self.logger = logger
        self.executor = executor
    }

    func start() {
        switch state {
        case .waitingForStart, .stopped:
            state = .accepting
            let waiters = startWaiters
            startWaiters.removeAll()
            waiters.forEach { $0.resume(returning: true) }
        case .accepting, .stopping:
            return
        }
    }

    @discardableResult
    func submit(
        _ request: RouteRequest,
        policy: Policy,
        eventModifiers: NSEvent.ModifierFlags = []
    ) async -> SubmissionResult {
        switch state {
        case .waitingForStart:
            inFlightCount += 1
            let shouldExecute = await withCheckedContinuation { continuation in
                startWaiters.append(continuation)
            }
            guard shouldExecute else {
                finishSubmission()
                return .rejected
            }
        case .accepting:
            inFlightCount += 1
        case .stopping, .stopped:
            return .rejected
        }

        defer { finishSubmission() }
        let routedRequest = await requestForExecution(request, policy: policy)
        await executor(routedRequest, eventModifiers)
        return .completed
    }

    func stopAndDrain() async {
        switch state {
        case .waitingForStart:
            state = .stopping
            let waiters = startWaiters
            startWaiters.removeAll()
            waiters.forEach { $0.resume(returning: false) }
        case .accepting:
            state = .stopping
        case .stopping:
            break
        case .stopped:
            return
        }

        if inFlightCount > 0 {
            await withCheckedContinuation { continuation in
                drainWaiters.append(continuation)
            }
        }
        state = .stopped
    }

    private func requestForExecution(
        _ request: RouteRequest,
        policy: Policy
    ) async -> RouteRequest {
        guard policy == .automatic else { return request }

        await settingsStore.loadIfNeeded()
        let settings = settingsStore.settings.linkRouter
        logger.isEnabled = settings.logLevel != .off
        guard !settings.isEnabled else { return request }

        logger.log(
            .warning,
            stage: "Router",
            "Routing rules and App Links are paused; forwarding URLs to the configured primary target."
        )
        var routedRequest = request
        routedRequest.forcedTarget = settings.primaryTarget
        routedRequest.bypassRules = true
        return routedRequest
    }

    private func finishSubmission() {
        precondition(inFlightCount > 0, "A route submission completed without being tracked.")
        inFlightCount -= 1
        guard state == .stopping, inFlightCount == 0 else { return }
        let waiters = drainWaiters
        drainWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}
