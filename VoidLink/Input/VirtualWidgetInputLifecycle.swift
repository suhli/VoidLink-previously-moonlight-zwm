//
//  VirtualWidgetInputLifecycle.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation

// MARK: - Immutable Input Context

/// Immutable snapshot of widget and session identity captured when scheduling or starting
/// an input action. Press and release paths MUST reuse the same context so owner IDs never drift.
struct WidgetInputContext: Equatable, Hashable {
    let sessionGeneration: UInt64
    let widgetInstanceId: UInt64
    let sequence: Int16
    let ownerId: String
    let operationGeneration: UInt64
    let sourceKind: InputSourceKind

    init(
        sessionGeneration: UInt64,
        widgetInstanceId: UInt64,
        sequence: Int16,
        ownerId: String? = nil,
        operationGeneration: UInt64 = 0,
        sourceKind: InputSourceKind = .normalTouch
    ) {
        self.sessionGeneration = sessionGeneration
        self.widgetInstanceId = widgetInstanceId
        self.sequence = sequence
        self.ownerId = ownerId ?? Self.baseOwnerId(
            sessionGeneration: sessionGeneration,
            widgetInstanceId: widgetInstanceId,
            sequence: sequence
        )
        self.operationGeneration = operationGeneration
        self.sourceKind = sourceKind
    }

    static func baseOwnerId(sessionGeneration: UInt64, widgetInstanceId: UInt64, sequence: Int16) -> String {
        "widget:g\(sessionGeneration):i\(widgetInstanceId):s\(sequence)"
    }

    static func instanceOwnerPrefix(sessionGeneration: UInt64, widgetInstanceId: UInt64) -> String {
        "widget:g\(sessionGeneration):i\(widgetInstanceId):"
    }

    var inputSourceToken: InputSourceToken {
        InputSourceToken(kind: sourceKind, ownerId: ownerId)
    }

    func withTaskScope(_ taskId: UInt64, sourceKind: InputSourceKind? = nil) -> WidgetInputContext {
        WidgetInputContext(
            sessionGeneration: sessionGeneration,
            widgetInstanceId: widgetInstanceId,
            sequence: sequence,
            ownerId: "\(ownerId):t\(taskId)",
            operationGeneration: operationGeneration,
            sourceKind: sourceKind ?? self.sourceKind
        )
    }
}

// MARK: - Thread-Safe Value-Type Widget Lifecycle Registry

/// Thread-safe mirror of active virtual widget lifecycle state.
/// UIKit view properties and `OnScreenWidgetView.mapping` remain strictly owned by the main thread;
/// asynchronous/serial input execution checks validity against this lock-protected value table so
/// background threads never race on Swift Dictionaries or UIKit objects.
final class WidgetInputLifecycleRegistry {
    static let shared = WidgetInputLifecycleRegistry()

    struct Entry: Equatable {
        let widgetInstanceId: UInt64
        var sequence: Int16
        var sessionGeneration: UInt64
        var operationGeneration: UInt64
        var isAttached: Bool
        var isInteractive: Bool
        var isInvalidated: Bool
    }

    private let lock = NSRecursiveLock()
    private var activeInstanceBySequence: [Int16: UInt64] = [:]
    private var entries: [UInt64: Entry] = [:]
    private var isEditMode: Bool = false
    private var isOnboardingBlockingInput: Bool = false
    private let sessionGenerationProvider: () -> UInt64

    init(sessionGenerationProvider: @escaping () -> UInt64 = { OnScreenControls.currentInputSessionGeneration() }) {
        self.sessionGenerationProvider = sessionGenerationProvider
    }

    func effectiveSessionGeneration() -> UInt64 {
        sessionGenerationProvider()
    }

    func setEditMode(_ editMode: Bool) {
        lock.lock()
        isEditMode = editMode
        lock.unlock()
    }

    func setOnboardingBlockingInput(_ blocking: Bool) {
        lock.lock()
        isOnboardingBlockingInput = blocking
        lock.unlock()
    }

