// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct ScopeInputTests {
    private struct Account { let id: Int }
    private final class Profile {
        let id: Int
        init(_ account: Account) { id = account.id }
    }

    @Test(arguments: [false, true])
    func scopeBindsInputBeforeAnyLazyWork(reverse: Bool) throws {
        let account = DependencyKey<Account>()
        let profileKey = DependencyKey<Profile>()
        let builder = ContainerBuilder()
        try builder.registerScopeInput(account)
        try builder.register(profileKey, lifetime: .scoped) { Profile(try $0.resolve(account)) }
        let root = builder.build()
        var active = Account(id: 1)
        let a = try root.makeScope(with: account, value: active)
        active = Account(id: 2)
        let b = try a.makeScope(with: account, value: active)
        let order = reverse ? [(b, 2), (a, 1)] : [(a, 1), (b, 2)]
        for (scope, expected) in order {
            let profile = try scope.resolve(profileKey)
            #expect(profile.id == expected)
            #expect(try profile === scope.resolve(profileKey))
            #expect(try scope.resolveIfPresent(account)?.id == expected)
        }
        for empty in [root, try a.makeScope()] {
            do {
                _ = try empty.resolveIfPresent(profileKey)
                Issue.record("An unbound scope inherited another account.")
            } catch let error as ResolutionError {
                #expect(error.kind == .missingScopeInput)
                #expect(error.path.count == 2)
                #expect(error.path.first != error.path.last)
            }
        }
    }

    @Test
    func inputsCannotOverrideRegistrationsOrBeNil() throws {
        let number = DependencyKey<Int>()
        let account = DependencyKey<Account?>()
        let builder = ContainerBuilder()
        try builder.register(number, instance: 42)
        #expect(throws: ResolutionError.self) { try builder.registerScopeInput(number) }
        try builder.registerScopeInput(account, file: "Setup", line: 11)
        let app = builder.build()
        #expect(throws: ResolutionError.self) {
            try app.makeScope(with: DependencyKey<Account?>(), value: Account(id: 0))
        }
        #expect(throws: ResolutionError.self) { try app.makeScope(with: number, value: 0) }
        #expect(try app.resolve(number) == 42)
        do {
            _ = try app.makeScope(with: account, value: nil)
            Issue.record("A nil context was accepted.")
        } catch let error as ResolutionError {
            #expect(error.kind == .invalidValue)
            #expect(error.file == "Setup" && error.line == 11)
        }
        let valid = try app.makeScope(with: account, value: Account(id: 10))
        #expect(try valid.resolve(account)?.id == 10)
    }

    @Test
    func declaringAnInputByReplacementKeepsEarlierSnapshotsIndependent() throws {
        let key = DependencyKey<Int>()
        let builder = ContainerBuilder()
        try builder.register(key, instance: 7)
        let first = builder.build()
        try builder.registerScopeInput(key, replacing: true)
        let second = builder.build()
        try builder.register(key, instance: 9, replacing: true)
        let third = builder.build()
        #expect(try first.resolve(key) == 7)
        #expect(throws: ResolutionError.self) { try first.makeScope(with: key, value: 8) }
        #expect(try second.makeScope(with: key, value: 8).resolve(key) == 8)
        #expect(throws: ResolutionError.self) { try second.resolveIfPresent(key) }
        #expect(try third.resolve(key) == 9)
        #expect(throws: ResolutionError.self) { try third.makeScope(with: key, value: 8) }
    }

    @Test
    func singletonCannotReadBoundInputOrCreateAContext() throws {
        let account = DependencyKey<Account>()
        let id = DependencyKey<Int>()
        let bound = DependencyKey<Resolver>()
        let empty = DependencyKey<Resolver>()
        let builder = ContainerBuilder()
        try builder.registerScopeInput(account)
        try builder.register(id, lifetime: .singleton) { try $0.resolve(account).id }
        try builder.register(bound, lifetime: .singleton) {
            try $0.makeScope(with: account, value: Account(id: 2))
        }
        try builder.register(empty, lifetime: .singleton) { try $0.makeScope() }
        let a = try builder.build().makeScope(with: account, value: Account(id: 1))
        for lookup in [
            { _ = try a.resolve(id) },
            { _ = try a.resolve(bound) },
            { _ = try a.resolve(empty) },
        ] {
            do {
                try lookup()
                Issue.record("A singleton bypassed the session boundary.")
            } catch let error as ResolutionError {
                #expect(error.kind == .scopeViolation)
            }
        }
        #expect(try a.resolve(account).id == 1)
    }

    @Test
    func inputAndScopedObjectReleaseIndependentlyOfRoot() throws {
        let profile = DependencyKey<Profile>()
        let derived = DependencyKey<Profile>()
        let builder = ContainerBuilder()
        try builder.registerScopeInput(profile)
        try builder.register(derived, lifetime: .scoped) {
            Profile(Account(id: try $0.resolve(profile).id))
        }
        let root = builder.build()
        weak var input: Profile?
        weak var service: Profile?
        do {
            let a = try root.makeScope(with: profile, value: Profile(Account(id: 1)))
            input = try a.resolve(profile)
            service = try a.resolve(derived)
            withExtendedLifetime(a) {
                #expect(input != nil)
                #expect(service != nil)
                #expect(input !== service)
            }
        }
        withExtendedLifetime(root) {
            #expect(input == nil)
            #expect(service == nil)
        }
    }
}

extension ScopeInputTests {
    private protocol Authentication { var id: Int { get } }
    private struct SignedIn: Authentication, Sendable { let id: Int }
    private final class MutableLogin: Authentication { var id = 7 }

    @Test
    func explicitInputKeyPreservesProtocolIdentity() throws {
        let identity = DependencyKey<any Authentication>()
        let builder = ContainerBuilder()
        try builder.registerScopeInput(identity)
        let account: any Authentication = SignedIn(id: 3)
        let session = try builder.build().makeScope(with: identity, value: account)
        #expect(try session.resolve(identity).id == 3)
        #expect(try session.resolveIfPresent(DependencyKey<SignedIn>()) == nil)
    }

    @Test
    func scopeInputCannotAcquireASendableConstraintThroughMetadata() throws {
        let local = DependencyKey<any Authentication>("identity")
        let shared = DependencyKey<any Authentication & Sendable>("identity")
        let builder = ContainerBuilder()
        try builder.registerScopeInput(shared)
        let original = builder.build()
        do {
            _ = try original.makeScope(with: local, value: MutableLogin())
            Issue.record("A local input was accepted under a Sendable contract.")
        } catch let error as ResolutionError {
            #expect(error.kind == .missingScopeInput)
        }
        try builder.registerScopeInput(local)
        let graph = builder.build()
        let a = try graph.makeScope(with: local, value: MutableLogin())
        let b = try graph.makeScope(with: shared, value: SignedIn(id: 3))
        #expect(try a.resolve(local).id == 7)
        #expect(try b.resolve(shared).id == 3)
        #expect(throws: ResolutionError.self) { try a.resolveIfPresent(shared) }
        #expect(throws: ResolutionError.self) { try b.resolveIfPresent(local) }
    }
}
