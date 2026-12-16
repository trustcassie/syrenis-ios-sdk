# Syrenis iOS SDK - Integration Guide

## Overview

The Syrenis iOS SDK provides consent and preference management for iOS applications with support for:

- Category-based consent (GDPR, custom consent models)
- IAB TCF v2.2 (Transparency and Consent Framework)
- GPP/MSPA (US state privacy laws)
- Google Consent Mode v2 integration
- Offline-first architecture with background retry
- SwiftUI and UIKit entry points

## Requirements

- iOS 15.0+
- Swift 5.9+
- Xcode 15+

## Installation

Add the Syrenis SDK to your project with Swift Package Manager. In Xcode, choose
**File → Add Package Dependencies** and enter `https://github.com/trustcassie/syrenis-ios-sdk.git`,
or add it to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/trustcassie/syrenis-ios-sdk.git", from: "1.1.0")
]
```

Then link the products your app needs:

```swift
.target(
    name: "YourApp",
    dependencies: [
        .product(name: "SyrenisConsentCore", package: "syrenis-ios-sdk"),
        .product(name: "SyrenisConsentUI", package: "syrenis-ios-sdk"),
    ]
)
```

`SyrenisConsentCore` carries the client, contracts, storage and signalling. `SyrenisConsentUI` adds
the consent surfaces. Apps building their own UI can link `SyrenisConsentCore` alone.

The package has no third-party dependencies. It uses only system frameworks (Foundation, SwiftUI,
WebKit, Network, BackgroundTasks, LocalAuthentication and AppTrackingTransparency), so it adds no
version constraints to your dependency graph.

## Configuration Requirements

You will need three pieces of information from the Syrenis Platform:

- **`configBaseUrl`**: The CDN endpoint for fetching consent configuration (e.g., `https://cdn.syrenis.com`)
- **`tenantId`**: Your organization's tenant identifier
- **`containerId`**: The specific container GUID for your app

## Basic Integration

### 1. Initialize the SDK Client

Create a consent client once, at app start:

```swift
import SyrenisConsentCore
import SyrenisConsentUI

let client = SyrenisConsent.client(
    configBaseUrl: "https://cdn.syrenis.com",
    tenantId: "your-tenant-id"
)
```

Use `SyrenisConsent.client` rather than constructing `ConsentClient` directly. It installs the
default signal chain (Google Consent Mode, Google Tag Manager, GPP). `ConsentClient(sinks:)` defaults
to an empty chain, so a client built by hand records consent correctly but emits no signals at all.

### 2. Display the Consent UI

**SwiftUI** - use the `SyrenisConsentUI` view to handle the complete consent flow:

```swift
import SyrenisConsentUI

SyrenisConsentUI(
    client: client,
    containerId: "your-container-id",
    onComplete: { decisions in
        // User completed consent flow, or a valid prior decision was restored
    },
    onFailed: { reason in
        // Config load or consent flow failed
        print("Consent failed: \(reason)")
    }
)
```

**UIKit** - use `SyrenisConsent.present(from:)`. The SDK owns presentation and dismissal; your view
controller never touches `UIHostingController`:

```swift
SyrenisConsent.present(
    from: self,
    client: client,
    containerId: "your-container-id",
    onComplete: { decisions in
        // User completed consent flow
    },
    onFailed: { reason in
        print("Consent failed: \(reason)")
    }
)
```

Both entry points handle:
- Config loading in the background
- Determining if consent is needed
- Rendering the banner, preference centre, notice or TCF surfaces
- Biometric gating where the container requires it
- Recording decisions
- Offline queueing and retry

### 3. Enable Background Retry

Submissions queue when the device is offline. To let the SDK drain that queue in the background,
register its task identifier before launch finishes and add the same identifier to your
`Info.plist` under `BGTaskSchedulerPermittedIdentifiers`:

