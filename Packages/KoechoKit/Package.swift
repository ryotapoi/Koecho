// swift-tools-version: 6.2
import PackageDescription

let strictWarnings: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
  name: "KoechoKit",
  platforms: [.macOS("27.0")],
  products: [
    .library(name: "KoechoCore", targets: ["KoechoCore"]),
    .library(name: "KoechoPlatform", targets: ["KoechoPlatform"]),
    .library(name: "KoechoTestSupport", targets: ["KoechoTestSupport"]),
  ],
  dependencies: [
    .package(path: "../Haas-ASR/ondevice/coreml/swift")
  ],
  targets: [
    .target(name: "KoechoCore", swiftSettings: strictWarnings),
    .target(
      name: "HaasRecognition", dependencies: ["KoechoCore", .product(name: "HaasCoreML", package: "swift")],
      swiftSettings: strictWarnings + [.swiftLanguageMode(.v5)]),
    .target(
      name: "KoechoPlatform", dependencies: ["KoechoCore", "HaasRecognition"], swiftSettings: strictWarnings),
    .target(name: "KoechoTestSupport", path: "Tests/KoechoTestSupport", swiftSettings: strictWarnings),
    .testTarget(
      name: "KoechoCoreTests", dependencies: ["KoechoCore", "KoechoTestSupport"], swiftSettings: strictWarnings),
    .testTarget(
      name: "KoechoPlatformTests", dependencies: ["KoechoPlatform", "KoechoCore", "KoechoTestSupport"],
      swiftSettings: strictWarnings),
  ]
)
