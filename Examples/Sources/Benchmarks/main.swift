// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Dispatch
import Injector

struct Client { let id: Int }
struct Repository { let client: Client }

final class Screen {
    let repository: Repository

    init(repository: Repository) { self.repository = repository }
}

// Both paths pass a reference across the same optimization boundary.
@inline(never)
func direct(_ id: Int) -> Screen {
    Screen(repository: Repository(client: Client(id: id)))
}

@inline(never)
func read(_ screen: Screen) -> Int { screen.repository.client.id }

func configure(_ id: Int) throws -> Resolver {
    let builder = ContainerBuilder()
    try builder.register(Client.self, lifetime: .singleton) { _ in Client(id: id) }
    try builder.register(Repository.self) { Repository(client: try $0.resolve(Client.self)) }
    try builder.register(Screen.self) { Screen(repository: try $0.resolve(Repository.self)) }
    return builder.build()
}

func measure(
    _ label: String,
    count: Int,
    expected: Int,
    batch: () throws -> Int
) rethrows {
    var samples = [Double]()
    for index in 0..<44 {
        let start = DispatchTime.now().uptimeNanoseconds
        let checksum = try batch()
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        precondition(checksum == expected)
        if index >= 3 { samples.append(Double(elapsed) / Double(count)) }
    }
    samples.sort()
    let median = samples[samples.count / 2]
    let p95 = samples[(samples.count * 95 + 99) / 100 - 1]
    let bounds = "\(samples[0])...\(samples[samples.count - 1])"
    print("\(label) | \(count) | \(median) | \(p95) | \(bounds)")
}

@inline(never)
func measureLookup(
    _ label: String,
    count: Int = 5_000,
    varyingID: Bool = false,
    lookup: (Int) throws -> Int
) rethrows {
    let expected = varyingID ? count * (count - 1) / 2 : count
    try measure(label, count: count, expected: expected) {
        var checksum = 0
        for index in 0..<count { checksum &+= try lookup(index) }
        return checksum
    }
}

// The benchmark shares only a synchronized registry with one immutable value.
final class SharedReads: @unchecked Sendable {
    private let container = DependencyInjector()

    init() { container.inject(for: .singleton) { _ in Client(id: 1) } }

    func run(_ count: Int) {
        var checksum = 0
        for _ in 0..<count { checksum += (container.extract() as Client).id }
        precondition(checksum == count)
    }
}

let graph = try configure(1)
let legacy = DependencyInjector()
legacy.inject(for: .both) { _ in Client(id: 1) }
let failing = ContainerBuilder()
try failing.register(Screen.self) { Screen(repository: try $0.resolve(Repository.self)) }
try failing.register(Repository.self) { Repository(client: try $0.resolve(Client.self)) }
let incomplete = failing.build()
print("Operation | Batch size | Median ns/op | p95 ns/op | Range ns/op")
measureLookup("Direct construction", varyingID: true) { read(direct($0)) }
try measureLookup("Build and resolve", count: 1_000, varyingID: true) {
    try read(configure($0).resolve(Screen.self))
}
try measureLookup("Cached singleton") { _ in try graph.resolve(Client.self).id }
try measureLookup("Nested optional") { _ in try graph.resolve(Client??.self)??.id ?? 0 }
try measureLookup("Three services") { _ in try read(graph.resolve(Screen.self)) }
measureLookup("Legacy singleton") { _ in (legacy.extract(from: .singleton) as Client).id }
measureLookup("Legacy factory") { _ in (legacy.extract(from: .factory) as Client).id }
try measureLookup("Missing dependency path", count: 500) { _ in
    do {
        _ = try incomplete.resolve(Screen.self)
        return 0
    } catch let error as ResolutionError {
        return error.path == ["Screen", "Repository", "Client"] ? 1 : 0
    }
}

let readers = SharedReads()
measure("Legacy singleton, four readers", count: 20_000, expected: 20_000) {
    DispatchQueue.concurrentPerform(iterations: 4) { _ in readers.run(5_000) }
    return 20_000
}
