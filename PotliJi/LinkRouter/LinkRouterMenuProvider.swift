import AppKit
import Combine
import LinkRouterCore

@MainActor
final class LinkRouterMenuProvider: NSObject {
    private unowned let environment: LinkRouterEnvironment

    init(environment: LinkRouterEnvironment) {
        self.environment = environment
    }

    var contribution: ModuleMenuContribution {
        ModuleMenuContribution(id: "link-router.commands", displayOrder: 100) { [weak self] in
            self?.makeItems() ?? []
        }
    }

    var statusItemConfiguration: ModuleStatusItemConfiguration {
        let updates = Publishers.Merge3(
            environment.settingsStore.$settings.map { _ in () },
            environment.browserCatalog.$browsers.map { _ in () },
            environment.browserCatalog.$profiles.map { _ in () }
        )
        .eraseToAnyPublisher()

        return ModuleStatusItemConfiguration(
            isVisible: { [weak self] in
                self?.environment.settingsStore.settings.linkRouter.showMenuBarIcon ?? true
            },
            toolTip: "PotliJi — Link Router",
            updateButton: { [weak self] button in self?.update(button) },
            updates: updates
        )
    }

    private func makeItems() -> [NSMenuItem] {
        let settings = environment.settingsStore.settings.linkRouter
        var items: [NSMenuItem] = []

        let enabled = NSMenuItem(
            title: "Automatic Routing Enabled",
            action: #selector(toggleEnabled(_:)),
            keyEquivalent: ""
        )
        enabled.target = self
        enabled.state = settings.isEnabled ? .on : .off
        items.append(enabled)

        let isDefaultBrowser = DefaultBrowserManager().isPotliJiDefaultBrowser
        let defaultItem = NSMenuItem(
            title: isDefaultBrowser ? "PotliJi Is the Default Browser" : "Use PotliJi as Default Browser",
            action: isDefaultBrowser ? nil : #selector(makeDefaultBrowser(_:)),
            keyEquivalent: ""
        )
        defaultItem.target = isDefaultBrowser ? nil : self
        defaultItem.state = isDefaultBrowser ? .on : .off
        defaultItem.isEnabled = !isDefaultBrowser
        items.append(defaultItem)
        items.append(.separator())

        items.append(
            browserSubmenu(
                title: "Primary Browser",
                selected: settings.primaryTarget,
                action: #selector(selectPrimaryTarget(_:))
            ))
        let pickerHint = NSMenuItem(
            title: browserPickerHint(settings.browserPickerModifier),
            action: nil,
            keyEquivalent: ""
        )
        pickerHint.isEnabled = false
        items.append(pickerHint)
        items.append(.separator())

        let openClipboard = NSMenuItem(
            title: "Open URL from Clipboard",
            action: #selector(openClipboardURL(_:)),
            keyEquivalent: "o"
        )
        openClipboard.keyEquivalentModifierMask = [.command, .shift]
        openClipboard.target = self
        items.append(openClipboard)

        let cleanClipboard = NSMenuItem(
            title: "Clean and Copy URL from Clipboard",
            action: #selector(cleanClipboardURL(_:)),
            keyEquivalent: "c"
        )
        cleanClipboard.keyEquivalentModifierMask = [.command, .shift]
        cleanClipboard.target = self
        items.append(cleanClipboard)

        let songlink = NSMenuItem(
            title: "Copy Songlink for Clipboard URL",
            action: #selector(copySonglink(_:)),
            keyEquivalent: ""
        )
        songlink.target = self
        items.append(songlink)
        items.append(.separator())

        let history = NSMenuItem(title: "History…", action: #selector(showHistory(_:)), keyEquivalent: "h")
        history.keyEquivalentModifierMask = [.command]
        history.target = self
        items.append(history)

        let log = NSMenuItem(title: "Routing Log…", action: #selector(showLog(_:)), keyEquivalent: "l")
        log.keyEquivalentModifierMask = [.command, .option]
        log.target = self
        items.append(log)
        return items
    }

    private func update(_ button: NSStatusBarButton) {
        let settings = environment.settingsStore.settings.linkRouter
        switch settings.menuBarIconStyle {
        case .activeBrowser:
            let target = resolvePrimaryTarget(settings.primaryTarget)
            let image =
                (environment.browserCatalog.icon(for: target).copy() as? NSImage)
                ?? environment.browserCatalog.icon(for: target)
            image.size = NSSize(width: 18, height: 18)
            image.isTemplate = false
            button.image = image
        case .link:
            button.image = NSImage(systemSymbolName: "link", accessibilityDescription: "Link Router")
            button.image?.isTemplate = true
        case .compass:
            button.image = NSImage(systemSymbolName: "safari", accessibilityDescription: "Link Router")
            button.image?.isTemplate = true
        case .arrowTurn:
            button.image = NSImage(
                systemSymbolName: "arrow.triangle.branch",
                accessibilityDescription: "Link Router"
            )
            button.image?.isTemplate = true
        }
    }

    private func browserSubmenu(title: String, selected: RouteTarget, action: Selector) -> NSMenuItem {
        let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        submenu.addItem(targetMenuItem(.prompt, selected: selected, action: action, index: nil))
        submenu.addItem(.separator())

        for (index, target) in environment.browserCatalog.allTargets.enumerated() {
            submenu.addItem(
                targetMenuItem(
                    target,
                    selected: selected,
                    action: action,
                    index: index < 9 ? index + 1 : nil
                ))
        }
        root.submenu = submenu
        return root
    }

    private func targetMenuItem(
        _ target: RouteTarget,
        selected: RouteTarget,
        action: Selector,
        index: Int?
    ) -> NSMenuItem {
        let item = NSMenuItem(title: target.displayName, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = target.id
        item.state = target.id == selected.id ? .on : .off
        if let index {
            item.keyEquivalent = String(index)
            item.keyEquivalentModifierMask = [.option]
        }
        if target.kind != .prompt {
            let image =
                (environment.browserCatalog.icon(for: target).copy() as? NSImage)
                ?? environment.browserCatalog.icon(for: target)
            image.size = NSSize(width: 16, height: 16)
            item.image = image
        }
        return item
    }

    private func target(id: String) -> RouteTarget? {
        if id == RouteTarget.prompt.id { return .prompt }
        return environment.browserCatalog.target(withID: id)
    }

    private func resolvePrimaryTarget(_ target: RouteTarget) -> RouteTarget {
        switch target.kind {
        case .prompt, .primaryBrowser, .alternativeBrowser, .systemDefault:
            return environment.browserCatalog.browsers.first?.routeTarget ?? .prompt
        default:
            return target
        }
    }

    private func browserPickerHint(_ modifier: BrowserPickerModifier) -> String {
        guard modifier != .disabled else { return "Browser Picker Modifier Disabled" }
        return "Hold \(modifier.displayName) to Choose a Browser"
    }

    @objc private func toggleEnabled(_ sender: Any?) {
        environment.settingsStore.settings.linkRouter.isEnabled.toggle()
    }

    @objc private func makeDefaultBrowser(_ sender: Any?) {
        Task { @MainActor in
            do {
                let manager = DefaultBrowserManager()
                guard !manager.isPotliJiDefaultBrowser else { return }
                try await manager.setPotliJiAsDefaultBrowser()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc private func selectPrimaryTarget(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let target = target(id: id) else { return }
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            launch(target)
        } else {
            environment.settingsStore.settings.linkRouter.primaryTarget = target
        }
    }

    @objc private func openClipboardURL(_ sender: Any?) {
        guard let value = NSPasteboard.general.string(forType: .string) else {
            NSSound.beep()
            return
        }
        let urls = LinkRouterServices.extractURLs(from: value)
        guard !urls.isEmpty else {
            NSSound.beep()
            return
        }
        routeIncoming(urls, trigger: .clipboard)
    }

    @objc private func cleanClipboardURL(_ sender: Any?) {
        guard let value = NSPasteboard.general.string(forType: .string),
            let url = LinkRouterServices.extractURLs(from: value).first
        else {
            NSSound.beep()
            return
        }
        environment.coordinator.copySanitizedURL(url)
    }

    @objc private func copySonglink(_ sender: Any?) {
        guard let value = NSPasteboard.general.string(forType: .string),
            let url = LinkRouterServices.extractURLs(from: value).first
        else {
            NSSound.beep()
            return
        }
        let cleanSettings = environment.settingsStore.settings.linkRouter
        let sanitizer = URLSanitizer(
            additionalParameters: Set(cleanSettings.additionalTrackingParameters),
            allowedParameters: Set(cleanSettings.allowedTrackingParameters),
            removeTrackingParameters: cleanSettings.removeTrackingParameters,
            unwrapRedirects: cleanSettings.unwrapEmbeddedRedirects
        )
        let clean = sanitizer.sanitize(url).url.absoluteString
        let embedded =
            clean
            .replacingOccurrences(of: "https:", with: "https%3A", options: [.anchored])
            .replacingOccurrences(of: "http:", with: "http%3A", options: [.anchored])
        guard let songlink = URL(string: "https://song.link/\(embedded)") else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(songlink.absoluteString, forType: .string)
    }

    @objc private func showHistory(_ sender: Any?) { environment.windows.showHistory() }
    @objc private func showLog(_ sender: Any?) { environment.windows.showRoutingLog() }

    private func routeIncoming(_ urls: [URL], trigger: RouterTrigger) {
        let source = SourceAppResolver.shared.resolve()
        let modifiers = NSEvent.modifierFlags
        Task {
            await environment.settingsStore.loadIfNeeded()
            let settings = environment.settingsStore.settings.linkRouter
            let request: RouteRequest
            if settings.isEnabled {
                request = RouteRequest(urls: urls, sourceApplication: source, trigger: trigger)
            } else {
                request = RouteRequest(
                    urls: urls,
                    sourceApplication: source,
                    trigger: trigger,
                    forcedTarget: settings.primaryTarget,
                    bypassRules: true
                )
            }
            await environment.coordinator.route(request, eventModifiers: modifiers)
        }
    }

    private func launch(_ target: RouteTarget) {
        guard target.kind != .prompt, let blankPage = URL(string: "about:blank") else { return }
        Task {
            do {
                try await environment.launcher.open(
                    urls: [blankPage],
                    target: target,
                    inBackground: false,
                    newWindow: false
                )
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}
