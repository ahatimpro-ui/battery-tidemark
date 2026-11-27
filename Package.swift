// swift-tools-version:5.10
import PackageDescription

let package = Package(
  name: "Plateau",
  platforms: [.macOS(.v13)],
  products: [
    .executable(name: "Plateau", targets: ["Plateau"]),
    .executable(name: "plateau-helper", targets: ["plateau-helper"]),
  ],
  targets: [
    .target(name: "CSMC", linkerSettings: [.linkedFramework("IOKit")]),
    .target(name: "PlateauCore", dependencies: ["CSMC"], linkerSettings: [.linkedFramework("IOKit")]),
    .executableTarget(name: "plateau-helper", dependencies: ["PlateauCore"]),
    .executableTarget(name: "Plateau", dependencies: ["PlateauCore"]),
    .executableTarget(name: "policy-check", dependencies: ["PlateauCore"]),
  ]
)