```swift
@main
struct YourApp: App {
    init() {
        BackgroundDrain.register(taskIdentifier: "com.yourcompany.yourapp.consent-flush")
    }
    // ...
}
```

The identifier is yours, not the SDK's: only your app can declare it in `Info.plist`. Without this
step queued submissions still drain when the app is next used, but not while it is backgrounded.

## Headless Mode (Custom UI)

If you're building your own consent UI instead of using the built-in surfaces, use the programmatic
API to record decisions:

### 1. Load Configuration

```swift
let client = SyrenisConsent.client(
    configBaseUrl: "https://cdn.syrenis.com",
    tenantId: "your-tenant-id"
)

let config = try await client.loadConfig(containerId: "your-container-id")
let container = config.container

// Use container.categories to build your custom UI
```

### 2. Record Decisions

When the user makes consent choices in your custom UI:

```swift
let decisions = [
    "analytics": true,
    "marketing": false,
    "functional": true,
]

try await client.recordDecision(
    decisions: decisions,
    capturedAtIso: ISO8601DateFormatter().string(from: Date())
)
```

The SDK automatically:
- Persists the decision locally
- Queues the submission for background retry
- Notifies registered listeners
- Updates consent signals

### 3. Clear everything

`clearConsent()` drops the stored category decision and every queued submission. To reset to a
first-launch state, use `clearAllConsent()`, which also removes every persisted `IABTCF_*`,
`IABGPP_*` and `IABUSPrivacy_*` key. Listeners are not notified; your consent flow notifies them
when it records the next decision.

```swift
await client.clearAllConsent()
```

### 4. IAB and US privacy without the UI

Encode and persist an IAB TCF or US privacy (GPP) decision from your own UI. Both calls use the
container loaded by `loadConfig` and its encode URLs, and throw if no configuration has been loaded.
IAB listeners fire when the keys are written.

```swift
let iab = try await client.updateIabConsent(
    decision: IabDecision(
        purposeConsents: [1, 2],
        purposeLegitimateInterests: [],
        vendorConsents: [2],
        vendorLegitimateInterests: [],
        specialFeatureOptins: []
    )
)

let us = try await client.updateUsConsent(
    decision: GppDecision(usnat: UsSectionDecision(saleOptOut: true, sharingOptOut: true))
)
```

The results are `.written` when the keys were persisted, `.queued` when the device is offline (the
encode retries from the queue), or `.encoderError` when the encoder rejected the request or the
container has no encode URL.

## Advanced Features

### Listen for Consent Changes

React to consent changes in real time. `ConsentEvents` is a process-wide registry, so listeners
outlive any single client:

```swift
import SyrenisConsentCore

final class AnalyticsManager {
    private var token: ConsentListenerToken?

    init() {
        token = ConsentEvents.addConsentListener { decisions in
            if decisions["analytics"] == true {
                self.enableAnalytics()
            } else {
                self.disableAnalytics()
            }
        }
    }

    deinit {
        if let token { ConsentEvents.removeListener(token) }
    }
}
```

Listeners are invoked synchronously on the notifying context, which may be a background task. Hop to
the main actor before touching UI. Each event is also posted to `NotificationCenter` as
`ConsentEvents.consentUpdatedNotification` for loosely-coupled observers.

For IAB containers, `ConsentEvents.addIabConsentListener` fires with a typed snapshot whenever the
`IABTCF_*` keys are successfully written.

### Google Consent Mode v2 Integration

**Prerequisite**: Firebase Analytics must be added to your app as a dependency. The Syrenis SDK does
not include Firebase, and reaches it through the ObjC runtime so a missing Firebase is a no-op rather
than a link error.

Add Firebase with Swift Package Manager, then enable automatic Consent Mode sync once at startup:

```swift
import SyrenisConsentCore

let firebaseAdapter = FirebaseConsentModeAutoApply()

// At startup, after creating the client:
firebaseAdapter.enable()
```

