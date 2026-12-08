// swift-tools-version: 5.9

// This is an app package: open the SegPad.swiftpm folder in Xcode (Mac) or
// in Swift Playgrounds (iPad) and run it. No .xcodeproj is needed.

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "SegPad",
    platforms: [
        .iOS("18.0")
    ],
    products: [
        .iOSApplication(
            name: "SegPad",
            targets: ["AppModule"],
            bundleIdentifier: "org.segpad.SegPad",
            teamIdentifier: "",
            displayVersion: "0.1",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .leaf),
            accentColor: .presetColor(.teal),
            supportedDeviceFamilies: [
                .pad
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown
            ],
            // Shows an "On My iPad › SegPad" folder in Files and in Finder's file sharing.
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
