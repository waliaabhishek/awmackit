# Architecture

## Goal

The Link Router is implemented as a self-contained PotliJi module, not as a one-off application. It owns link-specific routing, browser discovery, prompt UI, privacy cleanup, and integrations while depending on a small host shell for lifecycle, settings, windows, and menu-bar presentation.

The naming hierarchy is deliberately shallow:

```text
PotliJi                         product and macOS application
├── Link Router                current module
└── File Router                future module; not implemented here
```

There is no second umbrella or intermediate suite layer. Product identity uses `PotliJi`, module-owned code uses its module name, and shared host infrastructure uses neutral `App*` or role-based names.

## Layering

### `LinkRouterCore`

A portable Swift package containing no AppKit or browser-launching code:

- Routing models.
- URL and source-application matchers.
- Ordered rule evaluation.
- Route targets.
- Redirect unwrapping.
- Tracking-parameter sanitization.
- Shortener registry.
- Native-app URL definitions and transforms.
- Rule import/export.

This package is the stable domain layer and should remain reusable by a command-line tester, future daemon/helper, or settings migration tool.

### Host application

`PotliJi/App` provides:

- `PotliJiApp` and the application delegate.
- `AppEnvironment`, the application composition root.
- `ModuleRegistry`, `AppModule`, and typed optional capabilities.
- Strongly typed, versioned JSON settings.
- The root Settings scene, status item, global Settings/Quit commands, and generic window presentation.

The composition root is the only host location that names concrete modules. Other host components use the registry or capability protocols. Future utilities register beside Link Router without adding behavior to `LinkRouterCoordinator`.

### Link Router infrastructure

`PotliJi/Infrastructure` provides macOS-specific adapters:

- Browser/application discovery through Launch Services and bundle metadata.
- Chromium, Firefox/Zen, and PWA profile discovery.
- Browser/profile/PWA launching.
- Default-browser registration.
- Source-application resolution.
- Short-link network resolution.
- JavaScriptCore URL transforms.
- History and diagnostics.
- Clipboard monitoring.
- Focus override storage.

### Link Router module

`PotliJi/LinkRouter` contains:

- `LinkRouterModule`, the PotliJi integration boundary.
- `LinkRouterEnvironment`, which owns browser discovery, routing, history, diagnostics, prompt UI, clipboard monitoring, and other Link Router dependencies.
- `LinkRouterMenuProvider` and `LinkRouterWindowController`, which keep routing-specific AppKit behavior inside the module.
- `LinkRouterCoordinator`, the routing pipeline.
- Custom URL command parsing.
- macOS Services.
- Prompt/settings/history/log UI.
- App Intents and Focus Filter intent.

### Extensions

- Safari, Chromium, and Firefox consume one shared WebExtension HTML/JavaScript source with browser-specific manifests.
- The Safari WebExtension is built as an app extension and embedded in the signed host app.
- The Share extension hands URLs to the host through the custom command scheme.
- Disposable developer distributions are generated for all three browsers; deterministic Chromium and Firefox ZIPs are produced separately for store upload.

## Routing pipeline

For each incoming URL, the coordinator performs:

```text
receive URL(s)
  → identify trigger and source application
  → apply modifier-key overrides
  → expand recognized short URL when enabled
  → unwrap embedded redirect when enabled
  → remove tracking data when enabled
  → evaluate ordered user rules
  → execute optional JavaScript transform
  → apply Google Meet / YouTube service routing
  → apply enabled native-app routing
  → resolve primary, alternative, Focus, or picker target
  → launch, copy, share, or discard
  → append local history and diagnostics
```

User rules precede built-in service/native-app routing. An explicitly forced target bypasses rules. Primary/alternative target resolution detects cycles and safely falls back to the picker.

## State and persistence

User data is stored under the user's Application Support directory:

```text
~/Library/Application Support/PotliJi/settings.json
~/Library/Application Support/PotliJi/link-history.json
```

Settings export includes module configuration and rules. It does not include history or diagnostics.

At startup, migration runs before either persistence store is created. The supported files from `~/Library/Application Support/PowerTools/` are copied into the canonical directory through temporary files and verified byte-for-byte; the historical directory is never deleted. Existing canonical files always win, while missing canonical files may be filled from historical data. Unsupported or unreadable historical files remain untouched.

Preferences previously scoped to `com.abhi.PowerTools` are copied key-by-key only when their canonical equivalents are absent. This covers onboarding state, picker position, the active Focus target, and the selected settings pane. Migrated `launchAtLogin` settings are reconciled after settings load. Default HTTP/HTTPS ownership is never migrated or seized; the user may need to select PotliJi once after the bundle-identifier change.

