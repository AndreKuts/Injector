//
//  InjectedPropertyWrapperTests.swift
//  Injector
//
//  Created by Andrew Kuts
//

import Testing
import Injector

// Both suites that read/write the global InjectorRegistry live under this
// .serialized parent so they never run concurrently with each other.
@Suite(.serialized)
struct RegistryDependentTests {

	@Suite
	struct InjectedPropertyWrapperTests {

		struct MockService: Equatable {}

		@Test
		func resolvesInjectedValue() {

			@Injected var service: MockService

			let injector = DependencyInjector()
			injector.inject(for: .both) { _ in MockService() }
			InjectorRegistry.register(injector)

			#expect(service == MockService())
		}
		
		@Test
		func resolvesInjectedOptionalValue() {

			@Injected var service: MockService?

			let injector = DependencyInjector()
			injector.inject(for: .both) { _ in MockService() }
			InjectorRegistry.register(injector)

			#expect(service != nil, "The `service` should be resolved correctly")
		}

		@Test
		func returnsNilForUnregisteredOptionalDependency() {

			struct UnregisteredService {}

			@Injected var service: UnregisteredService?

			let injector = DependencyInjector()
			InjectorRegistry.register(injector)

			#expect(service == nil)
		}

		@Test
		func resolvesDoublyNestedOptionalValue() {

			@Injected var service: MockService??

			let injector = DependencyInjector()
			injector.inject(for: .both) { _ in MockService() }
			InjectorRegistry.register(injector)

			#expect(service != nil)
			#expect(service! != nil)
		}

		@Test
		func injectTripleOptionalResolvesAsPlain() {

			@Injected var service: MockService

			let injector = DependencyInjector()
			injector.inject(for: .both) { _ in MockService() as MockService??? }
			InjectorRegistry.register(injector)

			#expect(service == MockService())
		}

		@Test
		func injectTripleOptionalResolvesAsSingleOptional() {

			@Injected var service: MockService?

			let injector = DependencyInjector()
			injector.inject(for: .both) { _ in MockService() as MockService??? }
			InjectorRegistry.register(injector)

			#expect(service != nil)
		}

		@Test
		func injectTripleOptionalResolvesAsTripleOptional() {

			@Injected var service: MockService???

			let injector = DependencyInjector()
			injector.inject(for: .both) { _ in MockService() as MockService??? }
			InjectorRegistry.register(injector)

			#expect(service != nil)
			#expect(service! != nil)
			#expect(service!! != nil)
		}
	}
	
	@Suite
	struct InjectorRegistryTests {

		@Test
		func registerAndResolveInjector() {
			let injector: any Injector = DependencyInjector()
			let asyncInjector: any AsyncInjector = AsyncDependencyInjector()
			InjectorRegistry.register(injector)
			let syncResolve = InjectorRegistry.resolve()
			InjectorRegistry.register(asyncInjector)
			let asyncResolve = InjectorRegistry.resolveAsync()

			#expect(syncResolve != nil)
			#expect(asyncResolve != nil)
		}

		@Test
		func threadSafetyInjector() async {
			let concurrentCount = 100_000
			await withTaskGroup(of: Void.self) { group in
				for _ in 0..<concurrentCount {
					group.addTask(operation: registerAndResolveInjector)
				}
			}
		}
	}
}
