// swift-tools-version: 6.0
// AnimationViewerKit: the app's logic, kept out of the app target so it is
// unit tested with `swift test` on macOS. Pure Foundation: no UIKit or SwiftUI.
import PackageDescription

let package = Package(
    name: "AnimationViewerKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "AnimationViewerKit", targets: ["AnimationViewerKit"]),
    ],
    targets: [
        .target(name: "AnimationViewerKit"),
        .testTarget(name: "AnimationViewerKitTests", dependencies: ["AnimationViewerKit"]),
    ],
    swiftLanguageModes: [.v5]
)