    /// Registers a live widget at `sequence`. Returns the previously mapped widget instance ID
    /// at the same sequence (if a different widget was replaced) so callers can cancel its tasks.
    @discardableResult
    func registerWidget(
        instanceId: UInt64,
        sequence: Int16,
        sessionGeneration: UInt64,
        isAttached: Bool,
        isInteractive: Bool
    ) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }

        var replacedInstanceId: UInt64?
        if let existing = activeInstanceBySequence[sequence], existing != instanceId {
            replacedInstanceId = existing
            if var oldEntry = entries[existing] {
                oldEntry.isInvalidated = true
                oldEntry.operationGeneration &+= 1
                entries[existing] = oldEntry
            }
        }

        if let existingSelf = entries[instanceId], existingSelf.sequence != sequence {
            if activeInstanceBySequence[existingSelf.sequence] == instanceId {
                activeInstanceBySequence.removeValue(forKey: existingSelf.sequence)
            }
        }

        let nextOpGen = (entries[instanceId]?.operationGeneration ?? 0) &+ 1
        entries[instanceId] = Entry(
            widgetInstanceId: instanceId,
            sequence: sequence,
            sessionGeneration: sessionGeneration,
            operationGeneration: nextOpGen,
            isAttached: isAttached,
            isInteractive: isInteractive,
            isInvalidated: false
        )
        activeInstanceBySequence[sequence] = instanceId
        return replacedInstanceId
    }

    func updateWidgetState(
        instanceId: UInt64,
        isAttached: Bool? = nil,
        isInteractive: Bool? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[instanceId], !entry.isInvalidated else { return }
        if let isAttached { entry.isAttached = isAttached }
        if let isInteractive { entry.isInteractive = isInteractive }
        entries[instanceId] = entry
    }

    /// Rebinds a currently active, non-invalidated widget to a new `sessionGeneration`.
    /// Returns the previous session generation if rebinding occurred, or `nil` if rejected.
    @discardableResult
    func rebindWidget(
        instanceId: UInt64,
        sequence: Int16,
        toSessionGeneration newSessionGen: UInt64
    ) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        guard activeInstanceBySequence[sequence] == instanceId,
              var entry = entries[instanceId],
              !entry.isInvalidated,
              entry.isAttached else {
            return nil
        }
        let oldGen = entry.sessionGeneration
        entry.sessionGeneration = newSessionGen
        entry.operationGeneration &+= 1
        entries[instanceId] = entry
        return oldGen
    }

    /// Marks a widget invalidated and unmaps it if it is currently mapped at its sequence.
    func unregisterWidget(instanceId: UInt64, sequence: Int16? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if var entry = entries[instanceId] {
            let seq = sequence ?? entry.sequence
            if activeInstanceBySequence[seq] == instanceId {
                activeInstanceBySequence.removeValue(forKey: seq)
            }
            entry.isInvalidated = true
            entry.isAttached = false
            entry.operationGeneration &+= 1
            entries[instanceId] = entry
        } else if let seq = sequence, activeInstanceBySequence[seq] == instanceId {
            activeInstanceBySequence.removeValue(forKey: seq)
        }
    }

    func removeSequence(_ sequence: Int16) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        guard let instanceId = activeInstanceBySequence.removeValue(forKey: sequence) else {
            return nil
        }
        if var entry = entries[instanceId] {
            entry.isInvalidated = true
            entry.isAttached = false
            entry.operationGeneration &+= 1
            entries[instanceId] = entry
        }
        return instanceId
    }

    @discardableResult
    func bumpOperationGeneration(forWidget instanceId: UInt64) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[instanceId] else { return 0 }
        entry.operationGeneration &+= 1
        entries[instanceId] = entry
        return entry.operationGeneration
    }

    func currentOperationGeneration(forWidget instanceId: UInt64) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return entries[instanceId]?.operationGeneration ?? 0
    }

    /// Clears all active sequence mappings and invalidates every registered widget.
    /// Returns all previously active widget instance IDs for task cancellation.
    @discardableResult
    func clearAllWidgets() -> [UInt64] {
        lock.lock()
        defer { lock.unlock() }
        let activeIds = Array(Set(activeInstanceBySequence.values).union(entries.keys))
        activeInstanceBySequence.removeAll()
        for id in activeIds {
            if var entry = entries[id] {
                entry.isInvalidated = true
                entry.isAttached = false
                entry.operationGeneration &+= 1
                entries[id] = entry
            }
        }
        entries.removeAll()
        return activeIds
    }

    func entry(forWidget instanceId: UInt64) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[instanceId]
    }

    func activeInstanceId(forSequence sequence: Int16) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return activeInstanceBySequence[sequence]
    }

    /// Strictly verifies whether `context` is still allowed to emit input into the active session.
    /// Returns `false` if the widget is missing from the active mapping, replaced, detached,
    /// hidden/non-interactive, in edit/onboarding mode, or from an outdated session/operation generation.
    func isValid(context: WidgetInputContext, requireMatchingOperationGeneration: Bool = true) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isValidLocked(context: context, requireMatchingOperationGeneration: requireMatchingOperationGeneration)
    }

    /// Atomically validates `context` and invokes `action` while holding the registry lock,
    /// eliminating TOCTOU windows between validity checks and input dispatch without `main.sync`.
    @discardableResult
    func performIfValid(
        context: WidgetInputContext,
        requireMatchingOperationGeneration: Bool = true,
        _ action: () -> Void
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isValidLocked(context: context, requireMatchingOperationGeneration: requireMatchingOperationGeneration) else {
            return false
        }
        action()
        return true
    }

    private func isValidLocked(context: WidgetInputContext, requireMatchingOperationGeneration: Bool) -> Bool {
        guard context.sessionGeneration == sessionGenerationProvider() else { return false }
        guard !isEditMode, !isOnboardingBlockingInput else { return false }
        guard activeInstanceBySequence[context.sequence] == context.widgetInstanceId else { return false }
        guard let entry = entries[context.widgetInstanceId],
              !entry.isInvalidated,
              entry.sequence == context.sequence,
              entry.sessionGeneration == context.sessionGeneration,
              entry.isAttached,
              entry.isInteractive else {
            return false
        }
        if requireMatchingOperationGeneration && entry.operationGeneration != context.operationGeneration {
            return false
        }
        return true
    }
}