`enable()` reads the stored decision, applies signals immediately, and subscribes to `ConsentEvents`
so every later change re-applies. `disable()` removes the listener. Inspect `lastResult` to confirm
Firebase was reached.

Alternatively, route signals through the sink chain by supplying the applier when creating the
client, which uses the container's **authored** signal mapping rather than the built-in default:

```swift
let client = SyrenisConsent.client(
    configBaseUrl: "https://cdn.syrenis.com",
    tenantId: "your-tenant-id",
    consentModeApplier: FirebaseConsentModeApplier()
)
```

Use one or the other. If both are active, the auto-apply adapter writes last and its built-in
mapping wins over the container's.

### Sharing Consent With an Embedded WebView

Hybrid apps that show web content in a `WKWebView` can hand the native consent state to an in-page
web CMP so it skips its own prompt. Attach the passthrough on the main thread before loading a page:

```swift
import WebKit
import SyrenisConsentCore

WebViewConsent.attachConsent(to: webView)
```

The SDK installs its own navigation delegate, and on each finished navigation injects the persisted
IAB keys (TCF, GPP and the legacy US Privacy string) into the page's `localStorage`, plus a
`window.__syrenisConsent` bridge object.

**Origin trust.** By default only the FIRST origin the web view loads is trusted, and consent is
injected only for that origin. Pass an explicit allowlist when your content spans hosts:

```swift
WebViewConsent.attachConsent(
    to: webView,
    allowedOrigins: ["cms.example.com", "https://shop.example.com"]
)
```

Plain-HTTP origins are always refused. This matters more than it looks: consent state is
per-origin, so injecting into an untrusted page - a third-party iframe, an ad frame - hands your
users' consent to whoever served it.

**If you need your own navigation delegate**, `WKWebView` has exactly one, so setting yours after
`attachConsent` silently removes the passthrough. Keep it by calling `injectConsent` from your own
delegate. It takes the host to write to, which you get from an `OriginInjectionPolicy`: create one
per web view, with the same allowlist you would pass to `attachConsent` (empty for first-origin
trust), and ask it for each finished navigation.

```swift
final class MyNavigationDelegate: NSObject, WKNavigationDelegate {
    private let policy = OriginInjectionPolicy(allowedOrigins: ["cms.example.com"])

    @MainActor
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let trustedHost = policy.trustedHost(for: webView.url) else { return }
        WebViewConsent.injectConsent(into: webView, trustedHost: trustedHost)
    }
}
```

`trustedHost(for:)` returns the page's host when the page is `https` and trusted, and `nil`
otherwise. `injectConsent` writes only into a page that is `https` on that host: the script it runs
checks its own page before writing, so if the web view has moved to another page in the meantime,
that page gets nothing. Ports are ignored on both sides. To learn whether the page took the values,
pass `completion`, which is called on the main thread with `true` when they were written and
`false` otherwise (another host, not `https`, nothing stored yet, or the evaluation failed).

**Timing.** Injection happens when the navigation *finishes*, so a page reading consent at load time
sees nothing. Have your page read consent on a `DOMContentLoaded`-or-later hook, or listen for the
bridge to appear.

### App Tracking Transparency

For containers that configure an `att` block, the SDK manages the ATT flow: it renders the
pre-prompt or post-prompt copy the container authors, runs Apple's native authorization request, and
records the outcome.

The important part is enforcement. When the container links a category to ATT
(`att.linkedCategoryId`), that category **cannot be granted while the device permission withholds
it** - a denied or restricted ATT status forces it off, whatever the consent sheet said. This happens
inside `recordDecision`, so it applies to your own UI as well as the SDK's.

```swift
// Log the device's current status and let the SDK enforce the linked category
_ = try await client.checkAndLogAttStatus(
    attStatus,
    capturedAtIso: ISO8601DateFormatter().string(from: Date())
)
```

Add `NSUserTrackingUsageDescription` to your `Info.plist`; Apple requires it before the prompt will
show.

