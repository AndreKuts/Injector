// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector

protocol APIClient: Sendable {
    func fetchName() async throws -> String
}

actor LiveClient: APIClient {
    private(set) var requests = 0

    func fetchName() -> String {
        requests += 1
        return "Live"
    }
}

struct PreviewClient: APIClient {
    func fetchName() -> String { "Preview" }
}

final class Repository {
    let name: AsyncProvider<String>

    init(api: any APIClient) {
        name = .shared { try await api.fetchName() }
    }
}

struct ProfileModel {
    let repository: Repository
}

func registerProfile(in builder: ContainerBuilder) throws {
    try builder.register(Repository.self, lifetime: .scoped) { resolver in
        let api = try resolver.resolve((any APIClient).self)
        return Repository(api: api)
    }
    try builder.register(ProfileModel.self) { resolver in
        ProfileModel(repository: try resolver.resolve(Repository.self))
    }
}

// A session shares one profile request across its consumers.
let builder = ContainerBuilder()
let live = LiveClient()
try registerProfile(in: builder)
try builder.register((any APIClient).self, instance: live)
let application = builder.build()
let session = application.makeScope()
let model = try session.resolve(ProfileModel.self)
let anotherModel = try session.resolve(ProfileModel.self)
let secondSession = application.makeScope()
let secondModel = try secondSession.resolve(ProfileModel.self)
precondition(model.repository === anotherModel.repository)
precondition(model.repository !== secondModel.repository)
let backup = try session.resolveIfPresent((any APIClient).self, name: "backup")
precondition(backup == nil)
let liveName = try await model.repository.name()
let cachedName = try await anotherModel.repository.name()
let otherName = try await secondModel.repository.name()
let requests = await live.requests
precondition(liveName == cachedName && liveName == otherName && requests == 2)

// A preview replaces the client without mutating the existing application graph.
try builder.register((any APIClient).self, instance: PreviewClient(), replacing: true)
let preview = builder.build()
let previewModel = try preview.resolve(ProfileModel.self)
let previewName = try await previewModel.repository.name()
let existingClient = try application.resolve((any APIClient).self)
precondition(existingClient is LiveClient && liveName == "Live" && previewName == "Preview")

// Existing 1.2.0 clients can continue using both mutable containers.
final class AppInjector: DependencyInjector {}
final class LegacyModel {
    @Injected
    var client: any APIClient
}

let legacy: any Injector = AppInjector()
legacy.inject(for: .both) { _ in PreviewClient() as any APIClient }
InjectorRegistry.register(legacy)
let legacyName = try await LegacyModel().client.fetchName()
precondition(legacyName == "Preview")
let asyncLegacy: any AsyncInjector = AsyncDependencyInjector()
await asyncLegacy.inject(for: .factory) { _ in PreviewClient() as any APIClient }
InjectorRegistry.register(asyncLegacy)
let api: any APIClient = await asyncLegacy.extract()
let name = try await api.fetchName()
precondition(name == "Preview")
print("Live, preview and legacy clients passed")