// MARK: - Injectable Delayed Task Scheduler

protocol WidgetCancellableTask: AnyObject {
    func cancel()
    var isCancelled: Bool { get }
    var isFinished: Bool { get }
}

protocol WidgetDelayedTaskScheduler: AnyObject {
    @discardableResult
    func schedule(after delay: TimeInterval, execute block: @escaping () -> Void) -> WidgetCancellableTask
}

private final class DispatchWorkItemTask: WidgetCancellableTask {
    private let lock = NSLock()
    private var cancelled = false
    private var finished = false
    private let workItem: DispatchWorkItem

    init(workItem: DispatchWorkItem) {
        self.workItem = workItem
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled || workItem.isCancelled
    }

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    func markFinished() {
        lock.lock()
        finished = true
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        workItem.cancel()
    }
}

/// Serial production scheduler avoiding concurrent dictionary/state mutation and `main.sync`.
final class SerialQueueWidgetTaskScheduler: WidgetDelayedTaskScheduler {
    private let queue: DispatchQueue

    init(label: String = "com.voidlink.widget.delayedInput", qos: DispatchQoS = .userInteractive) {
        self.queue = DispatchQueue(label: label, qos: qos)
    }

    @discardableResult
    func schedule(after delay: TimeInterval, execute block: @escaping () -> Void) -> WidgetCancellableTask {
        var taskRef: DispatchWorkItemTask?
        let item = DispatchWorkItem {
            defer { taskRef?.markFinished() }
            guard taskRef?.isCancelled != true else { return }
            block()
        }
        let task = DispatchWorkItemTask(workItem: item)
        taskRef = task
        let clamped = max(0, delay)
        if clamped == 0 {
            queue.async(execute: item)
        } else {
            queue.asyncAfter(deadline: .now() + clamped, execute: item)
        }
        return task
    }
}

