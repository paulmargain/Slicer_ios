// swift-tools-version: 5.9

// This is an app package: open the SegPadReview.swiftpm folder in Xcode (Mac) or
// in Swift Playgrounds (iPad) and run it. No .xcodeproj is needed.

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "SegPad Review",
    platforms: [
        .iOS("18.0")
    ],
    products: [
        .iOSApplication(
            name: "SegPad Review",
            targets: ["AppModule"],
            bundleIdentifier: "org.segpad.SegPadReview",
            teamIdentifier: "",
            displayVersion: "0.1",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .magicWand),
            accentColor: .presetColor(.orange),
            supportedDeviceFamilies: [
                .pad
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown
            ],
            // Shows an "On My iPad › SegPad Review" folder in Files and in Finder's file sharing.
            additionalInfoPlistContentFilePath: "AppInfo.plist"
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "Sources"
        )
    ]
)
