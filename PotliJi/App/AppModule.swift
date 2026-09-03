import AppKit
import Combine
import SwiftUI

struct ModuleDescriptor: Identifiable, Hashable {
    let id: String
    let displayName: String
    let symbolName: String
    let displayOrder: Int

    init(id: String, displayName: String, symbolName: String, displayOrder: Int = 0) {
        precondition(!id.isEmpty, "Module identifiers must not be empty.")
        self.id = id
        self.displayName = displayName
        self.symbolName = symbolName
        self.displayOrder = displayOrder
    }
}

enum ModuleActivationPolicy: Equatable {
    case required
    case userControlled
}

struct ModuleFailure: Equatable {
    let message: String
}

enum ModuleState: Equatable {
    case registered
    case starting
    case running
    case stopping
    case stopped
    case failed(ModuleFailure)
}

struct ModuleStatus: Identifiable, Equatable {
    let descriptor: ModuleDescriptor
    let activationPolicy: ModuleActivationPolicy
    let isEnabled: Bool
    let state: ModuleState

    var id: String { descriptor.id }
}

@MainActor
protocol AppModule: AnyObject {
    var descriptor: ModuleDescriptor { get }
    var activationPolicy: ModuleActivationPolicy { get }

    /// This value is consulted only for user-controlled modules. A required
    /// module remains running while its own feature-policy settings may change.
    var isEnabled: Bool { get }

    func start() async throws
    func stop() async
}

extension AppModule {
    var id: String { descriptor.id }
    var displayName: String { descriptor.displayName }
    var symbolName: String { descriptor.symbolName }
}

struct ModuleSettingsContribution {
    let view: AnyView
}

struct RegisteredModuleSettingsContribution: Identifiable {
    let descriptor: ModuleDescriptor
    let state: ModuleState
    let view: AnyView

    var id: String { descriptor.id }
}

@MainActor
protocol SettingsProviding: AppModule {
    var settingsContribution: ModuleSettingsContribution { get }
}

struct ModuleMenuContribution {
    let id: String
    let displayOrder: Int
    let makeItems: @MainActor () -> [NSMenuItem]
}

struct ModuleContributionID: Hashable {
    let moduleID: String
    let localID: String
}

struct RegisteredModuleMenuContribution: Identifiable {
    let id: ModuleContributionID
    let moduleDescriptor: ModuleDescriptor
    let localDisplayOrder: Int
    let makeItems: @MainActor () -> [NSMenuItem]
}

@MainActor
protocol MenuContributing: AppModule {
    var menuContributions: [ModuleMenuContribution] { get }
}

struct ModuleStatusItemConfiguration {
    let isVisible: @MainActor () -> Bool
    let toolTip: String
    let updateButton: @MainActor (NSStatusBarButton) -> Void
    let updates: AnyPublisher<Void, Never>
}

@MainActor
protocol StatusItemProviding: AppModule {
    var statusItemConfiguration: ModuleStatusItemConfiguration { get }
}

@MainActor
protocol IncomingURLHandling: AppModule {
    func canHandleIncomingURL(_ url: URL) -> Bool
    func handleIncomingURLs(_ urls: [URL])
}

@MainActor
protocol HandoffHandling: AppModule {
    func canHandleHandoffActivity(_ activity: NSUserActivity) -> Bool
    func handleHandoffActivity(_ activity: NSUserActivity)
}

@MainActor
protocol ServicesProviding: AppModule {
    var servicesContribution: ModuleServicesContribution { get }
}

struct ModuleServicesContribution {
    let selectors: [Selector]
    let provider: NSObject
}

@MainActor
protocol OnboardingProviding: AppModule {
    func presentOnboardingIfNeeded()
}

enum ModuleRegistryError: LocalizedError, Equatable {
    case duplicateIdentifier(String)
    case duplicateServiceSelector(String)

