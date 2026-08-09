import AppKit
import SwiftUI

@MainActor
final class LinkRouterWindowController {
    static let onboardingVersionKey = AppIdentity.onboardingVersionKey
    static let currentOnboardingVersion = 2

    private unowned let environment: LinkRouterEnvironment
    private let presenter: WindowPresenter

    init(environment: LinkRouterEnvironment, presenter: WindowPresenter = .shared) {
        self.environment = environment
        self.presenter = presenter
    }

    func showHistory() {
        presenter.showWindow(
            id: "link-router.history",
            title: "Link History",
            size: NSSize(width: 820, height: 520)
        ) {
            AnyView(
                HistoryView()
                    .environmentObject(self.environment)
                    .environmentObject(self.environment.historyStore)
                    .frame(minWidth: 760, minHeight: 480, alignment: .top)
            )
        }
    }

    func showRoutingLog() {
        presenter.showWindow(
            id: "link-router.routing-log",
            title: "Routing Log",
            size: NSSize(width: 820, height: 520)
        ) {
            AnyView(
                RoutingLogView()
                    .environmentObject(self.environment.routingLogger)
                    .frame(minWidth: 760, minHeight: 480, alignment: .top)
            )
        }
    }

    func showOnboarding() {
        presenter.showWindow(
            id: "link-router.onboarding",
            title: "Welcome to PotliJi",
            size: NSSize(width: 760, height: 610)
        ) {
            AnyView(
                OnboardingView { [weak self] in
                    UserDefaults.standard.set(
                        Self.currentOnboardingVersion,
                        forKey: Self.onboardingVersionKey
                    )
                    self?.presenter.closeWindow(id: "link-router.onboarding")
                }
                .environmentObject(self.environment)
                .environmentObject(self.environment.settingsStore)
                .environmentObject(self.environment.browserCatalog)
            )
        }
    }
}