/// Deterministic virtual-clock scheduler for unit testing delayed input without real `sleep`.
final class ManualWidgetTaskScheduler: WidgetDelayedTaskScheduler {
    private final class ScheduledItem: WidgetCancellableTask {
        let id: UInt64
        let fireTime: TimeInterval
        let block: () -> Void
        private(set) var isCancelled = false
        private(set) var isFinished = false

        init(id: UInt64, fireTime: TimeInterval, block: @escaping () -> Void) {
            self.id = id
            self.fireTime = fireTime
            self.block = block
        }

        func markFinished() {
            isFinished = true
        }

        func cancel() {
            isCancelled = true
        }
    }

    private let lock = NSRecursiveLock()
    private var currentTime: TimeInterval = 0
    private var nextId: UInt64 = 0
    private var queue: [ScheduledItem] = []

    var now: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return currentTime
    }

    var pendingTaskCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return queue.filter { !$0.isCancelled }.count
    }

    @discardableResult
    func schedule(after delay: TimeInterval, execute block: @escaping () -> Void) -> WidgetCancellableTask {
        lock.lock()
        defer { lock.unlock() }
        nextId &+= 1
        let item = ScheduledItem(id: nextId, fireTime: currentTime + max(0, delay), block: block)
        queue.append(item)
        return item
    }

    func advance(by delta: TimeInterval) {
        lock.lock()
        currentTime += max(0, delta)
        lock.unlock()
        runDueTasks()
    }

    func runDueTasks() {
        while true {
            let nextItem: ScheduledItem? = {
                lock.lock()
                defer { lock.unlock() }
                queue.removeAll { $0.isCancelled }
                guard let idx = queue.indices.min(by: { lhs, rhs in
                    let a = queue[lhs]
                    let b = queue[rhs]
                    if abs(a.fireTime - b.fireTime) > 1e-9 {
                        return a.fireTime < b.fireTime
                    }
                    return a.id < b.id
                }) else {
                    return nil
                }
                guard queue[idx].fireTime <= currentTime + 1e-9 else {
                    return nil
                }
                return queue.remove(at: idx)
            }()
            guard let item = nextItem else { break }
            if !item.isCancelled {
                item.block()
            }
            item.markFinished()
        }
    }
}

// MARK: - Combo & After-Release Command Schedule Parser

struct ComboPressStep: Equatable {
    let rawToken: String
    let commandToken: String
    let startDelaySeconds: TimeInterval
    let autoReleaseDelaySeconds: TimeInterval?
}

struct ComboReleaseStep: Equatable {
    let commandToken: String
    let delaySeconds: TimeInterval
}

struct AfterReleaseStep: Equatable {
    let commandToken: String
    let startDelaySeconds: TimeInterval
    let holdDurationSeconds: TimeInterval
}

enum ComboCommandParser {
    static func parseMilliseconds(fromIntervalToken token: String?) -> UInt32 {
        guard let raw = token else { return 0 }
        let cleaned = raw.replacingOccurrences(of: "MS", with: "")
        return UInt32(cleaned) ?? 0
    }

    static func parseDotDurationMilliseconds(fromCommand token: String) -> UInt32 {
        guard token.contains(".") else { return 0 }
        let suffix = token.split(separator: ".").last.map(String.init)
        return parseMilliseconds(fromIntervalToken: suffix)
    }

    static func hasUniformInterval(_ commands: [String]) -> Bool {
        guard let last = commands.last else { return false }
        return last.contains("MS")
    }