    var errorDescription: String? {
        switch self {
        case .duplicateIdentifier(let identifier):
            "A module with the identifier \(identifier) is already registered."
        case .duplicateServiceSelector(let selector):
            "More than one module registered the Services selector \(selector)."
        }
    }
}

@MainActor
final class ModuleRegistry: ObservableObject {
    @Published private(set) var modules: [any AppModule] = []
    @Published private(set) var states: [String: ModuleState] = [:]

    private var desiredRunning: [String: Bool] = [:]
    private var lifecycleWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    var statuses: [ModuleStatus] {
        modules.map { module in
            ModuleStatus(
                descriptor: module.descriptor,
                activationPolicy: module.activationPolicy,
                isEnabled: shouldRun(module),
                state: states[module.id] ?? .registered
            )
        }
    }

    func register(_ module: any AppModule) throws {
        guard self.module(withID: module.id) == nil else {
            throw ModuleRegistryError.duplicateIdentifier(module.id)
        }
        try validateServiceSelectors(for: module)
        modules.append(module)
        modules.sort(by: Self.moduleSort)
        states[module.id] = .registered
        desiredRunning[module.id] = false
    }

    func module(withID id: String) -> (any AppModule)? {
        modules.first { $0.id == id }
    }

    func module<Module: AppModule>(ofType type: Module.Type) -> Module? {
        modules.compactMap { $0 as? Module }.first
    }

    func state(forModuleID id: String) -> ModuleState? {
        states[id]
    }

    func capabilities<Capability>(
        _ type: Capability.Type,
        runningOnly: Bool = true
    ) -> [Capability] {
        modules.compactMap { module in
            if runningOnly, states[module.id] != .running { return nil }
            return module as? Capability
        }
    }

    func settingsContributions(
        runningOnly: Bool = false
    ) -> [RegisteredModuleSettingsContribution] {
        modules.compactMap { module in
            if runningOnly, states[module.id] != .running { return nil }
            guard let provider = module as? any SettingsProviding else { return nil }
            return RegisteredModuleSettingsContribution(
                descriptor: module.descriptor,
                state: states[module.id] ?? .registered,
                view: provider.settingsContribution.view
            )
        }
    }

    func menuContributions(
        runningOnly: Bool = true
    ) -> [RegisteredModuleMenuContribution] {
        modules.flatMap { module -> [RegisteredModuleMenuContribution] in
            if runningOnly, states[module.id] != .running { return [] }
            guard let provider = module as? any MenuContributing else { return [] }
            return provider.menuContributions.map { contribution in
                RegisteredModuleMenuContribution(
                    id: ModuleContributionID(
                        moduleID: module.id,
                        localID: contribution.id
                    ),
                    moduleDescriptor: module.descriptor,
                    localDisplayOrder: contribution.displayOrder,
                    makeItems: contribution.makeItems
                )
            }
        }
        .sorted(by: Self.menuContributionSort)
    }

    func servicesContributions() -> [ModuleServicesContribution] {
        capabilities((any ServicesProviding).self, runningOnly: false)
            .map(\.servicesContribution)
    }

    func startAll() async {
        let registeredModules = modules
        registeredModules.forEach { desiredRunning[$0.id] = shouldRun($0) }
        for module in registeredModules { await reconcileLifecycle(for: module) }
    }

    func reconcileActivation() async {
        let registeredModules = modules
        registeredModules.forEach { desiredRunning[$0.id] = shouldRun($0) }
        for module in registeredModules { await reconcileLifecycle(for: module) }
    }

    func stopAll() async {
        let registeredModules = modules
        registeredModules.forEach { desiredRunning[$0.id] = false }
        for module in registeredModules.reversed() { await reconcileLifecycle(for: module) }
    }

    func dispatchIncomingURLs(_ urls: [URL]) -> [URL] {
        var unhandled = urls
        for handler in capabilities((any IncomingURLHandling).self) {
            let accepted = unhandled.filter(handler.canHandleIncomingURL)
            guard !accepted.isEmpty else { continue }
            handler.handleIncomingURLs(accepted)
            let acceptedURLs = Set(accepted)
            unhandled.removeAll { acceptedURLs.contains($0) }
        }
        return unhandled
    }

