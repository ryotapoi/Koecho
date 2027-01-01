// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "HaasCoreML",
  platforms: [.macOS(.v15)],
  products: [.library(name: "HaasCoreML", targets: ["HaasCoreML"])],
  targets: [
    .target(
      name: "HaasCoreML", dependencies: ["HaasBLAS"], resources: [.copy("PrivacyInfo.xcprivacy")],
      swiftSettings: [.treatAllWarnings(as: .error)]
    ),
    .target(
      name: "HaasBLAS", cSettings: [.define("ACCELERATE_NEW_LAPACK")],
      linkerSettings: [.linkedFramework("Accelerate")]
    ),
  ],
  swiftLanguageModes: [.v5]
)
