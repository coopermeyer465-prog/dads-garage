// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DadGarageCore",
    platforms: [.macOS(.v13)],
    products: [.library(name: "DadGarageCore", targets: ["DadGarageCore"]), .executable(name: "verify-core", targets: ["Verification"])],
    targets: [
        .target(name: "DadGarageCore", path: "DadGarage/Core"),
        .executableTarget(name: "Verification", dependencies: ["DadGarageCore"], path: "Verification")
    ]
)