New integrations emit `potliji-link://` (or `potliji://` for product-level commands). The `powertools-link://` and `powertools://` schemes remain registered only as compatibility aliases and reach the same command parser.

The browser catalog is rebuilt from installed applications and browser support directories rather than persisted as authoritative state. Stored targets keep both stable identifiers and paths so custom applications continue to work when they are not classified as browsers.

## Module integration contract

PotliJi uses a statically linked first-party module platform. It does not discover or download bundles. The universal contract deliberately stays small:

```swift
@MainActor
protocol AppModule: AnyObject {
    var descriptor: ModuleDescriptor { get }
    var activationPolicy: ModuleActivationPolicy { get }
    var isEnabled: Bool { get }

    func start() async throws
    func stop() async
}
```

`ModuleDescriptor` supplies the stable identifier, display name, symbol, and deterministic order. `ModuleActivationPolicy` is either required or user-controlled. Installed means registered, enabled means allowed by that policy, running means `start()` completed, and failed carries an observable startup error. The registry rejects duplicate identifiers, makes start/stop idempotent, isolates startup failures, and stops modules in reverse deterministic order.

Optional typed capabilities currently cover:

- Module-owned Settings surfaces and menu contributions.
- Status-item presentation.
- Incoming URLs and Handoff activities.
- macOS Services.
- Onboarding presentation.
- Application-termination flushing.

There is no untyped event bus. `AppDelegate` queues early URL/Handoff events until module startup completes, then dispatches them deterministically through the registry. App Intents remain statically declared by Link Router and resolve its active environment through the registered `LinkRouterModule` boundary.

The host centralizes:

- Menu-bar ownership.
- Global Settings and Quit commands.
- Root Settings composition.
- Generic window creation and reuse.
- Settings migration and export.
- Product-level infrastructure that may be added explicitly in the future.

Link Router owns:

- HTTP/HTTPS and custom command handling.
- Browser and profile catalog.
- Link rules and transformations.
- Link prompt.
- Link privacy and native-app routing.
- Browser/share/service/shortcut integrations.
- Launch-at-login reconciliation for its current setting.
- Link history and routing-diagnostic persistence.

Link Router uses the required activation policy. Its “Apply automatic routing” setting changes routing behavior; it does not stop the module or prevent system links, Services, extensions, and commands from being received.

## Settings and menu composition

PotliJi owns one root Settings scene. The root discovers stable `ModuleSettingsContribution` values from registered modules and presents an empty or failed state when appropriate. Link Router caches and supplies its existing multi-pane settings root with its own environment dependencies injected, so host code does not construct Link Router panes.

The status-menu controller owns the `NSStatusItem`, contribution ordering, separators, and global Settings/Quit items. Link Router’s provider builds browser selection, clipboard, history, routing-log, and default-handler items and supplies its current icon presentation. A later module adds another contribution without editing Link Router menu code.

`PotliJiSettings` remains a strongly typed, versioned top-level model. Module settings are explicit fields such as `linkRouter`; a future module adds its own field with a schema-version increment and tested migration. Link Router rule import/export is owned by `LinkRouterSettingsManager`. The existing all-settings JSON format and migrations remain intact.

## Adding a first-party module

1. Implement `AppModule` and only the optional capability protocols the module needs.
2. Create a module-owned environment for its lifecycle and dependencies.
3. Register the module once in `AppEnvironment`, with a unique stable identifier and deterministic order.
4. Supply a cached settings contribution and/or menu contributions when needed.
5. Add typed persisted settings through an explicit schema migration.
6. Add fixture-backed lifecycle, contribution, and event-dispatch tests plus module-specific tests.

No Link Router file should need modification. Module Platform v1 deliberately does not include dynamic loading, third-party plugins, installation/removal, a marketplace, a generic dependency-injection framework, or a generic event bus.

## Concurrency model

macOS UI and Launch Services operations are main-actor isolated. Short-link requests use async URLSession APIs. The portable core uses value types and is `Sendable`.

JavaScript transforms currently execute synchronously through JavaScriptCore because they are user-authored local configuration. Treat imported rule files as executable configuration and review scripts before importing them. A hardened public release should add an execution deadline or move transforms behind a killable helper process.

## Extending the router

Prefer new capability behind protocols or small adapters rather than expanding the coordinator indefinitely. Likely future seams include:

- `BrowserDiscovering`
- `URLLaunching`
- `ShortURLResolving`
- `URLTransforming`
- `HistoryPersisting`
- `PermissionChecking`

Those interfaces would also make full macOS integration tests easier to run with deterministic fakes.
