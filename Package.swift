// swift-tools-version:5.9
import PackageDescription
import Foundation

// The published package ships Sources/ but not Tests/. SwiftPM refuses to load a manifest whose
// declared target has no source directory, so the test targets are declared only when the
// directory is present.
let testsAvailable = FileManager.default.fileExists(
    atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Tests").path
)

var targets: [Target] = [
    .target(
        name: "SyrenisConsentCore",
        resources: [.copy("PrivacyInfo.xcprivacy")] // Apple-mandatory SDK privacy manifest
    ),
    .target(name: "SyrenisConsentUI", dependencies: ["SyrenisConsentCore"]),
]

if testsAvailable {
    targets += [
        .testTarget(name: "SyrenisConsentCoreTests", dependencies: ["SyrenisConsentCore"]),
        .testTarget(name: "SyrenisConsentUITests", dependencies: ["SyrenisConsentUI"]),
    ]
}

let package = Package(
    name: "SyrenisConsent",
    // watchOS/tvOS/visionOS deliberately not declared: out of scope for the mobile consent SDK.
    // macOS is included so the core library unit-tests on the host without a simulator.
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "SyrenisConsentCore", targets: ["SyrenisConsentCore"]),
        .library(name: "SyrenisConsentUI", targets: ["SyrenisConsentUI"]),
    ],
    targets: targets
)
