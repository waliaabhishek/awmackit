import Foundation
import LinkRouterCore

@MainActor
final class LinkRouterSettingsManager {
    private unowned let settingsStore: SettingsStore

    init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore
    }

    func importRules(from url: URL, replacingExisting: Bool) async throws {
        await settingsStore.loadIfNeeded()
        let imported = try await Task.detached(priority: .userInitiated) {
            let data = try BoundedFileReader.read(
                from: url,
                maximumBytes: RuleTransfer.maximumDocumentBytes
            )
            return try RuleTransfer().decode(data)
        }.value
        let migrated = LinkRouterSettingsCodec.migratingRulesToCurrentModel(imported)
        if replacingExisting {
            settingsStore.settings.linkRouter.rules = migrated
        } else {
            let existingIDs = Set(settingsStore.settings.linkRouter.rules.map(\.id))
            settingsStore.settings.linkRouter.rules.append(
                contentsOf: migrated.filter { !existingIDs.contains($0.id) }
            )
        }
    }

    func exportRules(to url: URL) async throws {
        await settingsStore.loadIfNeeded()
        let rules = settingsStore.settings.linkRouter.rules
        try await Task.detached(priority: .userInitiated) {
            try RuleTransfer().encode(rules).write(to: url, options: .atomic)
        }.value
    }
}
