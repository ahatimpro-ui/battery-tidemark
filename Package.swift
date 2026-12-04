// swift-tools-version:5.10
import PackageDescription

let package = Package(
  name: "BatteryTidemark",
  platforms: [.macOS(.v13)],
  products: [
    .executable(name: "BatteryTidemark", targets: ["BatteryTidemark"]),
    .executable(name: "tidemark-helper", targets: ["tidemark-helper"]),
  ],
  targets: [
    .target(name: "CSMC", linkerSettings: [.linkedFramework("IOKit")]),
    .target(name: "TidemarkCore", dependencies: ["CSMC"], linkerSettings: [.linkedFramework("IOKit")]),
    .executableTarget(name: "tidemark-helper", dependencies: ["TidemarkCore"]),
    .executableTarget(name: "BatteryTidemark", dependencies: ["TidemarkCore"]),
    .executableTarget(name: "policy-check", dependencies: ["TidemarkCore"]),
  ]
)
