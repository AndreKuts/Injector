// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import ProfileSDK
import StoreSDK

@main
struct Client {
    @MainActor
    static func main() async throws {
        configureStore("Bookshop")
        let builder = ContainerBuilder()
        do {
            _ = try assemble(in: builder.build(), Profile.init)
            preconditionFailure("The second SDK did not report its missing key to the first SDK")
        } catch let error as ResolutionError where error.kind == .missingRegistration {}

        try builder.registerScopeInput(Profile.accountKey)
        let app = builder.build()
        let first = try app.makeScope(with: Profile.accountKey, value: "A")
        let second = try app.makeScope(with: Profile.accountKey, value: "B")
        let a = try assemble(in: first, Profile.init)
        let b = try assemble(in: second, Profile.init)
        let store = try a.$store.get()
        precondition(store == "Bookshop" && b.store == store)
        precondition(a.account == "A" && b.account == "B")

        await first.close()
        do {
            _ = try assemble(in: first, Profile.init)
            preconditionFailure("Assembly succeeded after logout")
        } catch let error as ResolutionError where error.kind == .scopeClosed {}
        let replacement = try app.makeScope(with: Profile.accountKey, value: "A")
        let account = try assemble(in: replacement, Profile.init).checkedAccount()
        precondition(replacement.id !== first.id && account == "A")
        let remaining = try assemble(in: second, Profile.init)
        precondition(remaining.account == "B")
        await replacement.close()
        await second.close()
        await app.close()
        print("Verified shared registry, cross-SDK assembly errors, independent accounts and re-entry")
    }
}
