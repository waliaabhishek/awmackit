import LinkRouterCore

enum LinkRouterSettingsCodec {
    static func migrate(
        _ settings: LinkRouterSettings,
        from schemaVersion: Int
    ) -> LinkRouterSettings {
        var migrated = settings
        if schemaVersion < 2 {
            let replacement = legacyAlternativeReplacement(in: migrated)
            migrated.rules = replacingLegacyAlternativeTargets(
                in: migrated.rules,
                with: replacement
            )
            if migrated.primaryTarget.kind == .alternativeBrowser {
                migrated.primaryTarget = replacement
            }
            if migrated.googleMeetTarget?.kind == .alternativeBrowser {
                migrated.googleMeetTarget = replacement
            }
            if migrated.youtubeTarget?.kind == .alternativeBrowser {
                migrated.youtubeTarget = replacement
            }
        }
        if schemaVersion < 3 {
            migrated.rules = migratingRulesToCurrentModel(migrated.rules)
        }
        if schemaVersion < 4 {
            migrated = migratingUnsupportedSafariPrivateTargets(migrated)
        }
        return migrated
    }

    static func validate(_ settings: LinkRouterSettings) throws {
        try RuleTransfer().validate(settings.rules)
    }

    static func migratingRulesToCurrentModel(
        _ rules: [LinkRule]
    ) -> [LinkRule] {
        rules.map { rule in
            var migrated = rule
            migrated.target = replacingUnsupportedSafariPrivateTarget(migrated.target)
            if migrated.urlMatcherGroups == nil {
                migrated.urlMatcherGroups =
                    migrated.urlMatchers.isEmpty
                    ? []
                    : [URLMatcherGroup(mode: .all, matchers: migrated.urlMatchers)]
            }
            if migrated.editorKind == nil {
                migrated.editorKind = .advanced
            }
            return migrated
        }
    }

    private static func legacyAlternativeReplacement(
        in settings: LinkRouterSettings
    ) -> RouteTarget {
        settings.alternativeTarget.kind == .alternativeBrowser
            ? .prompt
            : settings.alternativeTarget
    }

    private static func replacingLegacyAlternativeTargets(
        in rules: [LinkRule],
        with replacement: RouteTarget
    ) -> [LinkRule] {
        rules.map { rule in
            guard rule.target.kind == .alternativeBrowser else { return rule }
            var migrated = rule
            migrated.target = replacement
            return migrated
        }
    }

    private static func migratingUnsupportedSafariPrivateTargets(
        _ settings: LinkRouterSettings
    ) -> LinkRouterSettings {
        var migrated = settings
        migrated.primaryTarget = replacingUnsupportedSafariPrivateTarget(migrated.primaryTarget)
        migrated.alternativeTarget = replacingUnsupportedSafariPrivateTarget(migrated.alternativeTarget)
        migrated.rules = migratingRulesToCurrentModel(migrated.rules)
        migrated.browserPresentation.removeAll { $0.id == "app.com.apple.Safari.private" }

        if let target = migrated.googleMeetTarget, isUnsupportedSafariPrivateTarget(target) {
            migrated.googleMeetTarget = nil
        }
        if let target = migrated.youtubeTarget, isUnsupportedSafariPrivateTarget(target) {
            migrated.youtubeTarget = nil
            migrated.youtubeRoutingEnabled = false
        }
        return migrated
    }

    private static func replacingUnsupportedSafariPrivateTarget(
        _ target: RouteTarget
    ) -> RouteTarget {
        isUnsupportedSafariPrivateTarget(target) ? .prompt : target
    }

    private static func isUnsupportedSafariPrivateTarget(_ target: RouteTarget) -> Bool {
        target.bundleIdentifier == "com.apple.Safari" && target.openMode == .privateWindow
    }
}
