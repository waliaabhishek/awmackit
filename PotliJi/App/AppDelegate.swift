import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let environment = AppEnvironment.shared
    private lazy var statusMenuController = StatusMenuController(
        registry: environment.moduleRegistry
    )
    private lazy var servicesProvider = AppServicesProvider(
        registry: environment.moduleRegistry
    )
    private lazy var lifecycleCoordinator = ApplicationLifecycleCoordinator(
        startOperation: { [weak self] in
            guard let self else { return }
            await self.environment.start()
        },
        stopOperation: { [weak self] in
            guard let self else { return }
            await self.environment.prepareForTermination()
        }
    )
    private var isFinishingTermination = false
    private var didFinishStarting = false
    private var pendingURLs: [URL] = []
    private var pendingHandoffActivities: [NSUserActivity] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        ApplicationActivationController.shared.start()
        NSApp.servicesProvider = servicesProvider
        NSUpdateDynamicServices()

        lifecycleCoordinator.beginStartup { [weak self] in
            self?.finishStartup()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if didFinishStarting {
            _ = environment.moduleRegistry.dispatchIncomingURLs(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }

    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        if didFinishStarting {
            return environment.moduleRegistry.dispatchHandoff(userActivity)
        }
        let canHandle = environment.moduleRegistry
            .capabilities((any HandoffHandling).self, runningOnly: false)
            .contains { $0.canHandleHandoffActivity(userActivity) }
        if canHandle {
            pendingHandoffActivities.append(userActivity)
        }
        return canHandle
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusMenuController.temporarilyReveal()
        if !flag { WindowPresenter.shared.showSettings() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isFinishingTermination else { return .terminateLater }
        isFinishingTermination = true
        Task { @MainActor in
            await lifecycleCoordinator.prepareForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func finishStartup() {
        didFinishStarting = true

        if !pendingURLs.isEmpty {
            _ = environment.moduleRegistry.dispatchIncomingURLs(pendingURLs)
            pendingURLs.removeAll()
        }
        for activity in pendingHandoffActivities {
            _ = environment.moduleRegistry.dispatchHandoff(activity)
        }
        pendingHandoffActivities.removeAll()

        statusMenuController.start()
        if environment.moduleRegistry
            .capabilities((any StatusItemProviding).self)
            .first?
            .statusItemConfiguration
            .isVisible() == false
        {
            statusMenuController.temporarilyReveal()
        }

        for provider in environment.moduleRegistry.capabilities((any OnboardingProviding).self) {
            provider.presentOnboardingIfNeeded()
        }
    }
}
