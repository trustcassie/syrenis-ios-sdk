# Syrenis iOS Consent SDK

The Syrenis mobile consent SDK for iOS. It presents a themed consent experience (category sheet,
IAB TCF v2.2 banner and preference centre, or a US "Do Not Sell or Share" screen, depending on
your container's configuration), gates your tracking SDKs on the user's decision, and forwards
that decision as the signals the ad-tech ecosystem reads: IAB TCF/GPP strings and Google Consent
Mode v2. Every decision is captured as a consent receipt and submitted to the Syrenis Platform,
including automatic offline queueing and retry.

## Requirements

iOS 15.0+, Swift 5.9+, Xcode 15+. Swift Package Manager is the only supported install path.

The package has zero third-party dependencies, using only system frameworks (Foundation, SwiftUI,
WebKit, Network, BackgroundTasks, LocalAuthentication and AppTrackingTransparency where
available).

## Installation

Add the package in Xcode (**File → Add Package Dependencies**) or in your `Package.swift`:

```swift
.package(url: "https://github.com/trustcassie/syrenis-ios-sdk.git", from: "1.1.0")
```

## Products

Two libraries:

- `SyrenisConsentCore`: contracts, consent client, storage, offline queue and the signal chain.
- `SyrenisConsentUI`: the SwiftUI consent surfaces.

Apps building their own UI against the programmatic API can link `SyrenisConsentCore` alone.

## Privacy manifest

The SDK ships its own `PrivacyInfo.xcprivacy`. It declares no tracking and no tracking domains,
and no device identifier is collected. It does declare the consent choices themselves, and the
coarse region the server resolved for the decision, both for app functionality only. Your app's
privacy report aggregates these, so review them against your own submission.

## Documentation

Installation, configuration and integration are covered in
[docs/integration-guide.md](docs/integration-guide.md), including theming, App Tracking
Transparency, IAB TCF, US privacy (GPP), offline behavior and the headless programmatic API.

## License

See [LICENSE](LICENSE).
