import XCTest

@testable import PotliJi

@MainActor
final class ApplicationLifecycleCoordinatorTests: XCTestCase {
    func testTerminationWaitsForStartupAndSuppressesReadyWork() async {
        let startGate = ApplicationLifecycleGate()
        var events: [String] = []
        let coordinator = ApplicationLifecycleCoordinator(
            startOperation: {
                events.append("start")
                await startGate.enterAndWait()
                events.append("started")
            },
            stopOperation: { events.append("stop") }
        )

        coordinator.beginStartup { events.append("ready") }
        await startGate.waitUntilEntered()

        let termination = Task { await coordinator.prepareForTermination() }
        await Task.yield()
        XCTAssertEqual(events, ["start"])

        startGate.release()
        await termination.value

        XCTAssertEqual(events, ["start", "started", "stop"])
        XCTAssertTrue(coordinator.isTerminationRequested)
    }

    func testTerminationIsIdempotentAndPreventsLaterStartup() async {
        var startCount = 0
        var stopCount = 0
        var readyCount = 0
        let coordinator = ApplicationLifecycleCoordinator(
            startOperation: { startCount += 1 },
            stopOperation: { stopCount += 1 }
        )

        await coordinator.prepareForTermination()
        await coordinator.prepareForTermination()
        coordinator.beginStartup { readyCount += 1 }
        await Task.yield()

        XCTAssertEqual(startCount, 0)
        XCTAssertEqual(stopCount, 1)
        XCTAssertEqual(readyCount, 0)
    }
}

@MainActor
private final class ApplicationLifecycleGate {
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
