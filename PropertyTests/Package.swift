// swift-tools-version: 6.2
// Property tests for the app's pure logic, with no app host and no windows: `make props`.
// Sources/MPTLogic holds symlinks to the real app files plus Stubs.swift for the app types they only name.
import PackageDescription

let appSettings: [SwiftSetting] = [
    .define("MPT_EXTRAS"),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("BareSlashRegexLiterals"),
]

let package = Package(
    name: "PropertyTests",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SamUI"),
        .target(name: "MPTLogic", dependencies: ["SamUI"], swiftSettings: appSettings),
        .testTarget(name: "PropertyTests", dependencies: ["MPTLogic"], exclude: ["Fixtures"], swiftSettings: appSettings),
    ],
    swiftLanguageModes: [.v5]
)