### Biometric Gating

A container can require device-owner authentication before consent is captured
(`biometricGating.mode = "decisions"`) or before an existing decision can be re-opened
(`mode = "resurface"`). The SDK owns the prompt: it runs before the decision, and abandoning it
means the decision does not happen - nothing is recorded and the surface stays where it is.

No integration work is required; it follows the container. Two things worth knowing:

- The SDK receives only the OS verdict - whether the device owner confirmed presence. It never sees
  biometric data.
- Hardware that cannot authenticate (no sensor, nothing enrolled) proceeds **ungated** rather than
  blocking consent capture.

### Google Tag Manager Events

When the container names `googleTagManager` in its `consentSignals` block, the SDK fires the analytics
events it authors as consent changes: `always` on every decision, `opt_in` on a transition to
granted, `opt_out` on a transition to denied.

This rides the same default sink chain as Consent Mode, so there is nothing to wire up. Transitions
are deduplicated per session, and the sink primes itself from stored consent at construction - without
which the first decision of every session would re-announce consent the user gave weeks ago.

### IAB TCF

For containers configured with `useIabTcf`, the SDK writes the standard `IABTCF_*` keys to
`UserDefaults.standard` - the surface IAB-certified ad SDKs read - so partner SDKs self-suppress
without any integration from you. Read them back with `IabConsentReader`.

Two behaviours to be aware of:

- **Encoding is server-side and queue-first.** The TC string does not exist at the moment the user
  decides; it is written when the queued encode drains. Do not gate app startup on it being present.
- **Google Additional Consent** (`IABTCF_AddtlConsent`) is emitted only when the container serves
  Google ATP providers and the user was shown them.

### Theming

Surfaces are themed from the container's theme tokens - colours and corner radius authored on the
Syrenis Platform - so the consent UI matches your brand without app changes. Call-to-action colours
are contrast-enforced against the background token, so a token that would fail WCAG contrast is
adjusted rather than rendered as authored.

### Offline-First with Bundled Fallback

For apps that must function without network connectivity, wrap the transport so a failed config
fetch falls back to a configuration shipped in your bundle:

```swift
let bundled = BundleFallbackConsentTransport(
    delegate: HttpConsentTransport(
        configBaseUrl: "https://cdn.syrenis.com",
        tenantId: "your-tenant-id"
    ),
    bundled: {
        guard let url = Bundle.main.url(forResource: "bundled-config", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? MobileContractsJson.parseConfigResponse(data)
    }
)

let client = ConsentClient(transport: bundled, store: UserDefaultsConsentStore())
```

The SDK attempts to fetch fresh config from the CDN but falls back to the bundled version when the
device is offline.

To keep the default sink chain as well, pass the bundled file to the factory instead of building the
transport yourself:

```swift
let client = SyrenisConsent.client(
    configBaseUrl: "https://cdn.syrenis.com",
    tenantId: "your-tenant-id",
    bundledConfigURL: Bundle.main.url(forResource: "bundled-config", withExtension: "json")
)
```

Only a network failure falls back to the bundle. A server error, such as an unknown container, is
never masked. A file that is missing or cannot be parsed counts as no bundle.

### Regional Override (Testing)

Override the geographic region for testing geo-specific consent flows:

```swift
SyrenisConsentUI(
    client: client,
    containerId: "your-container-id",
    region: "GB",   // Force UK consent rules
    onComplete: { decisions in }
)
```

In production the server resolves the region from CDN headers. The SDK never reads the device's
location: a consent submission carries the region the server resolved, when it resolved one.

### Re-opening the Preference Centre

To let users change a recorded decision, pass `forceShow: true`. This skips the
already-decided check and re-opens the surface pre-filled with their stored choices:

```swift
SyrenisConsentUI(
    client: client,
    containerId: "your-container-id",
    forceShow: true,
    onComplete: { decisions in }
)
```

