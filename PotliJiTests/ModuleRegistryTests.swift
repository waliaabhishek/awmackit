import AppKit
import SwiftUI
import XCTest

@testable import PotliJi

@MainActor
final class ModuleRegistryTests: XCTestCase {
    func testRegistrationUsesStableDeterministicOrdering() throws {
        let registry = ModuleRegistry()
        let later = FixtureModule(id: "later", displayOrder: 200)
        let sameOrderB = FixtureModule(id: "same-b", displayOrder: 100)
        let sameOrderA = FixtureModule(id: "same-a", displayOrder: 100)

        try registry.register(later)
        try registry.register(sameOrderB)
        try registry.register(sameOrderA)

        XCTAssertEqual(registry.modules.map(\.id), ["same-a", "same-b", "later"])
        XCTAssertEqual(registry.statuses.map(\.state), [.registered, .registered, .registered])
    }

    func testLifecycleUsesForwardStartAndReverseStopOrder() async throws {
        let registry = ModuleRegistry()
        var events: [String] = []
        let later = FixtureModule(
            id: "later",
            displayOrder: 200,
            onStart: { events.append("start:later") },
            onStop: { events.append("stop:later") }
        )
        let sameOrderB = FixtureModule(
            id: "same-b",
            displayOrder: 100,
            onStart: { events.append("start:same-b") },
            onStop: { events.append("stop:same-b") }
        )
        let sameOrderA = FixtureModule(
            id: "same-a",
            displayOrder: 100,
            onStart: { events.append("start:same-a") },
            onStop: { events.append("stop:same-a") }
        )
        try registry.register(later)
        try registry.register(sameOrderB)
        try registry.register(sameOrderA)

        await registry.startAll()
        await registry.stopAll()

        XCTAssertEqual(
            events,
            [
                "start:same-a", "start:same-b", "start:later",
                "stop:later", "stop:same-b", "stop:same-a",
            ]
        )
    }

    func testDuplicateIdentifierIsRejectedExplicitly() throws {
        let registry = ModuleRegistry()
        try registry.register(FixtureModule(id: "duplicate"))

        XCTAssertThrowsError(try registry.register(FixtureModule(id: "duplicate"))) { error in
            XCTAssertEqual(error as? ModuleRegistryError, .duplicateIdentifier("duplicate"))
        }
    }

    func testServicesBridgeForwardsStaticallyRegisteredModuleAcrossLifecycle() async throws {
        let registry = ModuleRegistry()
        let receiver = FixtureServicesReceiver()
        let module = ServicesFixtureModule(id: "services", receiver: receiver)
        let selector = #selector(FixtureServicesReceiver.performFixtureService)
        try registry.register(module)
        let bridge = AppServicesProvider(registry: registry)

        XCTAssertTrue(bridge.responds(to: selector))
        XCTAssertTrue((bridge.forwardingTarget(for: selector) as AnyObject?) === receiver)

        await registry.startAll()
        XCTAssertTrue((bridge.forwardingTarget(for: selector) as AnyObject?) === receiver)

        await registry.stopAll()
        XCTAssertTrue(bridge.responds(to: selector))
        XCTAssertTrue((bridge.forwardingTarget(for: selector) as AnyObject?) === receiver)
    }

    func testDuplicateServicesSelectorIsRejectedExplicitly() throws {
        let registry = ModuleRegistry()
        let selectorName = NSStringFromSelector(
            #selector(FixtureServicesReceiver.performFixtureService)
        )
        try registry.register(
            ServicesFixtureModule(id: "first-services", receiver: FixtureServicesReceiver())
        )

        XCTAssertThrowsError(
            try registry.register(
                ServicesFixtureModule(id: "second-services", receiver: FixtureServicesReceiver())
            )
        ) { error in
            XCTAssertEqual(
                error as? ModuleRegistryError,
                .duplicateServiceSelector(selectorName)
            )
        }
    }

    func testActivationPolicyAndLifecycleAreDistinctAndIdempotent() async throws {
        let registry = ModuleRegistry()
        let required = FixtureModule(
            id: "required",
            activationPolicy: .required,
            isEnabled: false
        )
        let optional = FixtureModule(
            id: "optional",
            activationPolicy: .userControlled,
            isEnabled: false
        )
        try registry.register(optional)
        try registry.register(required)

        await registry.startAll()
        await registry.startAll()

        XCTAssertEqual(required.startCount, 1)
        XCTAssertEqual(registry.state(forModuleID: required.id), .running)
        XCTAssertEqual(optional.startCount, 0)
        XCTAssertEqual(registry.state(forModuleID: optional.id), .stopped)
        XCTAssertTrue(registry.statuses.first { $0.id == required.id }?.isEnabled == true)
        XCTAssertTrue(registry.statuses.first { $0.id == optional.id }?.isEnabled == false)

        optional.isEnabled = true
        await registry.reconcileActivation()
        await registry.reconcileActivation()
        XCTAssertEqual(optional.startCount, 1)
        XCTAssertEqual(registry.state(forModuleID: optional.id), .running)

        await registry.stopAll()
        await registry.stopAll()
        XCTAssertEqual(required.stopCount, 1)
        XCTAssertEqual(optional.stopCount, 1)
        XCTAssertEqual(registry.state(forModuleID: required.id), .stopped)
        XCTAssertEqual(registry.state(forModuleID: optional.id), .stopped)
    }

