// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "KeyboardShortcutsCLT",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KeyboardShortcutsCLT", targets: ["KeyboardShortcutsCLT"])],
    targets: [.target(name: "KeyboardShortcutsCLT", path: "Upstream", exclude: ["Recorder.swift"])],
    // Only KeyboardShortcuts 2.4.0 sources live here. Match its upstream Swift 5 mode because
    // CarbonKeyboardShortcuts shares non-Sendable monitors. All CaretClip targets use Swift 6.
    swiftLanguageModes: [.v5]
)
