// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "InjectorExamples",
    platforms: [.macOS(.v13)],
    dependencies: [.package(name: "Injector", path: "..")],
    targets: [
        .executableTarget(name: "Client", dependencies: [.product(name: "Injector", package: "Injector")]),
        .executableTarget(
            name: "Benchmarks",
            dependencies: [.product(name: "Injector", package: "Injector")]
        ),
    ]
)
