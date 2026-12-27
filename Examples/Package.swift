// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "InjectorExamples",
    platforms: [.macOS(.v13)],
    dependencies: [.package(name: "Injector", path: "..")],
    targets: [
        .target(name: "ProfileFeature"),
        .executableTarget(
            name: "Client",
            dependencies: [
                "ProfileFeature",
                .product(name: "Injector", package: "Injector"),
                .product(name: "InjectorUI", package: "Injector"),
            ]
        ),
        .executableTarget(
            name: "Benchmarks",
            dependencies: [.product(name: "Injector", package: "Injector")]
        ),
    ]
)
