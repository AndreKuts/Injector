// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct InjectorRegistryTests {
    @Test
    func registerAndResolveBoxes() {
        let syncBox = LockedValueBox<any Injector>()
        let asyncBox = LockedValueBox<any AsyncInjector>()

        syncBox.register(DependencyInjector())
        asyncBox.register(AsyncDependencyInjector())

        #expect(syncBox.resolve() != nil)
        #expect(asyncBox.resolve() != nil)
    }

    @Test
    func concurrentReplacementAlwaysReturnsARegisteredContainer() async {
        let syncBox = LockedValueBox<any Injector>()
        let asyncBox = LockedValueBox<any AsyncInjector>()
        let concurrentCount = 100_000
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<concurrentCount {
                group.addTask {
                    syncBox.register(DependencyInjector())
                    #expect(syncBox.resolve() is DependencyInjector)
                    asyncBox.register(AsyncDependencyInjector())
                    #expect(asyncBox.resolve() is AsyncDependencyInjector)
                }
            }
        }
    }
}
