import SwiftUI

struct AppSettingsRootView: View {
    @ObservedObject var registry: ModuleRegistry

    private var contributions: [RegisteredModuleSettingsContribution] {
        registry.settingsContributions()
    }

    var body: some View {
        switch contributions.count {
        case 0:
            ContentUnavailableView(
                "No Module Settings",
                systemImage: "puzzlepiece.extension",
                description: Text("Installed modules have not provided any settings surfaces.")
            )
            .frame(width: 520, height: 320)
        case 1:
            settingsSurface(contributions[0])
        default:
            TabView {
                ForEach(contributions, id: \.id) { contribution in
                    settingsSurface(contribution)
                        .tabItem {
                            Label(
                                contribution.descriptor.displayName,
                                systemImage: contribution.descriptor.symbolName
                            )
                        }
                        .tag(contribution.id)
                }
            }
        }
    }

    @ViewBuilder
    private func settingsSurface(_ contribution: RegisteredModuleSettingsContribution) -> some View {
        if case .failed(let failure) = contribution.state {
            ContentUnavailableView(
                "\(contribution.descriptor.displayName) Is Unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text(failure.message)
            )
            .frame(width: 520, height: 320)
        } else {
            contribution.view
        }
    }
}
