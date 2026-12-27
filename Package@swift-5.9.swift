// swift-tools-version: 5.9
// Compatibility manifest for clients using Swift 5.9 through 6.1.
import PackageDescription

let package = Package(
    name: "Injector",
    platforms: [.macOS(.v10_15), .iOS(.v13), .tvOS(.v13), .watchOS(.v6), .macCatalyst(.v13)],
    products: [
        .library(name: "Injector", targets: ["Injector"]),
        .library(name: "InjectorUI", targets: ["InjectorUI"]),
    ],
    targets: [
        .target(name: "Injector"),
        .target(name: "InjectorUI", dependencies: ["Injector"]),
        .testTarget(name: "InjectorTests", dependencies: ["Injector", "InjectorUI"]),
    ]
)
