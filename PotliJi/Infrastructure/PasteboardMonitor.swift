import AppKit
import Foundation
import LinkRouterCore

@MainActor
final class PasteboardMonitor {
    private unowned let settingsStore: SettingsStore
    private unowned let logger: RoutingLogger
    private var timer: Timer?
    private var lastChangeCount = NSPasteboard.general.changeCount
    private var inspectionTask: Task<Void, Never>?

    init(settingsStore: SettingsStore, logger: RoutingLogger) {
        self.settingsStore = settingsStore
        self.logger = logger
    }

    func startIfNeeded() {
        guard settingsStore.settings.linkRouter.cleanCopiedLinks else {
            stop()
            return
        }
        if #available(macOS 15.4, *), NSPasteboard.general.accessBehavior == .alwaysDeny {
            settingsStore.settings.linkRouter.cleanCopiedLinks = false
            logger.log(
                .warning,
                stage: "Clipboard",
                "Automatic cleaning stayed off because pasteboard access is denied in System Settings."
            )
            stop()
            return
        }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.beginInspectionIfNeeded() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        inspectionTask?.cancel()
    }

    private func beginInspectionIfNeeded() {
        guard inspectionTask == nil else { return }
        inspectionTask = Task { @MainActor [weak self] in
            await self?.poll()
            self?.inspectionTask = nil
        }
    }

    private func poll() async {
        guard settingsStore.settings.linkRouter.cleanCopiedLinks else {
            lastChangeCount = NSPasteboard.general.changeCount
            return
        }

        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount

        let copiedValue: String?
        if #available(macOS 15.4, *) {
            do {
                let requestedPatterns: Set<PartialKeyPath<NSPasteboard.DetectedValues>> = [\.probableWebURL]
                let detectedPatterns = try await pasteboard.detectedPatterns(for: requestedPatterns)
                try Task.checkCancellation()
                guard detectedPatterns.contains(\.probableWebURL) else { return }
                copiedValue = try await pasteboard.detectedValues(for: requestedPatterns).probableWebURL
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch {
                if pasteboard.accessBehavior == .alwaysDeny {
                    settingsStore.settings.linkRouter.cleanCopiedLinks = false
                    stop()
                    logger.log(
                        .warning,
                        stage: "Clipboard",
                        "Automatic cleaning turned off because pasteboard access was denied."
                    )
                } else {
                    logger.log(.warning, stage: "Clipboard", error.localizedDescription)
                }
                return
            }
        } else {
            copiedValue = pasteboard.string(forType: .string)
        }

        guard !Task.isCancelled,
            settingsStore.settings.linkRouter.cleanCopiedLinks,
            let value = copiedValue?.trimmingCharacters(in: .whitespacesAndNewlines),
            value.utf8.count <= 16_384,
            let url = URL(string: value),
            let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme)
        else { return }

        let settings = settingsStore.settings.linkRouter
        let sanitizer = URLSanitizer(
            additionalParameters: Set(settings.additionalTrackingParameters),
            allowedParameters: Set(settings.allowedTrackingParameters),
            removeTrackingParameters: settings.removeTrackingParameters,
            unwrapRedirects: settings.unwrapEmbeddedRedirects
        )
        let sanitized = sanitizer.sanitize(url).url
        guard !Task.isCancelled,
            settingsStore.settings.linkRouter.cleanCopiedLinks,
            sanitized != url
        else { return }
        pasteboard.clearContents()
        pasteboard.setString(sanitized.absoluteString, forType: .string)
        lastChangeCount = pasteboard.changeCount
        logger.log(stage: "Clipboard", "Removed tracking data from a copied URL.")
    }
}
