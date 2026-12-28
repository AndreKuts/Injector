// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Dispatch
import Injector

struct Account: Sendable { let id: Int }
struct Client { let id: Int }
struct Repository { let client: Client }

final class Screen {
    let repository: Repository

    init(repository: Repository) { self.repository = repository }
}

enum Keys {
    static let client = DependencyKey<Client>()
    static let repository = DependencyKey<Repository>()
    static let screen = DependencyKey<Screen>()
    static let account = DependencyKey<Account>()
    static let scoped = DependencyKey<Client>()
    static let optional = DependencyKey<Client??>()
    static let transient = DependencyKey<Client>()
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
    try builder.register(Keys.client, lifetime: .singleton) { _ in Client(id: id) }
    try builder.register(Keys.repository) { Repository(client: try $0.resolve(Keys.client)) }
    try builder.register(Keys.screen) { Screen(repository: try $0.resolve(Keys.repository)) }
    return builder.build()
}

func chain(depth: Int) throws -> (Resolver, DependencyKey<Int>) {
    let keys = (0..<depth).map { _ in DependencyKey<Int>() }
    let builder = ContainerBuilder()
    for index in keys.indices {
        try builder.register(keys[index]) { resolver in
            if index == depth - 1 { return 1 }
            return 1 + (try resolver.resolve(keys[index + 1]))
        }
    }
    return (builder.build(), keys[0])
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
    report(label, count: count, samples: samples)
}

func report(_ label: String, count: Int, samples unsorted: [Double]) {
    let samples = unsorted.sorted()
    let median = samples[samples.count / 2]
    let p95 = samples[(samples.count * 95 + 99) / 100 - 1]
    let bounds = "\(samples[0])...\(samples[samples.count - 1])"
    print("\(label) | \(count) | \(median) | \(p95) | \(bounds)")
}

// Fixed total work per batch. These averages measure aggregate throughput, not request latency.
func measureProviders(workers: Int, shared: Bool) async throws {
    let providers = (1...workers).map { value in
        shared ? AsyncProvider.shared { value } : AsyncProvider { value }
    }
    for provider in providers { _ = try await provider() }
    let perWorker = 16_384 / workers
    let count = perWorker * workers
    var samples = [Double]()
    for index in 0..<44 {
        let start = DispatchTime.now().uptimeNanoseconds
        let checksum = try await withThrowingTaskGroup(of: Int.self) { tasks in
            for provider in providers {
                tasks.addTask {
                    var subtotal = 0
                    for _ in 0..<perWorker { subtotal += try await provider() }
                    return subtotal
                }
            }
            var total = 0
            for try await subtotal in tasks { total += subtotal }
            return total
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        precondition(checksum == workers * (workers + 1) / 2 * perWorker)
        if index >= 3 { samples.append(Double(elapsed) / Double(count)) }
    }
    let label = shared ? "Independent warm shared providers" : "Independent plain providers"
    report("\(label) (\(workers) tasks)", count: count, samples: samples)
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

let graph = try configure(1)
let sessions = ContainerBuilder()
try sessions.registerScopeInput(Keys.account)
try sessions.register(Keys.scoped, lifetime: .scoped) { resolver in
    Client(id: try resolver.resolve(Keys.account).id)
}
try sessions.register(Keys.transient) { _ in Client(id: 1) }
try sessions.register(Keys.optional, instance: Client(id: 1))
let application = sessions.build()
let session = try application.makeScope(with: Keys.account, value: Account(id: 1))

let failing = ContainerBuilder()
try failing.register(Keys.screen) { Screen(repository: try $0.resolve(Keys.repository)) }
try failing.register(Keys.repository) { Repository(client: try $0.resolve(Keys.client)) }
let incomplete = failing.build()

print("Operation | Batch size | Median ns/op | p95 ns/op | Range ns/op")
measureLookup("Direct construction", varyingID: true) { read(direct($0)) }
try measureLookup("Build and resolve", count: 1_000, varyingID: true) {
    try read(configure($0).resolve(Keys.screen))
}
try measureLookup("Cached singleton") { _ in try graph.resolve(Keys.client).id }
try measureLookup("Single factory") { _ in try application.resolve(Keys.transient).id }
try measureLookup("Cached scoped service") { _ in try session.resolve(Keys.scoped).id }
try measureLookup("Scope with input and first lookup", count: 1_000, varyingID: true) { id in
    try application.makeScope(with: Keys.account, value: Account(id: id)).resolve(Keys.scoped).id
}
try measureLookup("Nested optional") { _ in try application.resolve(Keys.optional)??.id ?? 0 }
try measureLookup("Three services") { _ in try read(graph.resolve(Keys.screen)) }

for depth in [12, Resolver.maximumFactoryDepth] {
    let (resolver, entry) = try chain(depth: depth)
    try measureLookup("Chain of \(depth) factories", count: 4_096 / depth) { _ in
        try resolver.resolve(entry) == depth ? 1 : 0
    }
}
let rejectedDepth = Resolver.maximumFactoryDepth + 1
let (tooDeep, entry) = try chain(depth: rejectedDepth)
try measureLookup("Depth limit and path", count: 64) { _ in
    do {
        _ = try tooDeep.resolve(entry)
        return 0
    } catch let error as ResolutionError {
        return error.kind == .depthLimitExceeded && error.steps.count == rejectedDepth ? 1 : 0
    }
}
try measureLookup("Missing dependency path", count: 500) { _ in
    do {
        _ = try incomplete.resolve(Keys.screen)
        return 0
    } catch let error as ResolutionError {
        return error.kind == .missingRegistration && error.path.count == 3 ? 1 : 0
    }
}

// Reuse the configured builder. Snapshot timing includes the first lookup and teardown.
for width in [1_000, 10_000] {
    let builder = ContainerBuilder()
    let keys = (0..<width).map { _ in DependencyKey<Int>() }
    for (index, key) in keys.enumerated() {
        try builder.register(key, lifetime: .singleton) { _ in index }
    }
    try measureLookup("Snapshot and first lookup (\(width) keys)", count: 100_000 / width, varyingID: true) {
        try builder.build().resolve(keys[$0])
    }
    let wide = builder.build()
    for key in keys { _ = try wide.resolve(key) }
    try measureLookup("Cached sweep (\(width) keys)", count: width, varyingID: true) {
        try wide.resolve(keys[$0])
    }
}

for workers in [1, 4, 16, 32] {
    try await measureProviders(workers: workers, shared: false)
    try await measureProviders(workers: workers, shared: true)
}
