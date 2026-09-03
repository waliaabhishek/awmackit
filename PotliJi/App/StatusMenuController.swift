import AppKit
import Combine

enum StatusItemVisibilityPolicy {
    static func shouldShow(
        isTemporarilyVisible: Bool,
        menuContributingModuleCount: Int,
        primaryProviderIsVisible: Bool?
    ) -> Bool {
        isTemporarilyVisible
            || menuContributingModuleCount > 1
            || (primaryProviderIsVisible ?? true)
    }
}

@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private unowned let registry: ModuleRegistry
    private var statusItem: NSStatusItem?
    private var isTemporarilyVisible = false
    private var cancellables = Set<AnyCancellable>()
    private var moduleCancellables = Set<AnyCancellable>()
    private let menu = NSMenu()

    init(registry: ModuleRegistry) {
        self.registry = registry
        super.init()
        menu.delegate = self
    }

    func start() {
        registry.$states
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.bindModuleUpdates()
                    self?.reconcileStatusItem()
                }
            }
            .store(in: &cancellables)
        bindModuleUpdates()
        reconcileStatusItem()
    }

    func temporarilyReveal(seconds: TimeInterval = 5) {
        isTemporarilyVisible = true
        ensureStatusItem()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.isTemporarilyVisible = false
            self?.reconcileStatusItem()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    private var statusConfiguration: ModuleStatusItemConfiguration? {
        registry.capabilities((any StatusItemProviding).self)
            .first?
            .statusItemConfiguration
    }

    private func bindModuleUpdates() {
        moduleCancellables.removeAll()
        for provider in registry.capabilities((any StatusItemProviding).self) {
            provider.statusItemConfiguration.updates
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.reconcileStatusItem() }
                .store(in: &moduleCancellables)
        }
    }

    private func reconcileStatusItem() {
        let contributingModuleCount = Set(registry.menuContributions().map(\.id.moduleID)).count
        let shouldShow = StatusItemVisibilityPolicy.shouldShow(
            isTemporarilyVisible: isTemporarilyVisible,
            menuContributingModuleCount: contributingModuleCount,
            primaryProviderIsVisible: statusConfiguration?.isVisible()
        )
        if shouldShow {
            ensureStatusItem()
        } else if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        updateButtonAppearance()
    }

    private func ensureStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        statusItem = item
        updateButtonAppearance()
    }

    private func updateButtonAppearance() {
        guard let button = statusItem?.button else { return }
        if let configuration = statusConfiguration {
            button.toolTip = configuration.toolTip
            configuration.updateButton(button)
        } else {
            button.toolTip = "PotliJi"
            button.image = NSImage(
                systemSymbolName: "shippingbox",
                accessibilityDescription: "PotliJi"
            )
            button.image?.isTemplate = true
        }
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        let contributions = registry.menuContributions()

        for contribution in contributions {
            let items = contribution.makeItems()
            guard !items.isEmpty else { continue }
            if !menu.items.isEmpty, menu.items.last?.isSeparatorItem == false {
                menu.addItem(.separator())
            }
            items.forEach(menu.addItem)
        }

        if !menu.items.isEmpty, menu.items.last?.isSeparatorItem == false {
            menu.addItem(.separator())
        }
        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(showSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        menu.addItem(
            NSMenuItem(
                title: "Quit PotliJi",
                action: #selector(NSApplication.terminate(_:)),
                keyEquivalent: "q"
            ))
    }

    @objc private func showSettings(_ sender: Any?) {
        WindowPresenter.shared.showSettings()
    }
}
