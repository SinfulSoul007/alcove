#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import ArdiaEngineServices
import BrowserCore

private func chromiumPrivateUBlockConfigureReply(_ context: UnsafeMutableRawPointer?, _ json: UnsafePointer<CChar>?) {
    guard let context else { return }
    EngineServiceReplyTokens.shared.receive(UInt(bitPattern: context), bytes: json)
}

/// Installs the reviewed release in the regular parent reserved for one private
/// group. Activation uses the same parent and confirms the grant in its registry.
@MainActor final class ChromiumPrivateUBlockInstallation {
    typealias Scope = EnginePrivateExtensionsScope<ArdiaCoreProfile>
    typealias Cancel = ChromiumOriginalUBlockInstallation.Cancel
    typealias Publication = ChromiumOriginalUBlockInstallation.Publication
    typealias Activation = EnginePrivateExtensionActivationSession<ArdiaCoreProfile>
    typealias Completion = Activation.Completion

    @MainActor private final class Operation {
        let id = UUID()
        let scope: Scope
        let lifetime: EngineExtensionManagementLifetime
        let complete: Completion
        weak var window: NSWindow?
        var cancel: Cancel?
        var publishedRevision: InstalledExtensionPackage?

        init(window: NSWindow, scope: Scope, cachedCurrent: @escaping @MainActor () -> Bool,
             complete: @escaping Completion) {
            self.window = window
            self.scope = scope
            self.complete = complete
            lifetime = EngineExtensionManagementLifetime(cachedCurrent: cachedCurrent)
        }

        func finish(_ result: Result<String, EngineExtensionCatalogFailure>) {
            lifetime.invalidate()
            let cancel = self.cancel
            self.cancel = nil
            cancel?()
            complete(result)
        }
    }

    private weak var runtime: ChromiumApplicationRuntime?
    private let installer: ChromiumExtensionInstallation
    private let original: ChromiumOriginalUBlockInstallation
    private let catalog: ChromiumExtensionCatalog
    private var operations: [UUID: Operation] = [:]
    private var stopped = false

    init(runtime: ChromiumApplicationRuntime) {
        self.runtime = runtime
        let installer = ChromiumExtensionInstallation(runtime: runtime)
        self.installer = installer
        original = ChromiumOriginalUBlockInstallation(runtime: runtime, installer: installer)
        catalog = ChromiumExtensionCatalog(runtime: runtime, locate: { _ in nil })
    }

    deinit {
        let pending = Array(operations.values)
        Task { @MainActor in
            for operation in pending { operation.finish(.failure(.cancelled)) }
        }
    }

    @discardableResult func install(
        from window: NSWindow,
        scope: Scope,
        cachedCurrent: @escaping @MainActor () -> Bool,
        observe: @escaping @MainActor (@escaping @MainActor () -> Void) -> Cancel,
        published: Publication? = nil,
        complete: @escaping Completion
    ) -> Cancel {
        guard !stopped, !EngineNativeEvents.isDelivering, runtime?.application.engineIsReady == true,
              window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
              ChromiumOriginalUBlockInstallation.matchesPrivateScope(scope, parentScope: scope.parentScope) else {
            complete(.failure(.unavailable))
            return {}
        }
        guard operations.count < 8, !operations.values.contains(where: {
            $0.window === window || $0.scope.storageID == scope.storageID
        }) else {
            complete(.failure(.busy))
            return {}
        }
        let operation = Operation(window: window, scope: scope, cachedCurrent: cachedCurrent, complete: complete)
        operations[operation.id] = operation
        guard isCurrent(operation) else {
            finish(operation, .failure(.unavailable))
            return {}
        }

        let cancel = original.install(
            from: window, profileID: scope.storageID, profileName: "Private Window Group", scope: scope.parentScope,
            privateScope: scope, activate: { [weak self, weak operation] id, directory, answer in
                guard let self, let operation else {
                    answer(.failure(.cancelled))
                    return {}
                }
                return self.activate(operation, extensionID: id, directory: directory, answer: answer)
            }, published: { [weak self, weak operation] revision in
                guard let self, let operation, self.contains(operation) else { return }
                operation.publishedRevision = revision
                published?(revision)
            }, cachedCurrent: { [weak self, weak operation] in
                guard let self, let operation else { return false }
                return cachedCurrent() && self.contains(operation)
            }, observe: { [weak operation] changed in
                observe { [weak operation] in
                    operation?.lifetime.authorityChanged()
                    changed()
                }
            }, complete: { [weak self, weak operation] result in
                guard let self, let operation else { return }
                if case .failure(.cancelled) = result {
                    self.finish(operation, result)
                    return
                }
                guard self.isCurrent(operation) else {
                    self.finish(operation, .failure(.cancelled))
                    return
                }
                if case .success = result,
                   !ChromiumOriginalUBlockInstallation.publishedRevisionIsCurrent(operation.publishedRevision) {
                    self.finish(operation, .failure(.cancelled))
                    return
                }
                self.finish(operation, result)
            }
        )
        guard contains(operation) else {
            cancel()
            return {}
        }
        operation.cancel = cancel
        return { [weak self, weak operation] in
            guard let self, let operation else { return }
            self.finish(operation, .failure(.cancelled))
        }
    }

