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

    func testDuplicateIdentifierIsRejectedExplicitly() throws {
        let registry = ModuleRegistry()
        try registry.register(FixtureModule(id: "duplicate"))

        XCTAssertThrowsError(try registry.register(FixtureModule(id: "duplicate"))) { error in
            XCTAssertEqual(error as? ModuleRegistryError, .duplicateIdentifier("duplicate"))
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

        let settings = registry.capabilities((any SettingsProviding).self)
            .map(\.settingsContribution.id)
        let menus = registry.capabilities((any MenuContributing).self)
            .flatMap(\.menuContributions)
            .map(\.id)
        XCTAssertEqual(settings, ["link-fixture.settings", "second-module.settings"])
        XCTAssertEqual(menus, ["link-fixture.menu", "second-module.menu"])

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

    init(
        id: String,
        displayOrder: Int = 100,
        activationPolicy: ModuleActivationPolicy = .required,
        isEnabled: Bool = true,
        startError: (any Error)? = nil,
        handledSchemes: Set<String> = []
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
    }

    var settingsContribution: ModuleSettingsContribution {
        ModuleSettingsContribution(
            id: "\(id).settings",
            moduleID: id,
            displayName: displayName,
            symbolName: symbolName,
            displayOrder: descriptor.displayOrder,
            view: AnyView(Text(displayName))
        )
    }

    var menuContributions: [ModuleMenuContribution] {
        [
            ModuleMenuContribution(id: "\(id).menu", displayOrder: descriptor.displayOrder) {
                [NSMenuItem(title: self.displayName, action: nil, keyEquivalent: "")]
            }
        ]
    }

    func start() async throws {
        startCount += 1
        if let startError { throw startError }
    }

    func stop() async {
        stopCount += 1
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