    func testStartupFailureIsObservableAndDoesNotBlockOtherModules() async throws {
        let registry = ModuleRegistry()
        let failing = FixtureModule(id: "failing", startError: FixtureError.startFailed)
        let healthy = FixtureModule(id: "healthy")
        try registry.register(failing)
        try registry.register(healthy)

        await registry.startAll()

        guard case .failed(let failure) = registry.state(forModuleID: failing.id) else {
            return XCTFail("The failing module did not publish a failed state.")
        }
        XCTAssertEqual(failure.message, FixtureError.startFailed.localizedDescription)
        XCTAssertEqual(failing.stopCount, 1)
        XCTAssertEqual(healthy.startCount, 1)
        XCTAssertEqual(registry.state(forModuleID: healthy.id), .running)
    }

    func testStopRequestedWhileModuleIsStartingWinsAfterStartCompletes() async throws {
        let registry = ModuleRegistry()
        let startGate = LifecycleGate()
        let module = FixtureModule(id: "slow-start", startGate: startGate)
        try registry.register(module)

        let startTask = Task { await registry.startAll() }
        await startGate.waitUntilEntered()

        let releaseTask = Task { @MainActor in startGate.release() }
        await registry.stopAll()
        await startTask.value
        await releaseTask.value

        XCTAssertEqual(module.startCount, 1)
        XCTAssertEqual(module.stopCount, 1)
        XCTAssertEqual(registry.state(forModuleID: module.id), .stopped)
    }

    func testStartRequestedWhileModuleIsStoppingWinsAfterStopCompletes() async throws {
        let registry = ModuleRegistry()
        let stopGate = LifecycleGate()
        let module = FixtureModule(id: "slow-stop", stopGate: stopGate)
        try registry.register(module)
        await registry.startAll()

        let stopTask = Task { await registry.stopAll() }
        await stopGate.waitUntilEntered()

        let releaseTask = Task { @MainActor in stopGate.release() }
        await registry.startAll()
        await stopTask.value
        await releaseTask.value

        XCTAssertEqual(module.startCount, 2)
        XCTAssertEqual(module.stopCount, 1)
        XCTAssertEqual(registry.state(forModuleID: module.id), .running)
    }

    func testSecondModuleParticipatesThroughCapabilitiesWithoutLinkRouterCoupling() async throws {
        let registry = ModuleRegistry()
        let linkFixture = FixtureModule(
            id: "link-fixture",
            displayOrder: 100,
            handledSchemes: ["https"]
        )
        let secondModule = FixtureModule(
            id: "second-module",
            displayOrder: 200,
            handledSchemes: ["fixture"]
        )
        try registry.register(linkFixture)
        try registry.register(secondModule)
        await registry.startAll()

        let settings = registry.settingsContributions().map(\.id)
        let menus = registry.menuContributions().map(\.id)
        XCTAssertEqual(settings, ["link-fixture", "second-module"])
        XCTAssertEqual(
            menus,
            [
                ModuleContributionID(moduleID: "link-fixture", localID: "commands"),
                ModuleContributionID(moduleID: "second-module", localID: "commands"),
            ]
        )

        let webURL = try XCTUnwrap(URL(string: "https://example.com"))
        let fixtureURL = try XCTUnwrap(URL(string: "fixture://perform"))
        let unknownURL = try XCTUnwrap(URL(string: "unknown://event"))
        let unhandled = registry.dispatchIncomingURLs([fixtureURL, webURL, unknownURL])

        XCTAssertEqual(linkFixture.handledURLs, [webURL])
        XCTAssertEqual(secondModule.handledURLs, [fixtureURL])
        XCTAssertEqual(unhandled, [unknownURL])

        let activity = NSUserActivity(activityType: "second-module.handoff")
        XCTAssertTrue(registry.dispatchHandoff(activity))
        XCTAssertEqual(secondModule.handledHandoffCount, 1)
    }

    func testRealLinkRouterAndSecondModuleComposeWithoutModuleSpecificHostCode() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ModuleRegistryCompositionTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let settingsStore = SettingsStore(
            settingsURL: directory.appendingPathComponent("settings.json")
        )
        let linkRouter = LinkRouterModule(
            environment: LinkRouterEnvironment(
                settingsStore: settingsStore,
                historyStore: HistoryStore(
                    storageURL: directory.appendingPathComponent("link-history.jsonl")
                )
            )
        )
        let secondModule = FixtureModule(id: "second-module", displayOrder: 200)
        let registry = ModuleRegistry()

        try registry.register(secondModule)
        try registry.register(linkRouter)