## Public API Reference

### SyrenisConsent

The main entry point for all SDK functionality.

#### Client Creation

```swift
// Standard initialization, with the default signal chain installed
static func client(
    configBaseUrl: String? = nil,
    tenantId: String? = nil,
    store: ConsentStore = UserDefaultsConsentStore(),
    queue: SubmissionQueue? = nil,
    consentModeApplier: ConsentModeApplier = NoOpConsentModeApplier(),
    additionalSinks: [ConsentSink] = [],
    bundledConfigURL: URL? = nil
) -> ConsentClient
```

`bundledConfigURL` is optional. When set, a config fetch that fails with no network is answered from
that file. The default sink chain is the same either way.

#### Presentation

```swift
// UIKit: the SDK presents and dismisses itself
@discardableResult
static func present(
    from presenter: UIViewController,
    client: ConsentClient,
    containerId: String,
    store: ConsentStore = UserDefaultsConsentStore(),
    region: String? = nil,
    forceShow: Bool = false,
    animated: Bool = true,
    onComplete: @escaping ([String: Bool]) -> Void = { _ in },
    onFailed: @escaping (String) -> Void = { _ in }
) -> UIViewController

// For a host that owns presentation itself
static func flow(
    client: ConsentClient,
    containerId: String,
    store: ConsentStore = UserDefaultsConsentStore(),
    region: String? = nil,
    forceShow: Bool = false,
    onComplete: @escaping ([String: Bool]) -> Void = { _ in },
    onFailed: @escaping (String) -> Void = { _ in }
) -> ConsentFlowModel
```

### ConsentClient

Orchestrates configuration loading and decision recording. An `actor`, so calls are `await`ed.

```swift
actor ConsentClient {
    // Load container configuration from the CDN
    func loadConfig(containerId: String, region: String? = nil) async throws -> MobileConfigResponseV1

    // Check if consent is needed
    func needsConsent() throws -> Bool

    // Check if the banner should be shown (delegates to needsConsent)
    func shouldShowBanner() throws -> Bool

    // Record a consent decision
    func recordDecision(
        decisions: [String: Bool],
        capturedAtIso: String
    ) async throws

    // Drain the offline submission queue; returns the number handled
    func flushPending() async throws -> Int

    // Clear the stored decision AND every queued submission
    func clearConsent()

    // clearConsent plus every persisted IABTCF_*, IABGPP_* and IABUSPrivacy_* key
    func clearAllConsent()

    // Encode and persist an IAB TCF decision using the loaded config
    func updateIabConsent(decision: IabDecision) async throws -> IabEmitResult

    // Encode and persist a US privacy (GPP) decision using the loaded config
    func updateUsConsent(decision: GppDecision) async throws -> GppEmitResult

    // Whether a consent surface has ever been shown on this install
    func bannerShownState() -> BannerShownState

    // Resolved geography at last config load / last user decision
    func getLastDataDownloadedLocation() -> String?
    func getLastUserConsentedLocation() -> String?
}
```

### Reading Consent

```swift
// Facade reads, from the recorded decision. Pass `defaults:` if you use a custom suite.
let analyticsGranted = SyrenisConsent.isGranted("analytics")
let decided = SyrenisConsent.hasStoredDecision()
let categories = SyrenisConsent.categoryConsents()      // [String: Bool], empty when none
let signals = SyrenisConsent.consentModeSignals()       // default four-category mapping

// Category decisions
let store = UserDefaultsConsentStore()
let decisions = store.getConsent()?.decisions ?? [:]
let storedAnalyticsGranted = decisions["analytics"] == true

// IAB TCF state, read from the keys ad SDKs also read
let iab = IabConsentReader()
let tcString = iab.tcString()
let purposeOne = iab.isPurposeConsented(1)
let snapshot = iab.snapshot()
```

### Consent Events

