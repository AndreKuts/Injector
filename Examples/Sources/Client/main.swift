// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import ProfileFeature

// The storefront's public profile is the same before, during and after sign-in.
enum Storefront {
    struct Profile: Sendable {
        let store: String

        nonisolated func name() -> String { store }
    }

    final class Header {
        @Injected
        private var profile: Profile

        var title: String { profile.name() }
    }
}

struct Account: Sendable {
    let id: String
}

// State shared across tasks is part of the declared service contract.
protocol ProfileAPI: Sendable {
    func name(for account: Account) async throws -> String
}

actor LiveAPI: ProfileAPI {
    private(set) var requests = 0

    func name(for account: Account) -> String {
        requests += 1
        return "User \(account.id)"
    }
}

struct PreviewAPI: ProfileAPI {
    func name(for account: Account) -> String { "Preview" }
}

enum Keys {
    #if compiler(>=6.2)
        nonisolated static let account = DependencyKey<Account>()
    #else
        static let account = DependencyKey<Account>()
    #endif
    static let api = DependencyKey<any ProfileAPI>()
    static let names = DependencyKey<AsyncProvider<String>.Session>()
}

func configure(api: any ProfileAPI) throws -> ContainerBuilder {
    let builder = ContainerBuilder()
    try builder.registerScopeInput(Keys.account)
    try builder.register(Keys.api, instance: api)
    try builder.register(Keys.names, lifetime: .scoped) { resolver in
        let account = try resolver.resolve(Keys.account)
        let api = try resolver.resolve(Keys.api)
        return AsyncProvider.session(context: account, priority: .userInitiated) { account in
            try await api.name(for: account)
        }
    }
    try builder.register(ProfileService.key) { resolver in
        let provider = try resolver.resolve(Keys.names).provider
        return Profile { try await provider() }
    }
    return builder
}

// This service can cross tasks. It holds the bound profile and no resolver.
actor ProfileService {
    static let key = DependencyKey<Profile>()

    @Injected
    private var store: Storefront.Profile

    @Injected(Keys.account)
    private var account: Account

    @Injected(ProfileService.key)
    private var profile: Profile

    var accountID: String { account.id }

    func name() async throws -> String {
        let user = try await profile.name()
        return "\(store.name()) · \(user)"
    }
}

// One owner per independently signed-in scene.
@MainActor
final class Scene {
    private var scope: Resolver?
    private(set) var title: String?

    func login(_ account: String, in app: Resolver) async throws -> (ProfileService, ScopeID) {
        precondition(scope == nil)
        let next = try app.makeScope(with: Keys.account, value: Account(id: account))
        do {
            let model = try next.inject { ProfileService() }
            scope = next
            return (model, next.id)
        } catch {
            await next.close()
            throw error
        }
    }

    func makeProfile() throws -> ProfileService? {
        try scope?.inject { ProfileService() }
    }

    func apply(_ result: String, from id: ScopeID) {
        guard let scope, scope.id === id, !scope.isClosed else { return }
        title = result
    }

    func logout() async {
        let old = scope
        scope = nil
        title = nil
        await old?.close()
    }
}

@MainActor
func demonstrate() async throws {
    InjectorRegistry.inject(Storefront.Profile(store: "North Books"))
    defer { InjectorRegistry.reset() }
    let header = Storefront.Header()
    precondition(header.title == "North Books")

    let api = LiveAPI()
    let builder = try configure(api: api)
    let application = builder.build()
    try builder.register(Keys.api, instance: PreviewAPI(), replacing: true)
    let preview = try builder.build().makeScope(with: Keys.account, value: Account(id: "preview"))
    let previewModel = try preview.inject { ProfileService() }
    let previewName = try await previewModel.name()
    precondition(previewName == "North Books · Preview")
    await preview.close()

    let main = Scene()
    let other = Scene()
    let (a, oldID) = try await main.login("A", in: application)
    guard let second = try main.makeProfile() else { preconditionFailure("Missing session") }
    let (b, otherID) = try await other.login("B", in: application)
    let firstAccount = await a.accountID
    let otherAccount = await b.accountID
    precondition(firstAccount == "A" && otherAccount == "B")
    let firstName = Task.detached { try await a.name() }
    let secondName = Task.detached { try await second.name() }
    let otherName = Task.detached { try await b.name() }
    let (delayed, sameAccount) = try await (firstName.value, secondName.value)
    other.apply(try await otherName.value, from: otherID)
    let calls = await api.requests
    precondition(delayed == sameAccount && calls == 2)
    print("Three background services shared one storefront and made one request per account")
    main.apply(delayed, from: oldID)
    precondition(main.title == "North Books · User A" && other.title == "North Books · User B")

    await main.logout()
    do {
        _ = try await a.name()
        preconditionFailure("Old session remained available")
    } catch is CancellationError {}
    let remaining = try await b.name()
    precondition(remaining == "North Books · User B")

    // The same account can sign in again. Older responses cannot update its new UI.
    for id in ["B", "A"] {
        let (current, generation) = try await main.login(id, in: application)
        main.apply(delayed, from: oldID)
        precondition(main.title == nil)
        main.apply(try await current.name(), from: generation)
        precondition(main.title == "North Books · User " + id)
        await main.logout()
    }
    await other.logout()
    await application.close()
    let demo = DependencyInjector()
    demo.inject(for: .singleton) { _ in Storefront.Profile(store: "Preview Books") }
    InjectorRegistry.register(demo)
    precondition(header.title == "North Books" && Storefront.Header().title == "Preview Books")
    print("A replacement supplied the new header while the original kept its cached service")
    print("Preview, simultaneous accounts, logout and re-entry passed")
}

try await demonstrate()
