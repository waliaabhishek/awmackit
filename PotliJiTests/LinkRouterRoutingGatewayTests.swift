import AppKit
import LinkRouterCore
import XCTest

@testable import PotliJi

@MainActor
final class LinkRouterRoutingGatewayTests: XCTestCase {
    func testAutomaticSubmissionUsesPrimaryTargetWhenAutomaticRoutingIsPaused() async throws {
        let harness = try await makeHarness(isEnabled: false)
        defer { harness.removeTemporaryFiles() }
        let primaryTarget = RouteTarget(
            id: "browser.primary",
            kind: .application,
            displayName: "Primary Browser"
        )
        harness.settingsStore.settings.linkRouter.primaryTarget = primaryTarget
        harness.gateway.start()

        let result = await harness.gateway.submit(
            RouteRequest(
                urls: [try XCTUnwrap(URL(string: "https://example.com/automatic"))],
                trigger: .systemLink
            ),
            policy: .automatic
        )

        XCTAssertEqual(result, .completed)
        let executed = try XCTUnwrap(harness.executor.executions.first?.request)
        XCTAssertEqual(executed.forcedTarget, primaryTarget)
        XCTAssertTrue(executed.bypassRules)
    }

    func testExplicitSubmissionKeepsItsRequestWhenAutomaticRoutingIsPaused() async throws {
        let harness = try await makeHarness(isEnabled: false)
        defer { harness.removeTemporaryFiles() }
        harness.settingsStore.settings.linkRouter.primaryTarget = RouteTarget(
            id: "browser.primary",
            kind: .application,
            displayName: "Primary Browser"
        )
        harness.gateway.start()
        let explicitTarget = RouteTarget(
            id: "browser.explicit",
            kind: .application,
            displayName: "Explicit Browser"
        )

        let result = await harness.gateway.submit(
            RouteRequest(
                urls: [try XCTUnwrap(URL(string: "https://example.com/explicit"))],
                trigger: .service,
                forcePrompt: true,
                forcedTarget: explicitTarget,
                openInNewWindow: true,
                bypassRules: false
            ),
            policy: .explicit,
            eventModifiers: [.option]
        )

        XCTAssertEqual(result, .completed)
        let executed = try XCTUnwrap(harness.executor.executions.first?.request)
        XCTAssertEqual(executed.forcedTarget, explicitTarget)
        XCTAssertTrue(executed.forcePrompt)
        XCTAssertTrue(executed.openInNewWindow)
        XCTAssertFalse(executed.bypassRules)
        XCTAssertEqual(harness.executor.executions.first?.eventModifiers, [.option])
    }

    func testColdExplicitSubmissionWaitsForStart() async throws {
        let harness = try await makeHarness()
        defer { harness.removeTemporaryFiles() }
        let request = RouteRequest(
            urls: [try XCTUnwrap(URL(string: "https://example.com/cold"))],
            trigger: .shortcut
        )

        let submission = Task { await harness.gateway.submit(request, policy: .explicit) }
        await Task.yield()
        XCTAssertTrue(harness.executor.executions.isEmpty)

        harness.gateway.start()

        let result = await submission.value
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(harness.executor.executions.map(\.request.trigger), [.shortcut])
    }

    func testStopRejectsNewSubmissionsAndWaitsForAcceptedWork() async throws {
        let executionGate = ExecutionGate()
        let harness = try await makeHarness(executionGate: executionGate)
        defer { harness.removeTemporaryFiles() }
        harness.gateway.start()
        let acceptedRequest = RouteRequest(
            urls: [try XCTUnwrap(URL(string: "https://example.com/accepted"))],
            trigger: .manual
        )
        let rejectedRequest = RouteRequest(
            urls: [try XCTUnwrap(URL(string: "https://example.com/rejected"))],
            trigger: .manual
        )

        let accepted = Task {
            await harness.gateway.submit(acceptedRequest, policy: .explicit)
        }
        await executionGate.waitUntilEntered()

        var didFinishStopping = false
        let stop = Task {
            await harness.gateway.stopAndDrain()
            didFinishStopping = true
        }
        await Task.yield()

        let stoppingResult = await harness.gateway.submit(rejectedRequest, policy: .explicit)
        XCTAssertEqual(stoppingResult, .rejected)
        XCTAssertFalse(didFinishStopping)

        executionGate.release()

        let acceptedResult = await accepted.value
        XCTAssertEqual(acceptedResult, .completed)
        await stop.value
        XCTAssertTrue(didFinishStopping)
        XCTAssertEqual(harness.executor.executions.count, 1)
        let stoppedResult = await harness.gateway.submit(rejectedRequest, policy: .explicit)
        XCTAssertEqual(stoppedResult, .rejected)
    }

    private func makeHarness(
        isEnabled: Bool = true,
        executionGate: ExecutionGate? = nil
    ) async throws -> GatewayHarness {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinkRouterRoutingGatewayTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let settingsStore = SettingsStore(settingsURL: directory.appendingPathComponent("settings.json"))
        await settingsStore.loadIfNeeded()
        settingsStore.settings.linkRouter.isEnabled = isEnabled
        let logger = RoutingLogger()
        let executor = RoutingExecutorRecorder(gate: executionGate)
        let gateway = LinkRouterRoutingGateway(
            settingsStore: settingsStore,
            logger: logger,
            executor: executor.execute
        )
        return GatewayHarness(
            directory: directory,
            settingsStore: settingsStore,
            executor: executor,
            gateway: gateway
        )
    }
}

@MainActor
private struct GatewayHarness {
    let directory: URL
    let settingsStore: SettingsStore
    let executor: RoutingExecutorRecorder
    let gateway: LinkRouterRoutingGateway

    func removeTemporaryFiles() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private final class RoutingExecutorRecorder {
    struct Execution {
        let request: RouteRequest
        let eventModifiers: NSEvent.ModifierFlags
    }

    private let gate: ExecutionGate?
    private(set) var executions: [Execution] = []

    init(gate: ExecutionGate?) {
        self.gate = gate
    }

    func execute(_ request: RouteRequest, eventModifiers: NSEvent.ModifierFlags) async {
        executions.append(Execution(request: request, eventModifiers: eventModifiers))
        if let gate { await gate.enterAndWait() }
    }
}

@MainActor
private final class ExecutionGate {
    private var didEnter = false
    private var isReleased = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
        didEnter = true
        entryWaiters.forEach { $0.resume() }
        entryWaiters.removeAll()
        guard !isReleased else { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitUntilEntered() async {
        guard !didEnter else { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func release() {
        guard !isReleased else { return }
        isReleased = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}