    static func parsePressSteps(from commands: [String]) -> [ComboPressStep] {
        guard !commands.isEmpty else { return [] }
        let uniform = hasUniformInterval(commands)
        let uniformMs = uniform ? parseMilliseconds(fromIntervalToken: commands.last) : 0

        var steps: [ComboPressStep] = []
        var elapsedSeconds: TimeInterval = 0

        for (index, token) in commands.enumerated() {
            let isIntervalToken = token.contains("MS")
            let isLast = (index == commands.count - 1)

            if uniform || !isIntervalToken {
                if !isIntervalToken {
                    let baseToken: String
                    let autoRelease: TimeInterval?
                    if token.contains("."), let first = token.split(separator: ".").first {
                        baseToken = String(first)
                        autoRelease = Double(parseDotDurationMilliseconds(fromCommand: token)) / 1000.0
                    } else {
                        baseToken = token
                        autoRelease = nil
                    }
                    steps.append(ComboPressStep(
                        rawToken: token,
                        commandToken: baseToken,
                        startDelaySeconds: elapsedSeconds,
                        autoReleaseDelaySeconds: autoRelease
                    ))
                }
            }

            if !isLast {
                let stepDelayMs = uniform ? uniformMs : (isIntervalToken ? parseMilliseconds(fromIntervalToken: token) : 0)
                elapsedSeconds += Double(stepDelayMs) / 1000.0
            }
        }
        return steps
    }

    static func parseReleaseSteps(from commands: [String]) -> [ComboReleaseStep] {
        guard !commands.isEmpty else { return [] }
        let uniform = hasUniformInterval(commands)
        let uniformMs = uniform ? parseMilliseconds(fromIntervalToken: commands.last) : 0

        var steps: [ComboReleaseStep] = []
        var elapsedSeconds: TimeInterval = 0

        for (index, token) in commands.enumerated() {
            let isIntervalToken = token.contains("MS")
            let isLast = (index == commands.count - 1)

            if (uniform || !isIntervalToken) && !isIntervalToken && !token.contains(".") {
                steps.append(ComboReleaseStep(
                    commandToken: token,
                    delaySeconds: elapsedSeconds
                ))
            }

            if !isLast {
                let stepDelayMs = uniform ? uniformMs : (isIntervalToken ? parseMilliseconds(fromIntervalToken: token) : 0)
                elapsedSeconds += Double(stepDelayMs) / 1000.0
            }
        }
        return steps
    }

    static func parseAfterReleaseSteps(from commands: [String]) -> [AfterReleaseStep] {
        guard !commands.isEmpty else { return [] }
        let uniformInterval: UInt32? = commands.last.flatMap { token -> UInt32? in
            guard token.hasSuffix("MS"), let ms = UInt32(token.dropLast(2)) else { return nil }
            return ms
        }

        var steps: [AfterReleaseStep] = []
        var elapsedSeconds: TimeInterval = 0

        for (index, command) in commands.enumerated() {
            if command.hasSuffix("MS"), let ms = UInt32(command.dropLast(2)) {
                if uniformInterval == nil {
                    elapsedSeconds += Double(ms) / 1000.0
                }
                continue
            }
            guard let first = command.split(separator: ".", maxSplits: 1).first else { continue }
            let key = String(first)
            let holdMs: UInt32 = command.contains(".") ? parseDotDurationMilliseconds(fromCommand: command) : 30
            steps.append(AfterReleaseStep(
                commandToken: key,
                startDelaySeconds: elapsedSeconds,
                holdDurationSeconds: Double(holdMs) / 1000.0
            ))
            if index < commands.count - 1, let uniformInterval {
                elapsedSeconds += Double(uniformInterval) / 1000.0
            }
        }
        return steps
    }
}

// MARK: - Unified Cancellable Delayed Input Coordinator

/// Owns lifecycle-isolated combo execution, after-release sequences, and guarded delayed cleanup
/// across virtual gamepad widgets. Guarantees:
/// - Immutable `WidgetInputContext` captured at schedule time (never re-reads mutable ownerId).
/// - Strict validation against `WidgetInputLifecycleRegistry` before any press or delayed cleanup.
/// - Every key actually pressed is tracked and balanced with a release on completion or cancellation,
///   without releasing keys held by other widgets/sources or polluting newer sessions.
final class WidgetDelayedInputCoordinator {
    static let shared = WidgetDelayedInputCoordinator()