        XCTAssertEqual(registry.modules.map(\.id), [LinkRouterModule.moduleID, "second-module"])
        XCTAssertEqual(linkRouter.activationPolicy, .required)
        XCTAssertEqual(
            registry.settingsContributions().map(\.id),
            [LinkRouterModule.moduleID, "second-module"]
        )
        XCTAssertEqual(
            registry.menuContributions(runningOnly: false).map(\.id),
            [
                ModuleContributionID(
                    moduleID: LinkRouterModule.moduleID,
                    localID: "commands"
                ),
                ModuleContributionID(moduleID: "second-module", localID: "commands"),
            ]
        )
        XCTAssertEqual(
            registry.capabilities((any IncomingURLHandling).self, runningOnly: false).count,
            2
        )
    }

    func testStatusItemCannotHideAnotherRunningModulesMenu() {
        XCTAssertFalse(
            StatusItemVisibilityPolicy.shouldShow(
                isTemporarilyVisible: false,
                menuContributingModuleCount: 1,
                primaryProviderIsVisible: false
            )
        )
        XCTAssertTrue(
            StatusItemVisibilityPolicy.shouldShow(
                isTemporarilyVisible: false,
                menuContributingModuleCount: 2,
                primaryProviderIsVisible: false
            )
        )
        XCTAssertTrue(
            StatusItemVisibilityPolicy.shouldShow(
                isTemporarilyVisible: true,
                menuContributingModuleCount: 1,
                primaryProviderIsVisible: false
            )
        )
    }
}

private enum FixtureError: LocalizedError {
    case startFailed

    var errorDescription: String? { "Fixture startup failed." }
}

@MainActor
private final class FixtureModule: AppModule, SettingsProviding, MenuContributing,
    IncomingURLHandling, HandoffHandling
{
    let descriptor: ModuleDescriptor
    let activationPolicy: ModuleActivationPolicy
    var isEnabled: Bool
    var startCount = 0
    var stopCount = 0
    var handledURLs: [URL] = []
    var handledHandoffCount = 0

    private let startError: (any Error)?
    private let handledSchemes: Set<String>
    private let startGate: LifecycleGate?
    private let stopGate: LifecycleGate?
    private let onStart: @MainActor () -> Void
    private let onStop: @MainActor () -> Void

    init(
        id: String,
        displayOrder: Int = 100,
        activationPolicy: ModuleActivationPolicy = .required,
        isEnabled: Bool = true,
        startError: (any Error)? = nil,
        handledSchemes: Set<String> = [],
        startGate: LifecycleGate? = nil,
        stopGate: LifecycleGate? = nil,
        onStart: @escaping @MainActor () -> Void = {},
        onStop: @escaping @MainActor () -> Void = {}
    ) {
        descriptor = ModuleDescriptor(
            id: id,
            displayName: id,
            symbolName: "puzzlepiece.extension",
            displayOrder: displayOrder
        )
        self.activationPolicy = activationPolicy
        self.isEnabled = isEnabled
        self.startError = startError
        self.handledSchemes = handledSchemes
        self.startGate = startGate
        self.stopGate = stopGate
        self.onStart = onStart
        self.onStop = onStop
    }

    var settingsContribution: ModuleSettingsContribution {
        ModuleSettingsContribution(
            view: AnyView(Text(displayName))
        )
    }

    var menuContributions: [ModuleMenuContribution] {
        [
            ModuleMenuContribution(id: "commands", displayOrder: 100) {
                [NSMenuItem(title: self.displayName, action: nil, keyEquivalent: "")]
            }
        ]
    }

    func start() async throws {
        startCount += 1
        onStart()
        if let startGate { await startGate.enterAndWait() }
        if let startError { throw startError }
    }

    func stop() async {
        stopCount += 1
        onStop()
        if let stopGate { await stopGate.enterAndWait() }
    }

    func canHandleIncomingURL(_ url: URL) -> Bool {
        url.scheme.map(handledSchemes.contains) ?? false
    }

    func handleIncomingURLs(_ urls: [URL]) {
        handledURLs.append(contentsOf: urls)
    }

    func canHandleHandoffActivity(_ activity: NSUserActivity) -> Bool {
        activity.activityType == "second-module.handoff" && id == "second-module"
    }

    func handleHandoffActivity(_ activity: NSUserActivity) {
        handledHandoffCount += 1
    }
}

@MainActor
private final class LifecycleGate {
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

@MainActor
private final class ServicesFixtureModule: AppModule, ServicesProviding {
    let descriptor: ModuleDescriptor
    let activationPolicy = ModuleActivationPolicy.required
    let isEnabled = true
    let receiver: FixtureServicesReceiver

    init(id: String, receiver: FixtureServicesReceiver) {
        descriptor = ModuleDescriptor(
            id: id,
            displayName: id,
            symbolName: "puzzlepiece.extension"
        )
        self.receiver = receiver
    }

    var servicesContribution: ModuleServicesContribution {
        ModuleServicesContribution(
            selectors: [#selector(FixtureServicesReceiver.performFixtureService)],
            provider: receiver
        )
    }

    func start() async throws {}
    func stop() async {}
}

@MainActor
private final class FixtureServicesReceiver: NSObject {
    @objc func performFixtureService() {}
}
