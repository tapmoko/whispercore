// swift-tools-version: 6.4

import PackageDescription

let package = Package(
  name: "WhisperCore",
  platforms: [
    .iOS(.v27),
    .macOS(.v27),
  ],
  products: [
    .library(name: "WhisperCore", targets: ["WhisperCore"]),
    .library(name: "WhisperCoreUI", targets: ["WhisperCoreUI"]),
  ],
  targets: [
    .target(name: "WhisperCore"),
    .target(name: "WhisperCoreUI", dependencies: ["WhisperCore"]),
    .testTarget(name: "WhisperCoreTests", dependencies: ["WhisperCore"]),
    .testTarget(name: "WhisperCoreUITests", dependencies: ["WhisperCoreUI"]),
  ],
  swiftLanguageModes: [.v6]
)