```swift
// Category listeners: fire on every recorded decision, post-persist
static func addConsentListener(_ listener: @escaping ([String: Bool]) -> Void) -> ConsentListenerToken

// IAB listeners: fire on a successful IABTCF_* write
static func addIabConsentListener(_ listener: @escaping (IabConsentSnapshot) -> Void) -> ConsentListenerToken

// Policy link listeners: fire when the user taps a policy link in the preference centre.
// The SDK never opens the URL - your app decides between a browser, a WebView, or a native
// screen. With no listener registered a tap does nothing.
static func addPolicyLinkListener(_ listener: @escaping (PolicyLink, String) -> Void) -> ConsentListenerToken

// Remove any kind
static func removeListener(_ token: ConsentListenerToken)
```

### SyrenisConsentUI

High-level consent UI, for SwiftUI hosts.

```swift
struct SyrenisConsentUI: View {
    init(
        client: ConsentClient,
        containerId: String,
        store: ConsentStore = UserDefaultsConsentStore(),
        region: String? = nil,
        forceShow: Bool = false,
        attProvider: AttStatusProviding = SystemAttStatusProvider(),
        biometricAuthenticator: BiometricAuthenticating = SystemBiometricAuthenticator(),
        onComplete: @escaping ([String: Bool]) -> Void = { _ in },
        onFailed: @escaping (String) -> Void = { _ in }
    )
}
```

**Parameters:**
- `client`: Pre-configured `ConsentClient` instance
- `containerId`: Container GUID
- `store`: Consent storage; defaults to `UserDefaults`
- `region`: Optional geographic region override for testing
- `forceShow`: If true, always show UI regardless of prior consent (for preference centre flows)
- `attProvider` / `biometricAuthenticator`: Seams for testing; the defaults use the system frameworks
- `onComplete`: Called when consent is recorded or restored, receives the category decision map
- `onFailed`: Called when config load or orchestration fails

## Troubleshooting

### Issue: Banner Not Showing

**Check:**
1. Has consent already been collected? A valid prior decision completes the flow without UI, and
   `onComplete` receives the restored decisions. Pass `forceShow: true` to re-open it.
2. Is `shouldShowBanner()` returning false?
3. Is the container configured with `headless: true`?
4. Does the container author a `banner` block? Without one the flow fails with
   "Container missing banner configuration" - a container configuration problem, not an SDK fault.
5. Check Console.app for `com.syrenis.consent` messages.

### Issue: Consent Not Persisting

**Check:**
1. Are you `await`ing `recordDecision`? `ConsentClient` is an actor and the call is asynchronous
2. Check Console.app for submission queue messages under the `submission` category
3. Verify network connectivity for the background queue flush
4. Did you call `BackgroundDrain.register(taskIdentifier:)` with an identifier also listed in
   `Info.plist` under `BGTaskSchedulerPermittedIdentifiers`?

### Issue: Google Consent Mode Not Updating

**Check:**
1. Is Firebase Analytics added to your app as a dependency? Firebase is a hard requirement for
   Consent Mode integration; the SDK resolves it at runtime and no-ops when absent
2. Did you create the client with `SyrenisConsent.client`? A hand-built `ConsentClient` has an empty
   sink chain and emits nothing
3. Is `FirebaseConsentModeAutoApply.enable()` called at startup? Inspect `lastResult` for the reason
   if signals are not arriving
4. Does the container author a `consentSignals` block? Without one, no Consent Mode signals are
   emitted at all - the SDK does not fall back to a built-in mapping for the sink path
5. Check Firebase DebugView to verify consent parameters

### Issue: IAB Keys Not Appearing

**Check:**
1. IAB submission is queue-first: the `IABTCF_*` keys are written when the queued encode drains, not
   at the moment the decision is recorded. Call `flushPending()` or wait for the background drain
2. Is the container configured with `useIabTcf` and served an `iab` block?
3. Check Console.app for encode failures under the `submission` category

## Support

support@syrenis.com
