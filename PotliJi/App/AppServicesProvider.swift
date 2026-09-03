import AppKit

/// macOS exposes one application-level Services provider. This bridge keeps
/// that host-owned object stable while forwarding each statically declared
/// selector to the module that registered it.
final class AppServicesProvider: NSObject {
    private let providersBySelector: [String: NSObject]

    @MainActor
    init(registry: ModuleRegistry) {
        providersBySelector = Dictionary(
            uniqueKeysWithValues: registry.servicesContributions().flatMap { contribution in
                contribution.selectors.map {
                    (NSStringFromSelector($0), contribution.provider)
                }
            }
        )
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector)
            || providersBySelector[NSStringFromSelector(selector)] != nil
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        providersBySelector[NSStringFromSelector(selector)]
            ?? super.forwardingTarget(for: selector)
    }
}
