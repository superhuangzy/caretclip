// swift-tools-version: 6.1

import Foundation
import PackageDescription

/// CLT lacks PreviewsMacros. Compile the same checkout without the SwiftUI preview file.
let usesCLT = Bundle(for: Package.self).bundlePath.contains("/CommandLineTools/")

let package = Package(
    name: "CaretClip",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CaretClipCore", targets: ["CaretClipCore"]),
        .library(name: "CaretClipApp", targets: ["CaretClipApp"]),
        .executable(name: "CaretClipDev", targets: ["CaretClipDev"]),
        .executable(name: "CaretClipBench", targets: ["CaretClipBench"]),
        .executable(name: "CaretClipV11Prototype", targets: ["CaretClipV11Prototype"]),
    ],
    traits: ["SwiftUIRecorder", .default(enabledTraits: usesCLT ? [] : ["SwiftUIRecorder"])],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts.git", exact: "2.4.0"),
    ],
    targets: [
        .target(
            name: "CaretClipCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .target(
            name: "CaretClipApp",
            dependencies: [
                "CaretClipCore",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts", condition: .when(traits: ["SwiftUIRecorder"])),
            ] + (usesCLT ? ["KeyboardShortcutsCLT"] : []),
            resources: [.process("Resources")]
        ),
        .executableTarget(name: "CaretClipDev", dependencies: ["CaretClipApp"]),
        .executableTarget(name: "CaretClipBench", dependencies: ["CaretClipCore"]),
        .executableTarget(name: "CaretClipV11Prototype", dependencies: ["CaretClipCore"]),
        .testTarget(name: "CaretClipCoreTests", dependencies: ["CaretClipCore", "CaretClipBench"]),
        .testTarget(name: "CaretClipAppTests", dependencies: ["CaretClipApp"]),
    ],
    swiftLanguageModes: [.v6]
)

if usesCLT {
    package.dependencies.append(.package(path: "Config/KeyboardShortcutsCLT"))
}
