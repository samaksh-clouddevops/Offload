// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Offload", platforms: [.macOS(.v15)], products: [.executable(name: "Offload", targets: ["Offload"])], targets: [.target(name: "OffloadCore"), .executableTarget(name: "Offload", dependencies: ["OffloadCore"]), .testTarget(name: "OffloadCoreTests", dependencies: ["OffloadCore"])])