    private func activate(_ operation: Operation, extensionID: String, directory: URL,
                          answer: @escaping Completion) -> Cancel {
        guard isCurrent(operation), let revision = operation.publishedRevision,
              revision.url.path.utf8.elementsEqual(directory.path.utf8),
              ChromiumOriginalUBlockInstallation.publishedRevisionIsCurrent(revision) else {
            answer(.failure(.cancelled))
            return {}
        }
        let ready: Activation.Gate = { [weak self, weak operation] in
            guard let self, let operation else { return false }
            return self.isReady(operation)
        }
        let activation = Activation(
            scope: operation.scope.parentScope, isReady: ready,
            schedule: EngineNativeEvents.scheduleAfterDelivery, startTimeout: { expired in
                let task = Task { @MainActor in
                    do {
                        try await Task.sleep(for: .seconds(45))
                        expired()
                    } catch {}
                }
                return { task.cancel() }
            }, scheduleRecheck: { recheck in
                let task = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(100)) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    recheck()
                }
                return { task.cancel() }
            }, load: { [weak self, weak operation] parentScope, gate, answer in
                guard let self, let operation,
                      ChromiumOriginalUBlockInstallation.matchesPrivateScope(operation.scope, parentScope: parentScope),
                      ready(), gate() else {
                    answer(.failure(.cancelled))
                    return {}
                }
                let target = ChromiumExtensionCatalog.Requests.Target(
                    surface: parentScope, isPrivate: false, isCurrent: ready, observe: { _ in {} }
                )
                return self.catalog.load(target: target, isCurrent: gate, complete: answer)
            }, configure: { [weak self, weak operation] parentScope, id, gate, answer in
                guard let self, let operation else {
                    answer(.failure(.cancelled))
                    return {}
                }
                return self.configure(operation, parentScope: parentScope, extensionID: id, gate: gate, answer: answer)
            }
        )
        guard activation.begin(extensionID: extensionID, publishedDirectory: directory.path, complete: answer) else {
            answer(.failure(.unavailable))
            return {}
        }
        return { activation.cancel() }
    }

    private func configure(_ operation: Operation, parentScope: Activation.Scope, extensionID: String,
                           gate: @escaping Activation.Gate, answer: @escaping Activation.ConfigureCompletion) -> Cancel {
        guard !EngineNativeEvents.isDelivering, let runtime, isReady(operation),
              ChromiumOriginalUBlockInstallation.matchesPrivateScope(operation.scope, parentScope: parentScope),
              extensionID.utf8.count == 32, extensionID.utf8.allSatisfy({ (97...112).contains($0) }),
              let function = alcove_extension_configure_function() else {
            answer(.failure(.unavailable))
            return {}
        }
        // Chrome IDs contain only a–p. This is the only option this adapter sends.
        let json = "{\"id\":\"\(extensionID)\",\"options\":{\"incognito\":true}}"
        let tokens = EngineServiceReplyTokens.shared
        guard let token = tokens.register({ reply in
            Task { @MainActor in
                EngineNativeEvents.scheduleAfterDelivery {
                    do {
                        try EngineExtensionManagementCommand.validateAcknowledgement(reply.get())
                        answer(.success(()))
                    } catch {
                        answer(.failure(error as? EngineExtensionCatalogFailure ?? .invalidReply))
                    }
                }
            }
        }) else {
            answer(.failure(.busy))
            return {}
        }
        let cancel: Cancel = { tokens.cancel(token) }
        parentScope.directory.withCString { directory in
            json.withCString { arguments in
                // The transaction's gate includes the exact held parent scope
                // and the fresh catalog authorization for this configure step.
                guard isReady(operation), gate(), contains(operation), runtime.application.engineIsReady,
                      ChromiumOriginalUBlockInstallation.publishedRevisionIsCurrent(operation.publishedRevision) else {
                    cancel()
                    answer(.failure(.cancelled))
                    return
                }
                function(directory, arguments, chromiumPrivateUBlockConfigureReply, UnsafeMutableRawPointer(bitPattern: token))
            }
        }
        return cancel
    }

    private func contains(_ operation: Operation) -> Bool {
        !stopped && operations[operation.id] === operation
    }

    private func isReady(_ operation: Operation) -> Bool {
        guard !EngineNativeEvents.isDelivering, contains(operation), runtime?.application.engineIsReady == true,
              let window = operation.window, window.isVisible, !window.isMiniaturized,
              operation.lifetime.isCurrent(operation.scope.isOwnerCurrent) else { return false }
        return !EngineNativeEvents.isDelivering && contains(operation) && runtime?.application.engineIsReady == true
    }

    private func isCurrent(_ operation: Operation) -> Bool {
        isReady(operation) && operation.scope.isCurrent() && isReady(operation)
    }

    private func finish(_ operation: Operation, _ result: Result<String, EngineExtensionCatalogFailure>) {
        guard operations[operation.id] === operation else { return }
        operations.removeValue(forKey: operation.id)
        operation.lifetime.invalidate()
        if EngineNativeEvents.isDelivering {
            EngineNativeEvents.scheduleAfterDelivery { operation.finish(result) }
        } else {
            operation.finish(result)
        }
    }

    func retire(window: NSWindow) {
        for operation in Array(operations.values) where operation.window === window {
            finish(operation, .failure(.cancelled))
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        for operation in Array(operations.values) { finish(operation, .failure(.cancelled)) }
        let cleanup: @MainActor () -> Void = { [original, installer, catalog] in
            original.stop()
            installer.stop()
            catalog.stop()
        }
        if EngineNativeEvents.isDelivering { EngineNativeEvents.scheduleAfterDelivery(cleanup) }
        else { cleanup() }
    }
}
#endif
