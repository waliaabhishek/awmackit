import AppKit
import SwiftUI

@MainActor
final class WindowPresenter {
    static let shared = WindowPresenter()
    private var windows: [String: NSWindow] = [:]

    func showSettings() {
        ApplicationActivationController.shared.prepareForUserWindow()
        guard let applicationMenu = NSApp.mainMenu?.items.first?.submenu,
            let settingsMenuItemIndex = applicationMenu.items.firstIndex(where: {
                $0.keyEquivalent == ","
                    && $0.keyEquivalentModifierMask.contains(.command)
            })
        else {
            ApplicationActivationController.shared.presentationFailed()
            assertionFailure("SwiftUI did not install the Settings menu item")
            NSSound.beep()
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            applicationMenu.performActionForItem(at: settingsMenuItemIndex)
        }
    }

    func showWindow(
        id: String,
        title: String,
        size: NSSize,
        rootView: () -> AnyView
    ) {
        ApplicationActivationController.shared.prepareForUserWindow()
        if let existing = windows[id] {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.center()
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: rootView())
        window.contentMinSize = NSSize(
            width: min(size.width, 760),
            height: min(size.height, 480)
        )
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        windows[id] = window
    }

    func closeWindow(id: String) {
        windows[id]?.close()
    }
}
