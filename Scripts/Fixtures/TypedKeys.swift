// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Foundation
import Injector

protocol Service: AnyObject {
    var count: Int { get set }
}

final class MutableCounter: Service {
    var count = 0
}

actor Live {}

func checkTypedKeys() throws {
    let builder = ContainerBuilder()
    let local = DependencyKey<any Service>()
    let concurrent = DependencyKey<any Service & Sendable>()
    let state = MutableCounter()
    let input = DependencyKey<NSCache<NSString, NSNumber>>()

    #if RETAG_KEY
        let _: DependencyKey<any Service & Sendable> = local
    #elseif STRENGTHEN_RESULT
        let _: any Service & Sendable = try builder.build().resolve(local)
    #elseif MUTABLE_INSTANCE
        try builder.register(concurrent, instance: state)
    #elseif MUTABLE_FACTORY
        try builder.register(concurrent) { _ in state }
    #elseif MUTABLE_SINGLETON
        try builder.register(concurrent, lifetime: .singleton) { _ in state }
    #elseif MUTABLE_SCOPED
        try builder.register(concurrent, lifetime: .scoped) { _ in state }
    #elseif WRONG_INPUT
        try builder.registerScopeInput(concurrent)
        _ = try builder.build().makeScope(with: concurrent, value: state)
    #elseif WRONG_CACHE
        _ = try builder.build().makeScope(with: input, value: NSCache<NSString, NSString>())
    #elseif RAW_LOOKUP
        _ = try builder.build().resolve((any Service & Sendable).self)
    #elseif RAW_REGISTRATION
        try builder.register((any Service).self, instance: state)
    #elseif RAW_INPUT
        try builder.registerScopeInput((any Service).self)
    #else
        try builder.register(local, instance: state)
        try builder.registerScopeInput(input)
        let graph = try builder.build().makeScope(with: input, value: NSCache<NSString, NSNumber>())
        _ = try graph.resolveIfPresent(concurrent)
        let key = DependencyKey<any Sendable>()
        try builder.register(key, instance: Live())
    #endif
}
