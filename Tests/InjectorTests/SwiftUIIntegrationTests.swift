// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

#if canImport(SwiftUI) && canImport(Observation)
    import Injector
    import InjectorUI
    import Observation
    import SwiftUI
    import Testing

    @MainActor
    @Suite
    struct SwiftUIIntegrationTests {
        private enum Keys {
            static let account = DependencyKey<String>()
        }

        @available(iOS 17, macOS 14, macCatalyst 17, tvOS 17, watchOS 10, *)
        @MainActor
        @Observable
        fileprivate final class AccountModel {
            @ObservationIgnored
            @Injected(Keys.account)
            private var account: String

            private var caption = ""
            var heading: String { account + " · " + caption }

            init() throws {
                // Swift 6.4-dev rejects a direct observed property write here after reading self.
                setCaption(try $account.get())
            }

            func setCaption(_ value: String) {
                caption = value
            }
        }

        @available(iOS 17, macOS 14, macCatalyst 17, tvOS 17, watchOS 10, *)
        @MainActor
        private struct AccountScreen: View {
            let model: AccountModel

            var body: some View { Text(model.heading) }
        }

        @available(iOS 17, macOS 14, macCatalyst 17, tvOS 17, watchOS 10, *)
        @MainActor
        private final class SessionOwner {
            private var scope: Resolver?
            private(set) var model: AccountModel?

            func signIn(_ account: String, using root: Resolver) async throws -> ScopeID {
                precondition(scope == nil)
                let next = try root.makeScope(with: Keys.account, value: account)
                do {
                    let ready = try next.inject { try AccountModel() }
                    scope = next
                    model = ready
                    return next.id
                } catch {
                    await next.close()
                    throw error
                }
            }

            func apply(_ caption: String, for session: ScopeID) {
                guard let scope, scope.id === session, !scope.isClosed else { return }
                model?.setCaption(caption)
            }

            func signOut() async {
                let previous = scope
                scope = nil
                model = nil
                await previous?.close()
            }
        }

        @available(iOS 17, macOS 14, macCatalyst 17, tvOS 17, watchOS 10, *)
        @Test
        func screenReceivesAnAssembledModelAndRejectsDelayedWritesAfterRelogin() async throws {
            let builder = ContainerBuilder()
            try builder.registerScopeInput(Keys.account)
            let root = builder.build()
            let owner = SessionOwner()
            let first = try await owner.signIn("A", using: root)
            let screen = AccountScreen(model: try #require(owner.model))
            #expect(screen.model.heading == "A · A")
            owner.apply("ready", for: first)
            #expect(screen.model.heading == "A · ready")
            await owner.signOut()
            #expect(owner.model == nil)

            let second = try await owner.signIn("B", using: root)
            owner.apply("late A", for: first)
            #expect(owner.model?.heading == "B · B")
            await owner.signOut()

            let third = try await owner.signIn("A", using: root)
            owner.apply("late A", for: first)
            owner.apply("late B", for: second)
            #expect(owner.model !== screen.model)
            #expect(owner.model?.heading == "A · A")
            owner.apply("new", for: third)
            #expect(owner.model?.heading == "A · new")
            await owner.signOut()
            await root.close()
        }

        @available(iOS 17, macOS 14, macCatalyst 17, tvOS 17, watchOS 10, *)
        @Test
        func signingOutReleasesEachUnretainedScreenModel() async throws {
            let builder = ContainerBuilder()
            try builder.registerScopeInput(Keys.account)
            let root = builder.build()
            let owner = SessionOwner()
            weak var model: AccountModel?
            for index in 0..<50 {
                _ = try await owner.signIn(index.isMultiple(of: 2) ? "A" : "B", using: root)
                model = owner.model
                #expect(model != nil)
                await owner.signOut()
                #expect(model == nil)
            }
            await root.close()
        }

        @available(iOS 17, macOS 14, macCatalyst 17, tvOS 17, watchOS 10, *)
        @MainActor
        private final class LegacyModel: ObservableObject {
            @Injected(Keys.account)
            private var account: String

            func checked() throws -> String { try $account.get() }
        }

        @available(iOS 17, macOS 14, macCatalyst 17, tvOS 17, watchOS 10, *)
        @Test
        func stateObjectDefersConstructionPastTheAssemblyBoundary() async throws {
            let builder = ContainerBuilder()
            try builder.registerScopeInput(Keys.account)
            let scope = try builder.build().makeScope(with: Keys.account, value: "A")
            var created = false
            func make() -> LegacyModel {
                created = true
                return LegacyModel()
            }

            // SwiftUI owns the autoclosure. Reading wrappedValue on an unmounted view is invalid.
            _ = try scope.inject { StateObject(wrappedValue: make()) }
            #expect(!created)
            #expect(throws: InjectionError.missingContext) { try make().checked() }
            #expect(throws: InjectionError.missingContext) { try AccountModel() }
            let ready = try scope.inject { make() }
            #expect(try ready.checked() == "A")
            await scope.close()
        }
    }
#endif
