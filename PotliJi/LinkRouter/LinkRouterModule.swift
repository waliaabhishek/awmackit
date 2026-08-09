import AppKit
import LinkRouterCore
import SwiftUI

@MainActor
final class LinkRouterModule: AppModule, SettingsProviding, MenuContributing,
    StatusItemProviding, IncomingURLHandling, HandoffHandling, ServicesProviding,
    OnboardingProviding, ApplicationTerminationHandling
{
    static let moduleID = "link-router"

    let descriptor = ModuleDescriptor(
        id: moduleID,
        displayName: "Link Router",
        symbolName: "arrow.triangle.branch",
        displayOrder: 100
    )
    let activationPolicy = ModuleActivationPolicy.required
    let isEnabled = true
    let linkRouterEnvironment: LinkRouterEnvironment

    private let settingsSurface: ModuleSettingsContribution
    private let linkRouterServices: LinkRouterServices
    private var isStarted = false

    init(environment: LinkRouterEnvironment) {
        linkRouterEnvironment = environment
        linkRouterServices = LinkRouterServices(environment: environment)
        settingsSurface = ModuleSettingsContribution(
            id: "link-router.settings",
            moduleID: Self.moduleID,
            displayName: "Link Router",
            symbolName: "arrow.triangle.branch",
            displayOrder: 100,
            view: AnyView(
                LinkRouterSettingsView()
                    .environmentObject(environment)
                    .environmentObject(environment.settingsStore)
                    .environmentObject(environment.browserCatalog)
                    .environmentObject(environment.historyStore)
            )
        )
    }

    var settingsContribution: ModuleSettingsContribution { settingsSurface }
    var menuContributions: [ModuleMenuContribution] {
        [linkRouterEnvironment.menuProvider.contribution]
    }
    var statusItemConfiguration: ModuleStatusItemConfiguration {
        linkRouterEnvironment.menuProvider.statusItemConfiguration
    }
    var servicesProvider: NSObject { linkRouterServices }

    func start() async throws {
        guard !isStarted else { return }
        isStarted = true
        await linkRouterEnvironment.start()
    }

    func stop() async {
        guard isStarted else { return }
        isStarted = false
        await linkRouterEnvironment.stop()
    }

    func canHandleIncomingURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https" || CustomURLCommand.supports(url)
    }

    func handleIncomingURLs(_ urls: [URL]) {
        let customCommands = urls.filter(CustomURLCommand.supports)
        let webURLs = urls.filter { !CustomURLCommand.supports($0) }
        customCommands.forEach(handleCustomCommand)
        if !webURLs.isEmpty {
            routeIncoming(webURLs, trigger: .systemLink)
        }
    }

    func canHandleHandoffActivity(_ activity: NSUserActivity) -> Bool {
        activity.activityType == NSUserActivityTypeBrowsingWeb && activity.webpageURL != nil
    }

    func handleHandoffActivity(_ activity: NSUserActivity) {
        guard let url = activity.webpageURL else { return }
        routeIncoming([url], trigger: .handoff)
    }

    func presentOnboardingIfNeeded() {
        if UserDefaults.standard.integer(forKey: LinkRouterWindowController.onboardingVersionKey)
            < LinkRouterWindowController.currentOnboardingVersion
        {
            linkRouterEnvironment.windows.showOnboarding()
        }
    }

    func prepareForApplicationTermination() async {
        try? await linkRouterEnvironment.historyStore.flush()
    }

    private func routeIncoming(_ urls: [URL], trigger: RouterTrigger) {
        let source = SourceAppResolver.shared.resolve()
        let eventModifiers = NSEvent.modifierFlags
        Task {
            await linkRouterEnvironment.settingsStore.loadIfNeeded()
            let settings = linkRouterEnvironment.settingsStore.settings.linkRouter
            linkRouterEnvironment.routingLogger.isEnabled = settings.logLevel != .off
            let request: RouteRequest
            if settings.isEnabled {
                request = RouteRequest(
                    urls: urls,
                    sourceApplication: source,
                    trigger: trigger
                )
            } else {
                linkRouterEnvironment.routingLogger.log(
                    .warning,
                    stage: "Router",
                    "Routing rules and App Links are paused; forwarding URLs to the configured primary target."
                )
                request = RouteRequest(
                    urls: urls,
                    sourceApplication: source,
                    trigger: trigger,
                    forcedTarget: settings.primaryTarget,
                    bypassRules: true
                )
            }
            await linkRouterEnvironment.coordinator.route(
                request,
                eventModifiers: eventModifiers
            )
        }
    }

    private func handleCustomCommand(_ url: URL) {
        let eventModifiers = NSEvent.modifierFlags
        Task {
            do {
                await linkRouterEnvironment.settingsStore.loadIfNeeded()
                await linkRouterEnvironment.browserCatalog.loadApplicationsIfNeeded()
                let command = try CustomURLCommand(
                    url: url,
                    browserCatalog: linkRouterEnvironment.browserCatalog
                )
                switch command.action {
                case .open(let incomingRequest):
                    var request = incomingRequest
                    request.sourceApplication = SourceAppResolver.shared.resolve()
                    await linkRouterEnvironment.coordinator.route(
                        request,
                        eventModifiers: eventModifiers
                    )
                case .cleanAndCopy(let commandURL):
                    linkRouterEnvironment.coordinator.copySanitizedURL(commandURL)
                case .showSettings:
                    WindowPresenter.shared.showSettings()
                case .showHistory:
                    linkRouterEnvironment.windows.showHistory()
                }
            } catch {
                linkRouterEnvironment.routingLogger.log(
                    .error,
                    stage: "Custom Command",
                    error.localizedDescription
                )
                NSAlert(error: error).runModal()
            }
        }
    }
}

extension ModuleRegistry {
    var linkRouterEnvironment: LinkRouterEnvironment? {
        module(ofType: LinkRouterModule.self)?.linkRouterEnvironment
    }
}

@MainActor
enum LinkRouterRuntime {
    static var environment: LinkRouterEnvironment {
        guard let environment = AppEnvironment.shared.moduleRegistry.linkRouterEnvironment else {
            preconditionFailure("Link Router is not registered in the PotliJi composition root.")
        }
        return environment
    }
}
