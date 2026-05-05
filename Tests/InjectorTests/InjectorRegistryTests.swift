//
//  InjectorRegistryTests.swift
//  Injector
//
//  Created by Andrew Kuts
//

import Injector
import Testing

@Suite(.serialized)
struct InjectorRegistryTests {

    // Tests LockedValueBox register/resolve semantics — the exact mechanism
    // InjectorRegistry uses internally — without writing to the global registry
    // and racing against InjectedPropertyWrapperTests.
    @Test
    func registerAndResolveInjector() {
        let syncBox = LockedValueBox<any Injector>()
        let asyncBox = LockedValueBox<any AsyncInjector>()

        syncBox.register(DependencyInjector())
        asyncBox.register(AsyncDependencyInjector())

        #expect(syncBox.resolve() != nil)
        #expect(asyncBox.resolve() != nil)
    }

    // Tests LockedValueBox concurrent read/write safety directly, without touching
    // the global InjectorRegistry and racing against other test suites.
    @Test
    func threadSafetyLockedValueBox() async {
        let syncBox = LockedValueBox<any Injector>()
        let asyncBox = LockedValueBox<any AsyncInjector>()
        let concurrentCount = 100_000
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<concurrentCount {
                group.addTask {
                    syncBox.register(DependencyInjector())
                    _ = syncBox.resolve()
                    asyncBox.register(AsyncDependencyInjector())
                    _ = asyncBox.resolve()
                }
            }
        }
    }
}
