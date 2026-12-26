// swift-tools-version: 6.0
// OrigelloReplay: an iPhone app's crashes, errors and screen recordings, sent
// to Origello through Sentry's official SDK for Apple's platforms, unchanged
// (MIT). A package of its own, beside Origello's, because Xcode downloads all
// of Sentry's binary frameworks (about 900 MB) for every package that names
// it, even when the app links nothing of it.
// Swift 6.0 is Xcode 16's, the oldest Xcode that the App Store takes apps from.
import PackageDescription

// Origello, which OrigelloReplay follows through hooks that aren't public API
// (`@_spi(OrigelloReplay)`) and may change in any version. So it takes exactly
// the version of Origello released with it, which has the same number. In
// Origello's own repository, where both are made, these two lines name the
// folder beside this one, and a release replaces them.
let origello: Package.Dependency = .package(url: "https://github.com/origello/origello-swift", exact: "0.1.0-alpha.1")
let origelloPackage = "origello-swift"

let package = Package(
    name: "OrigelloReplay",
    // Sentry's SDK is for Apple's platforms only. macOS lets `swift test` run
    // on a Mac.
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "OrigelloReplay", targets: ["OrigelloReplay"]),
    ],
    dependencies: [
        origello,
        // The versions that were tried. A minor version of Sentry's SDK can
        // change what a recording shows or hides, so a new one is tried before
        // this range moves.
        .package(url: "https://github.com/getsentry/sentry-cocoa", "9.38.0"..<"9.39.0"),
    ],
    targets: [
        .target(
            name: "OrigelloReplay",
            dependencies: [
                .product(name: "Origello", package: origelloPackage),
                .product(name: "Sentry", package: "sentry-cocoa"),
            ],
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(
            name: "OrigelloReplayTests",
            dependencies: ["OrigelloReplay", .product(name: "Origello", package: origelloPackage)]
        ),
    ]
)