    private struct HeldKeyRecord: Hashable {
        let sessionGeneration: UInt64
        let key: LogicalInputKey
        let source: InputSourceToken
    }

    private let lock = NSRecursiveLock()
    private let registry: WidgetInputLifecycleRegistry
    private let inputState: VirtualInputStateManager
    private let scheduler: WidgetDelayedTaskScheduler
    private let scrollHandler: (Int8) -> Void

    private var nextTaskSequence: UInt64 = 0
    private var scheduledTasksByWidget: [UInt64: [WidgetCancellableTask]] = [:]
    private var heldKeysByWidget: [UInt64: Set<HeldKeyRecord>] = [:]

    init(
        registry: WidgetInputLifecycleRegistry = .shared,
        inputState: VirtualInputStateManager = .shared,
        scheduler: WidgetDelayedTaskScheduler = SerialQueueWidgetTaskScheduler(),
        scrollHandler: @escaping (Int8) -> Void = { LiSendScrollEvent($0) }
    ) {
        self.registry = registry
        self.inputState = inputState
        self.scheduler = scheduler
        self.scrollHandler = scrollHandler
    }

    private func allocateTaskId() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        nextTaskSequence &+= 1
        return nextTaskSequence
    }

    private func trackTask(_ task: WidgetCancellableTask, forWidget widgetInstanceId: UInt64) {
        lock.lock()
        var tasks = scheduledTasksByWidget[widgetInstanceId] ?? []
        if tasks.count >= 16 {
            tasks.removeAll { $0.isCancelled || $0.isFinished }
        }
        tasks.append(task)
        scheduledTasksByWidget[widgetInstanceId] = tasks
        lock.unlock()
    }

    private func recordHeldKey(_ key: LogicalInputKey, context: WidgetInputContext) {
        lock.lock()
        var set = heldKeysByWidget[context.widgetInstanceId] ?? []
        set.insert(HeldKeyRecord(
            sessionGeneration: context.sessionGeneration,
            key: key,
            source: context.inputSourceToken
        ))
        heldKeysByWidget[context.widgetInstanceId] = set
        lock.unlock()
    }

    private func releaseTrackedKey(_ key: LogicalInputKey, context: WidgetInputContext) {
        let record = HeldKeyRecord(
            sessionGeneration: context.sessionGeneration,
            key: key,
            source: context.inputSourceToken
        )
        lock.lock()
        let wasTracked = heldKeysByWidget[context.widgetInstanceId]?.remove(record) != nil
        if heldKeysByWidget[context.widgetInstanceId]?.isEmpty == true {
            heldKeysByWidget.removeValue(forKey: context.widgetInstanceId)
        }
        lock.unlock()

        guard context.sessionGeneration == registry.effectiveSessionGeneration() else {
            return
        }
        // Release through VirtualInputStateManager (idempotent if already released, respects multi-source refcount).
        if wasTracked || inputState.isPressed(key) {
            inputState.release(key, source: context.inputSourceToken)
        }
    }

    private func performPressCommand(
        _ commandToken: String,
        context: WidgetInputContext,
        excludeMouseButtons: Bool
    ) -> LogicalInputKey? {
        if !excludeMouseButtons,
           let mouseBtn = CommandManager.mouseButtonMappings[commandToken],
           abs(mouseBtn) == 0xFF {
            let emitted = registry.performIfValid(context: context) {
                scrollHandler(mouseBtn > 0 ? 3 : -3)
            }
            return emitted ? nil : nil
        }

        guard let key = VirtualInputStateManager.logicalKey(forCommandToken: commandToken) else {
            return nil
        }
        if excludeMouseButtons, case .mouseButton = key {
            return nil
        }

        var didPress = false
        registry.performIfValid(context: context) {
            recordHeldKey(key, context: context)
            inputState.press(key, source: context.inputSourceToken)
            didPress = true
        }
        return didPress ? key : nil
    }

    /// Schedules combo button press events using an immutable `context`.
    /// Steps with `startDelaySeconds == 0` execute immediately on the current thread to avoid
    /// unnecessary latency; delayed steps and `.duration` auto-releases are tracked and cancellable.
    func scheduleComboDown(
        commands: [String],
        context: WidgetInputContext,
        excludeMouseButtons: Bool = false
    ) {
        let steps = ComboCommandParser.parsePressSteps(from: commands)
        guard !steps.isEmpty else { return }

        let baseTaskId = allocateTaskId()
        for (idx, step) in steps.enumerated() {
            // Timed auto-release tokens get their own task-scoped ownerId so rapid overlapping
            // triggers do not prematurely release each other's held key.
            let stepContext: WidgetInputContext = {
                if step.autoReleaseDelaySeconds != nil {
                    return context.withTaskScope(baseTaskId &+ UInt64(idx))
                }
                return context
            }()

            let executePress: () -> Void = { [weak self] in
                guard let self else { return }
                guard let pressedKey = self.performPressCommand(
                    step.commandToken,
                    context: stepContext,
                    excludeMouseButtons: excludeMouseButtons
                ) else {
                    return
                }
                if let autoReleaseDelay = step.autoReleaseDelaySeconds {
                    let releaseTask = self.scheduler.schedule(after: autoReleaseDelay) { [weak self] in
                        self?.releaseTrackedKey(pressedKey, context: stepContext)
                    }
                    self.trackTask(releaseTask, forWidget: context.widgetInstanceId)
                }
            }

            if step.startDelaySeconds <= 0 {
                executePress()
            } else {
                let task = scheduler.schedule(after: step.startDelaySeconds, execute: executePress)
                trackTask(task, forWidget: context.widgetInstanceId)
            }
        }
    }

    /// Schedules combo button release events using the exact `context` captured at press time.
    func scheduleComboUp(
        commands: [String],
        context: WidgetInputContext
    ) {
        let steps = ComboCommandParser.parseReleaseSteps(from: commands)
        guard !steps.isEmpty else { return }

        for step in steps {
            guard let key = VirtualInputStateManager.logicalKey(forCommandToken: step.commandToken) else {
                continue
            }
            let executeRelease: () -> Void = { [weak self] in
                self?.releaseTrackedKey(key, context: context)
            }
            if step.delaySeconds <= 0 {
                executeRelease()
            } else {
                let task = scheduler.schedule(after: step.delaySeconds, execute: executeRelease)
                trackTask(task, forWidget: context.widgetInstanceId)
            }
        }
    }

    /// Schedules a single timed pulse (press now if valid, release after `holdDuration`).
    func scheduleTimedPulse(
        commands: [String],
        holdDuration: TimeInterval,
        context: WidgetInputContext,
        excludeMouseButtons: Bool = false
    ) {
        let taskId = allocateTaskId()
        let pulseContext = context.withTaskScope(taskId)
        var pressedKeys: [LogicalInputKey] = []
        for token in commands {
            let base = token.split(separator: ".").first.map(String.init) ?? token
            if let key = performPressCommand(base, context: pulseContext, excludeMouseButtons: excludeMouseButtons) {
                pressedKeys.append(key)
            }
        }
        guard !pressedKeys.isEmpty else { return }
        let releaseTask = scheduler.schedule(after: holdDuration) { [weak self] in
            guard let self else { return }
            for key in pressedKeys {
                self.releaseTrackedKey(key, context: pulseContext)
            }
        }
        trackTask(releaseTask, forWidget: context.widgetInstanceId)
    }

    /// Schedules post-release combo actions (`PRESS|AFTER_RELEASE` syntax) with full lifecycle isolation.
    func scheduleAfterRelease(
        commands: [String],
        context: WidgetInputContext,
        excludeMouseButtons: Bool = false
    ) {
        let steps = ComboCommandParser.parseAfterReleaseSteps(from: commands)
        guard !steps.isEmpty else { return }

        let sequenceTaskId = allocateTaskId()
        for (idx, step) in steps.enumerated() {
            let stepContext = context.withTaskScope(sequenceTaskId &+ UInt64(idx))
            let startTask = scheduler.schedule(after: step.startDelaySeconds) { [weak self] in
                guard let self else { return }
                guard let pressedKey = self.performPressCommand(
                    step.commandToken,
                    context: stepContext,
                    excludeMouseButtons: excludeMouseButtons
                ) else {
                    return
                }
                let releaseTask = self.scheduler.schedule(after: step.holdDurationSeconds) { [weak self] in
                    self?.releaseTrackedKey(pressedKey, context: stepContext)
                }
                self.trackTask(releaseTask, forWidget: context.widgetInstanceId)
            }
            trackTask(startTask, forWidget: context.widgetInstanceId)
        }
    }

    /// Schedules an arbitrary delayed action (e.g. stick center clear, DPAD cleanup) guarded
    /// atomically against `WidgetInputLifecycleRegistry` and cancelled on widget invalidation.
    @discardableResult
    func scheduleGuardedAction(
        after delay: TimeInterval,
        context: WidgetInputContext,
        requireMatchingOperationGeneration: Bool = true,
        action: @escaping () -> Void
    ) -> WidgetCancellableTask {
        let task = scheduler.schedule(after: delay) { [weak self] in
            guard let self else { return }
            self.registry.performIfValid(
                context: context,
                requireMatchingOperationGeneration: requireMatchingOperationGeneration,
                action
            )
        }
        trackTask(task, forWidget: context.widgetInstanceId)
        return task
    }

    /// Cancels all pending delayed tasks for `widgetInstanceId` and immediately releases any keys
    /// already pressed by this widget instance in the active session (preserving other owners).
    func cancelAndRelease(
        forWidgetInstanceId widgetInstanceId: UInt64,
        sessionGeneration: UInt64? = nil,
        releaseOwnedInputs: Bool = true
    ) {
        lock.lock()
        let tasks = scheduledTasksByWidget.removeValue(forKey: widgetInstanceId) ?? []
        let held = heldKeysByWidget.removeValue(forKey: widgetInstanceId) ?? []
        lock.unlock()

        for task in tasks {
            task.cancel()
        }

        guard releaseOwnedInputs else { return }
        let activeSessionGen = registry.effectiveSessionGeneration()
        for record in held {
            if record.sessionGeneration == activeSessionGen {
                inputState.release(record.key, source: record.source)
            }
        }
        let targetSessionGen = sessionGeneration ?? activeSessionGen
        if targetSessionGen == activeSessionGen {
            let prefix = WidgetInputContext.instanceOwnerPrefix(
                sessionGeneration: targetSessionGen,
                widgetInstanceId: widgetInstanceId
            )
            inputState.releaseAll(forOwnerIdPrefix: prefix)
        }
    }

    /// Cancels all pending tasks across all widgets (used on session teardown / layout clear / edit entry).
    func cancelAllPendingTasks(releaseActiveSessionInputs: Bool = true) {
        lock.lock()
        let allTasks = scheduledTasksByWidget.values.flatMap { $0 }
        let allHeld = heldKeysByWidget.values.flatMap { $0 }
        scheduledTasksByWidget.removeAll()
        heldKeysByWidget.removeAll()
        lock.unlock()

        for task in allTasks {
            task.cancel()
        }
        guard releaseActiveSessionInputs else { return }
        let activeSessionGen = registry.effectiveSessionGeneration()
        for record in allHeld where record.sessionGeneration == activeSessionGen {
            inputState.release(record.key, source: record.source)
        }
    }

    func activeHeldKeyCount(forWidget widgetInstanceId: UInt64) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return heldKeysByWidget[widgetInstanceId]?.count ?? 0
    }
}
