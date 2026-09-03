import ServiceManagement

@MainActor
final class LinkRouterEnvironment: ObservableObject {
    let settingsStore: SettingsStore
    let browserCatalog: BrowserCatalog
    let historyStore: HistoryStore
    let routingLogger: RoutingLogger

    private let migrationIssues: [String]

    lazy var launcher = BrowserLauncher(browserCatalog: browserCatalog)
    lazy var promptController = BrowserPromptController { [unowned self] target in
        browserCatalog.icon(for: target)
    }
    lazy var coordinator = LinkRouterCoordinator(
        settingsStore: settingsStore,
        browserCatalog: browserCatalog,
        launcher: launcher,
        historyStore: historyStore,
        logger: routingLogger,
        promptController: promptController
    )
    lazy var routingGateway = LinkRouterRoutingGateway(
        settingsStore: settingsStore,
        logger: routingLogger
    ) { [unowned self] request, eventModifiers in
        await coordinator.route(request, eventModifiers: eventModifiers)
    }
    lazy var pasteboardMonitor = PasteboardMonitor(
        settingsStore: settingsStore,
        logger: routingLogger
    )
    lazy var settingsManager = LinkRouterSettingsManager(settingsStore: settingsStore)
    lazy var windows = LinkRouterWindowController(environment: self)
    lazy var menuProvider = LinkRouterMenuProvider(environment: self)

    init(
        settingsStore: SettingsStore,
        migrationIssues: [String] = [],
        browserCatalog: BrowserCatalog = BrowserCatalog(),
        historyStore: HistoryStore = HistoryStore(),
        routingLogger: RoutingLogger = RoutingLogger()
    ) {
        self.settingsStore = settingsStore
        self.migrationIssues = migrationIssues
        self.browserCatalog = browserCatalog
        self.historyStore = historyStore
        self.routingLogger = routingLogger
    }

    func start() async {
        async let refreshCatalog: Void = browserCatalog.loadApplicationsIfNeeded()
        async let loadHistory: Void = historyStore.loadIfNeeded()
        _ = await (refreshCatalog, loadHistory)

        for issue in migrationIssues {
            routingLogger.log(.warning, stage: "Data Migration", issue)
        }

        reconcileLaunchAtLogin()
        routingGateway.start()
        pasteboardMonitor.startIfNeeded()
        browserCatalog.refreshDetailsInBackground()
    }

    func stop() async {
        pasteboardMonitor.stop()
        await routingGateway.stopAndDrain()
        try? await historyStore.flush()
    }

    func reconcileLaunchAtLogin() {
        guard #available(macOS 13.0, *) else { return }
        let shouldLaunch = settingsStore.settings.linkRouter.launchAtLogin
        do {
            if shouldLaunch, SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            } else if !shouldLaunch, SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            routingLogger.log(.warning, stage: "Login Item", error.localizedDescription)
        }
    }
}
