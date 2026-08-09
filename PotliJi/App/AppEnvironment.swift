import Foundation

@MainActor
final class AppEnvironment: ObservableObject {
    static let shared = AppEnvironment()

    let settingsStore: SettingsStore
    let moduleRegistry: ModuleRegistry
    let migrationReport: LegacyDataMigrationReport

    private init() {
        migrationReport = LegacyDataMigrator.migrate()
        settingsStore = SettingsStore()
        moduleRegistry = ModuleRegistry()

        let linkRouterEnvironment = LinkRouterEnvironment(
            settingsStore: settingsStore,
            migrationIssues: migrationReport.issues
        )
        let linkRouterModule = LinkRouterModule(environment: linkRouterEnvironment)
        do {
            try moduleRegistry.register(linkRouterModule)
        } catch {
            preconditionFailure("The application composition root registered duplicate modules: \(error)")
        }
    }

    func start() async {
        await settingsStore.loadIfNeeded()
        await moduleRegistry.startAll()
    }

    func prepareForTermination() async {
        try? await settingsStore.saveImmediately()
        await moduleRegistry.prepareForApplicationTermination()
    }
}
