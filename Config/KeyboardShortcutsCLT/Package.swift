// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "KeyboardShortcutsCLT",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KeyboardShortcutsCLT", targets: ["KeyboardShortcutsCLT"])],
    targets: [.target(name: "KeyboardShortcutsCLT", path: "Upstream", exclude: ["Recorder.swift"])],
    swiftLanguageModes: [.v5]
)