    func dispatchHandoff(_ activity: NSUserActivity) -> Bool {
        for handler in capabilities((any HandoffHandling).self) {
            guard handler.canHandleHandoffActivity(activity) else { continue }
            handler.handleHandoffActivity(activity)
            return true
        }
        return false
    }

    private func reconcileLifecycle(for module: any AppModule) async {
        while true {
            let wantsToRun = desiredRunning[module.id] ?? false
            let state = states[module.id] ?? .registered
            switch state {
            case .registered, .stopped:
                guard wantsToRun else {
                    if state == .registered { states[module.id] = .stopped }
                    return
                }
                states[module.id] = .starting
                do {
                    try await module.start()
                    states[module.id] = .running
                    resumeLifecycleWaiters(for: module.id)
                } catch {
                    await module.stop()
                    states[module.id] = .failed(
                        ModuleFailure(message: error.localizedDescription)
                    )
                    resumeLifecycleWaiters(for: module.id)
                    return
                }
            case .running:
                guard !wantsToRun else { return }
                states[module.id] = .stopping
                await module.stop()
                states[module.id] = .stopped
                resumeLifecycleWaiters(for: module.id)
            case .starting, .stopping:
                await waitForLifecycleTransition(of: module.id)
            case .failed:
                return
            }
        }
    }

    private func waitForLifecycleTransition(of moduleID: String) async {
        await withCheckedContinuation { continuation in
            lifecycleWaiters[moduleID, default: []].append(continuation)
        }
    }

    private func resumeLifecycleWaiters(for moduleID: String) {
        let waiters = lifecycleWaiters.removeValue(forKey: moduleID) ?? []
        waiters.forEach { $0.resume() }
    }

    private func shouldRun(_ module: any AppModule) -> Bool {
        switch module.activationPolicy {
        case .required: true
        case .userControlled: module.isEnabled
        }
    }

    private func validateServiceSelectors(for module: any AppModule) throws {
        guard let provider = module as? any ServicesProviding else { return }
        let selectorNames = provider.servicesContribution.selectors.map(NSStringFromSelector)
        if let duplicate = Dictionary(grouping: selectorNames, by: { $0 }).first(where: {
            $0.value.count > 1
        })?.key {
            throw ModuleRegistryError.duplicateServiceSelector(duplicate)
        }

        let existingSelectors = Set(
            modules.compactMap { $0 as? any ServicesProviding }
                .flatMap { $0.servicesContribution.selectors }
                .map(NSStringFromSelector)
        )
        if let duplicate = selectorNames.first(where: existingSelectors.contains) {
            throw ModuleRegistryError.duplicateServiceSelector(duplicate)
        }
    }

    private static func moduleSort(_ lhs: any AppModule, _ rhs: any AppModule) -> Bool {
        if lhs.descriptor.displayOrder != rhs.descriptor.displayOrder {
            return lhs.descriptor.displayOrder < rhs.descriptor.displayOrder
        }
        return lhs.id < rhs.id
    }

    private static func menuContributionSort(
        _ lhs: RegisteredModuleMenuContribution,
        _ rhs: RegisteredModuleMenuContribution
    ) -> Bool {
        if lhs.moduleDescriptor.displayOrder != rhs.moduleDescriptor.displayOrder {
            return lhs.moduleDescriptor.displayOrder < rhs.moduleDescriptor.displayOrder
        }
        if lhs.id.moduleID != rhs.id.moduleID {
            return lhs.id.moduleID < rhs.id.moduleID
        }
        if lhs.localDisplayOrder != rhs.localDisplayOrder {
            return lhs.localDisplayOrder < rhs.localDisplayOrder
        }
        return lhs.id.localID < rhs.id.localID
    }
}
