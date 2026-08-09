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
    let id: String
    let moduleID: String
    let displayName: String
    let symbolName: String
    let displayOrder: Int
    let view: AnyView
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
    var servicesProvider: NSObject { get }
}

@MainActor
protocol OnboardingProviding: AppModule {
    func presentOnboardingIfNeeded()
}

@MainActor
protocol ApplicationTerminationHandling: AppModule {
    func prepareForApplicationTermination() async
}

enum ModuleRegistryError: LocalizedError, Equatable {
    case duplicateIdentifier(String)

    var errorDescription: String? {
        switch self {
        case .duplicateIdentifier(let identifier):
            "A module with the identifier \(identifier) is already registered."
        }
    }
}

@MainActor
final class ModuleRegistry: ObservableObject {
    @Published private(set) var modules: [any AppModule] = []
    @Published private(set) var states: [String: ModuleState] = [:]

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
        modules.append(module)
        modules.sort(by: Self.moduleSort)
        states[module.id] = .registered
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

    func startAll() async {
        for module in modules {
            await reconcileActivation(for: module)
        }
    }

    func reconcileActivation() async {
        for module in modules {
            await reconcileActivation(for: module)
        }
    }

    func stopAll() async {
        for module in modules.reversed() {
            await stop(module)
        }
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

    func prepareForApplicationTermination() async {
        for handler in capabilities((any ApplicationTerminationHandling).self).reversed() {
            await handler.prepareForApplicationTermination()
        }
        await stopAll()
    }

    private func reconcileActivation(for module: any AppModule) async {
        if shouldRun(module) {
            await start(module)
        } else {
            await stop(module)
            if states[module.id] == .registered {
                states[module.id] = .stopped
            }
        }
    }

    private func start(_ module: any AppModule) async {
        switch states[module.id] ?? .registered {
        case .running, .starting, .failed:
            return
        case .registered, .stopped, .stopping:
            break
        }

        states[module.id] = .starting
        do {
            try await module.start()
            states[module.id] = .running
        } catch {
            await module.stop()
            states[module.id] = .failed(ModuleFailure(message: error.localizedDescription))
        }
    }

    private func stop(_ module: any AppModule) async {
        guard states[module.id] == .running else { return }
        states[module.id] = .stopping
        await module.stop()
        states[module.id] = .stopped
    }

    private func shouldRun(_ module: any AppModule) -> Bool {
        switch module.activationPolicy {
        case .required: true
        case .userControlled: module.isEnabled
        }
    }

    private static func moduleSort(_ lhs: any AppModule, _ rhs: any AppModule) -> Bool {
        if lhs.descriptor.displayOrder != rhs.descriptor.displayOrder {
            return lhs.descriptor.displayOrder < rhs.descriptor.displayOrder
        }
        return lhs.id < rhs.id
    }
}
