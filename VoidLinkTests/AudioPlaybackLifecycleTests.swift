//
//  AudioPlaybackLifecycleTests.swift
//  VoidLinkTests
//
//  Regression tests for unified iOS/iPadOS/tvOS audio playback lifecycle:
//  - Initialization failure never marks backend ready
//  - Normal backpressure vs buffer consumption stall (separate cooldowns & fault recovery)
//  - Stale session / playback generation async callbacks ignored
//  - AudioSession interruption began/ended & SDL backend recovery
//  - Exclusive dual-backend lifecycle & mid-stream useSystemAudioEngine mutation protection
//  - Aggregated non-blocking telemetry snapshot counters
//

import AVFoundation
import XCTest
@testable import VoidLink

final class AudioPlaybackLifecycleTests: XCTestCase {

    func testInitializationFailureNeverMarksBackendReadyAndTriggersRecovery() {
        let tracker = VLAudioPlaybackStateTracker()
        tracker.configuredUseSystemAudioEngine = true
        let sessionGen = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)

        tracker.recordAudioSessionState(
            withActive: false,
            category: AVAudioSession.Category.playback.rawValue,
            mode: AVAudioSession.Mode.default.rawValue,
            outputRoutes: "Speaker",
            errorDescription: "AVAudioSession activation failed"
        )
        let applied = tracker.markBackendStartResult(
            false,
            engineRunning: false,
            playerPlaying: false,
            sessionGeneration: sessionGen,
            errorDescription: "Engine failed to start"
        )
        XCTAssertTrue(applied)

        let snapAfterFail = tracker.currentSnapshot()
        XCTAssertFalse(snapAfterFail.backendReady)
        XCTAssertFalse(snapAfterFail.audioSessionActive)
        XCTAssertEqual(snapAfterFail.muteReason, .initFailed)

        // Incoming audio frames must NOT be scheduled or inflate queuedFrames while unready
        var outPlaybackGen: UInt64 = 0
        var outSessionGen: UInt64 = 0
        var outMuteReason: VLAudioMuteReason = .none
        let action = tracker.evaluateAVAudioEngineSubmit(
            withFrames: 240,
            engineRunning: false,
            playerPlaying: false,
            inBackground: false,
            now: 10.0,
            outPlaybackGeneration: &outPlaybackGen,
            outSessionGeneration: &outSessionGen,
            outMuteReason: &outMuteReason
        )
        XCTAssertEqual(action, .dropAndRecoverEngine)
        XCTAssertEqual(outMuteReason, .initFailed)
        XCTAssertEqual(tracker.currentSnapshot().queuedFrames, 0)

        // Subsequent recovery succeeds and transitions cleanly to ready
        XCTAssertTrue(tracker.tryBeginFaultRecovery(forReason: "init_retry", sessionGeneration: sessionGen, now: 10.6, force: true))
        XCTAssertTrue(tracker.finishFaultRecoverySucceeded(true, engineRunning: true, playerPlaying: true, sessionGeneration: sessionGen, errorDescription: nil))

        let snapRecovered = tracker.currentSnapshot()
        XCTAssertTrue(snapRecovered.backendReady)
        XCTAssertEqual(snapRecovered.muteReason, .none)
        XCTAssertEqual(snapRecovered.recoveryAttempts, 1)
        XCTAssertEqual(snapRecovered.recoverySuccesses, 1)
    }

    func testBufferConsumptionStallBypassesNormalBackpressureCooldownAndRecovers() {
        let tracker = VLAudioPlaybackStateTracker()
        tracker.configuredUseSystemAudioEngine = true
        tracker.audioBufferLimitMs = 80 // 3840 frames @ 48kHz
        tracker.backpressureCooldownSeconds = 20.0
        tracker.stallThresholdSeconds = 0.6
        tracker.faultRecoveryMinIntervalSeconds = 1.0

        let sessionGen = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)
        XCTAssertTrue(tracker.markBackendStartResult(true, engineRunning: true, playerPlaying: true, sessionGeneration: sessionGen, errorDescription: nil))

        var pbGen: UInt64 = 0
        var sGen: UInt64 = 0
        var reason: VLAudioMuteReason = .none

        // 1. Fill queue to 80 ms (16 buffers x 240 frames = 3840 frames) at t=1.00..1.08
        for i in 0..<16 {
            let t = 1.0 + Double(i) * 0.005
            let action = tracker.evaluateAVAudioEngineSubmit(
                withFrames: 240,
                engineRunning: true,
                playerPlaying: true,
                inBackground: false,
                now: t,
                outPlaybackGeneration: &pbGen,
                outSessionGeneration: &sGen,
                outMuteReason: &reason
            )
            XCTAssertEqual(action, .schedule)
        }

        // 2. One extra buffer immediately triggers NORMAL backpressure (consumes the 20s backpressure cooldown)
        let bpAction = tracker.evaluateAVAudioEngineSubmit(
            withFrames: 240,
            engineRunning: true,
            playerPlaying: true,
            inBackground: false,
            now: 1.10,
            outPlaybackGeneration: &pbGen,
            outSessionGeneration: &sGen,
            outMuteReason: &reason
        )
        XCTAssertEqual(bpAction, .dropBackpressure)
        XCTAssertEqual(reason, .backpressure)

        // 3. Engine stops consuming (zero completion callbacks for >= 0.6s).
        // Even though we are STILL inside the 20s normal backpressure cooldown, stall detection MUST trigger fault recovery!
        let stallAction = tracker.evaluateAVAudioEngineSubmit(
            withFrames: 240,
            engineRunning: true,
            playerPlaying: true,
            inBackground: false,
            now: 1.70,
            outPlaybackGeneration: &pbGen,
            outSessionGeneration: &sGen,
            outMuteReason: &reason
        )
        XCTAssertEqual(stallAction, .dropAndRecoverStall)
        XCTAssertEqual(reason, .bufferStall)

        // Fault recovery MUST succeed (not blocked by normal backpressure's 20s cooldown)
        XCTAssertTrue(tracker.tryBeginFaultRecovery(forReason: "buffer_stall", sessionGeneration: sessionGen, now: 1.70, force: false))
        let oldPlaybackGen = pbGen
        XCTAssertTrue(tracker.finishFaultRecoverySucceeded(true, engineRunning: true, playerPlaying: true, sessionGeneration: sessionGen, errorDescription: nil))

        let postRecovery = tracker.currentSnapshot()
        XCTAssertGreaterThan(postRecovery.playbackGeneration, oldPlaybackGen)
        XCTAssertEqual(postRecovery.queuedFrames, 0)
        XCTAssertFalse(postRecovery.backpressureActive)
        XCTAssertEqual(postRecovery.muteReason, .none)

        // Next buffer schedules cleanly again
        let resumedAction = tracker.evaluateAVAudioEngineSubmit(
            withFrames: 240,
            engineRunning: true,
            playerPlaying: true,
            inBackground: false,
            now: 1.75,
            outPlaybackGeneration: &pbGen,
            outSessionGeneration: &sGen,
            outMuteReason: &reason
        )
        XCTAssertEqual(resumedAction, .schedule)
    }

    func testNormalBackpressureDrainsAndResumesWithoutTriggeringRecovery() {
        let tracker = VLAudioPlaybackStateTracker()
        tracker.configuredUseSystemAudioEngine = true
        tracker.audioBufferLimitMs = 80
        tracker.stallThresholdSeconds = 0.6

        let sessionGen = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)
        XCTAssertTrue(tracker.markBackendStartResult(true, engineRunning: true, playerPlaying: true, sessionGeneration: sessionGen, errorDescription: nil))

        var pbGen: UInt64 = 0
        var sGen: UInt64 = 0
        var reason: VLAudioMuteReason = .none

        // Fill to trigger limit (3840 frames)
        for i in 0..<16 {
            let action = tracker.evaluateAVAudioEngineSubmit(
                withFrames: 240,
                engineRunning: true,
                playerPlaying: true,
                inBackground: false,
                now: 5.0 + Double(i) * 0.005,
                outPlaybackGeneration: &pbGen,
                outSessionGeneration: &sGen,
                outMuteReason: &reason
            )
            XCTAssertEqual(action, .schedule)
        }

        // Burst triggers backpressure
        XCTAssertEqual(
            tracker.evaluateAVAudioEngineSubmit(
                withFrames: 240,
                engineRunning: true,
                playerPlaying: true,
                inBackground: false,
                now: 5.10,
                outPlaybackGeneration: &pbGen,
                outSessionGeneration: &sGen,
                outMuteReason: &reason
            ),
            .dropBackpressure
        )

        // Engine actively consumes 12 buffers -> 4 remaining (960 frames = 20ms <= 25ms resumeLimit)
        for i in 0..<12 {
            XCTAssertTrue(tracker.recordBufferRendered(withFrames: 240, sessionGeneration: sessionGen, playbackGeneration: pbGen, now: 5.12 + Double(i) * 0.005))
        }

        // Next submission resumes cleanly without any fault recovery
        XCTAssertEqual(
            tracker.evaluateAVAudioEngineSubmit(
                withFrames: 240,
                engineRunning: true,
                playerPlaying: true,
                inBackground: false,
                now: 5.20,
                outPlaybackGeneration: &pbGen,
                outSessionGeneration: &sGen,
                outMuteReason: &reason
            ),
            .schedule
        )
        XCTAssertEqual(tracker.currentSnapshot().recoveryAttempts, 0)
        XCTAssertEqual(tracker.currentSnapshot().renderedBuffers, 12)
        XCTAssertEqual(tracker.currentSnapshot().renderedFrames, 2880)
    }

    func testStaleSessionAndPlaybackGenerationCallbacksAreIgnored() {
        let tracker = VLAudioPlaybackStateTracker()
        tracker.configuredUseSystemAudioEngine = true

        // Session 1
        let gen1 = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)
        XCTAssertTrue(tracker.markBackendStartResult(true, engineRunning: true, playerPlaying: true, sessionGeneration: gen1, errorDescription: nil))

        var pbGen1: UInt64 = 0
        var sGen1: UInt64 = 0
        var reason: VLAudioMuteReason = .none
        XCTAssertEqual(
            tracker.evaluateAVAudioEngineSubmit(
                withFrames: 480,
                engineRunning: true,
                playerPlaying: true,
                inBackground: false,
                now: 1.0,
                outPlaybackGeneration: &pbGen1,
                outSessionGeneration: &sGen1,
                outMuteReason: &reason
            ),
            .schedule
        )

        // End session 1 and start session 2
        _ = tracker.endSession()
        let gen2 = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)
        XCTAssertGreaterThan(gen2, gen1)
        XCTAssertTrue(tracker.markBackendStartResult(true, engineRunning: true, playerPlaying: true, sessionGeneration: gen2, errorDescription: nil))

        var pbGen2: UInt64 = 0
        var sGen2: UInt64 = 0
        XCTAssertEqual(
            tracker.evaluateAVAudioEngineSubmit(
                withFrames: 480,
                engineRunning: true,
                playerPlaying: true,
                inBackground: false,
                now: 2.0,
                outPlaybackGeneration: &pbGen2,
                outSessionGeneration: &sGen2,
                outMuteReason: &reason
            ),
            .schedule
        )
        XCTAssertEqual(tracker.currentSnapshot().queuedFrames, 480)

        // Stale callbacks from session 1 MUST all be rejected without mutating session 2
        XCTAssertFalse(tracker.recordBufferRendered(withFrames: 480, sessionGeneration: gen1, playbackGeneration: pbGen1, now: 2.1))
        XCTAssertFalse(tracker.markBackendStartResult(false, engineRunning: false, playerPlaying: false, sessionGeneration: gen1, errorDescription: "stale fail"))
        XCTAssertFalse(tracker.markInterruptionBegan(forSessionGeneration: gen1))
        XCTAssertFalse(tracker.tryBeginFaultRecovery(forReason: "stale", sessionGeneration: gen1, now: 2.1, force: true))
        XCTAssertFalse(tracker.finishFaultRecoverySucceeded(false, engineRunning: false, playerPlaying: false, sessionGeneration: gen1, errorDescription: "stale"))

        let snap2 = tracker.currentSnapshot()
        XCTAssertEqual(snap2.sessionGeneration, gen2)
        XCTAssertEqual(snap2.queuedFrames, 480)
        XCTAssertTrue(snap2.backendReady)
        XCTAssertFalse(snap2.audioSessionInterrupted)
    }

    func testAudioSessionInterruptionLifecycleAndSDLBackendRecovery() {
        let tracker = VLAudioPlaybackStateTracker()
        tracker.configuredUseSystemAudioEngine = false // Select SDL backend
        tracker.stallThresholdSeconds = 0.5

        let sessionGen = tracker.beginSession(withSampleRate: 48_000, channelCount: 6)
        XCTAssertEqual(tracker.currentSnapshot().activeBackend, .SDL)
        XCTAssertTrue(tracker.markBackendStartResult(true, engineRunning: true, playerPlaying: true, sessionGeneration: sessionGen, errorDescription: nil))

        // Mid-stream mutation of configuredUseSystemAudioEngine must NOT switch activeBackend mid-session
        tracker.configuredUseSystemAudioEngine = true
        XCTAssertEqual(tracker.currentSnapshot().activeBackend, .SDL)

        // Interruption began pauses & invalidates queue
        XCTAssertTrue(tracker.markInterruptionBegan(forSessionGeneration: sessionGen))
        XCTAssertTrue(tracker.currentSnapshot().audioSessionInterrupted)
        XCTAssertEqual(tracker.currentSnapshot().muteReason, .interrupted)

        var shouldDrop: ObjCBool = false
        var needsRecover: ObjCBool = false
        var muteReason: VLAudioMuteReason = .none
        let canQueueWhileInterrupted = tracker.recordSDLQueueState(
            withQueuedBytes: 0,
            frameSize: 5760,
            isPlaying: false,
            now: 3.0,
            outShouldDrop: &shouldDrop,
            outNeedsRecover: &needsRecover,
            outMuteReason: &muteReason
        )
        XCTAssertFalse(canQueueWhileInterrupted)
        XCTAssertTrue(shouldDrop.boolValue)
        XCTAssertFalse(needsRecover.boolValue)
        XCTAssertEqual(muteReason, .interrupted)

        // Interruption ended -> SDL paused state requests recovery cleanly (never hangs)
        XCTAssertTrue(tracker.markInterruptionEnded(forSessionGeneration: sessionGen))
        let canQueuePaused = tracker.recordSDLQueueState(
            withQueuedBytes: 0,
            frameSize: 5760,
            isPlaying: false,
            now: 3.5,
            outShouldDrop: &shouldDrop,
            outNeedsRecover: &needsRecover,
            outMuteReason: &muteReason
        )
        XCTAssertFalse(canQueuePaused)
        XCTAssertTrue(needsRecover.boolValue)
        XCTAssertEqual(muteReason, .sdlNotPlaying)

        // Next session picks up the updated configuredUseSystemAudioEngine = true
        _ = tracker.endSession()
        let nextGen = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)
        XCTAssertGreaterThan(nextGen, sessionGen)
        XCTAssertEqual(tracker.currentSnapshot().activeBackend, .avAudioEngine)
    }

    func testAggregatedTelemetryTracksPacketsDecodePeakAndMuteTransitions() {
        let tracker = VLAudioPlaybackStateTracker()
        tracker.configuredUseSystemAudioEngine = true
        let sessionGen = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)
        XCTAssertTrue(tracker.markBackendStartResult(true, engineRunning: true, playerPlaying: true, sessionGeneration: sessionGen, errorDescription: nil))

        tracker.recordPacketReceived(withDecodeLength: 240, pcmPeak: 0.42)
        tracker.recordPacketReceived(withDecodeLength: 240, pcmPeak: 0.87)
        tracker.recordPacketReceived(withDecodeLength: -4, pcmPeak: 0.0)
        tracker.recordDroppedPacket(for: .none, isPendingLimit: true)

        let first = tracker.takeTelemetrySnapshotIfDue(at: 10.0, force: false, minIntervalSeconds: 2.0)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.packetsReceived, 4)
        XCTAssertEqual(first?.opusDecodeSucceeded, 2)
        XCTAssertEqual(first?.opusDecodeFailed, 1)
        XCTAssertEqual(first?.droppedByPendingLimit, 1)
        XCTAssertEqual(Double(first?.pcmPeak ?? 0), 0.87, accuracy: 0.001)

        // Within 2s with no muteReason change -> rate-limited (nil)
        XCTAssertNil(tracker.takeTelemetrySnapshotIfDue(at: 10.5, force: false, minIntervalSeconds: 2.0))

        // After 2s -> due again with reset peak window
        tracker.recordPacketReceived(withDecodeLength: 240, pcmPeak: 0.15)
        let second = tracker.takeTelemetrySnapshotIfDue(at: 12.1, force: false, minIntervalSeconds: 2.0)
        XCTAssertNotNil(second)
        XCTAssertEqual(Double(second?.pcmPeak ?? 0), 0.15, accuracy: 0.001)
    }

    // MARK: - Injectable System Driver & Controller Decision-Path Regression Tests

    private final class MockAudioPlaybackSystemDriver: NSObject, VLAudioPlaybackSystemDriver {
        var nextSessionActive = true
        var nextSessionError: String?
        var nextBackendStarted = true
        var nextEngineRunning = true
        var nextPlayerPlaying = true
        var nextBackendError: String?

        var currentEngineRunning = false
        var currentPlayerPlaying = false

        var activateCallCount = 0
        var restartCallCount = 0
        var stopForInterruptionCallCount = 0
        var lastRestartedBackend: VLAudioPlaybackBackend = .none
        var lastStoppedBackend: VLAudioPlaybackBackend = .none

        var onConfigureAndActivate: ((Bool) -> Void)?
        var onRestartOrRebuild: ((VLAudioPlaybackBackend, UInt64, Bool) -> Void)?

        func configureAndActivateAudioSession(_ configureCategory: Bool) -> VLAudioSessionActivationResult {
            activateCallCount += 1
            onConfigureAndActivate?(configureCategory)
            let res = VLAudioSessionActivationResult()
            res.active = nextSessionActive
            res.category = AVAudioSession.Category.playback.rawValue
            res.mode = AVAudioSession.Mode.default.rawValue
            res.outputRoutes = "Speaker"
            res.errorDescription = nextSessionActive ? nil : (nextSessionError ?? "Mock AVAudioSession activation failed")
            return res
        }

        func isBackendHealthy(
            _ backend: VLAudioPlaybackBackend,
            engineRunning outEngineRunning: UnsafeMutablePointer<ObjCBool>,
            playerPlaying outPlayerPlaying: UnsafeMutablePointer<ObjCBool>
        ) -> Bool {
            outEngineRunning.pointee = ObjCBool(currentEngineRunning)
            outPlayerPlaying.pointee = ObjCBool(currentPlayerPlaying)
            return currentEngineRunning && currentPlayerPlaying
        }

        func restartOrRebuildBackend(
            _ backend: VLAudioPlaybackBackend,
            sampleRate: Int32,
            channelCount: Int32,
            sessionGeneration sessionGen: UInt64,
            forceRebuild: Bool
        ) -> VLAudioBackendExecutionResult {
            restartCallCount += 1
            lastRestartedBackend = backend
            onRestartOrRebuild?(backend, sessionGen, forceRebuild)
            let res = VLAudioBackendExecutionResult()
            res.started = nextBackendStarted
            res.engineRunning = nextEngineRunning
            res.playerPlaying = nextPlayerPlaying
            res.errorDescription = (nextBackendStarted && nextEngineRunning && nextPlayerPlaying)
                ? nil : (nextBackendError ?? "Mock backend start failed")
            currentEngineRunning = nextEngineRunning
            currentPlayerPlaying = nextPlayerPlaying
            return res
        }

        func stopBackend(forInterruption backend: VLAudioPlaybackBackend) {
            stopForInterruptionCallCount += 1
            lastStoppedBackend = backend
            currentEngineRunning = false
            currentPlayerPlaying = false
        }
    }

    private func makeController(useAVAudioEngine: Bool) -> (VLAudioPlaybackStateTracker, MockAudioPlaybackSystemDriver, VLAudioPlaybackController, UInt64) {
        let tracker = VLAudioPlaybackStateTracker()
        tracker.configuredUseSystemAudioEngine = useAVAudioEngine
        let driver = MockAudioPlaybackSystemDriver()
        let queue = DispatchQueue(label: "test.voidlink.audio.control.\(UUID().uuidString)")
        let controller = VLAudioPlaybackController(tracker: tracker, driver: driver, controlQueue: queue)
        let sessionGen = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)
        var sessionActive: ObjCBool = false
        var errDesc: NSString?
        let ok = controller.initializeSessionOnControlQueue(
            withSampleRate: 48_000,
            channelCount: 2,
            sessionGeneration: sessionGen,
            outSessionActive: &sessionActive,
            outErrorDescription: &errDesc
        )
        XCTAssertTrue(ok)
        XCTAssertTrue(sessionActive.boolValue)
        XCTAssertNil(errDesc)
        return (tracker, driver, controller, sessionGen)
    }

    func testMissingInterruptionEndedRecoversOnForegroundForBothBackends() {
        for useAV in [true, false] {
            let (tracker, driver, controller, sessionGen) = makeController(useAVAudioEngine: useAV)
            let expectedBackend: VLAudioPlaybackBackend = useAV ? .avAudioEngine : .SDL

            // Interruption begins; NO ended notification is ever delivered.
            controller.handleInterruptionBegan(forSessionGeneration: sessionGen)
            controller.waitForPendingControlOperations()

            let snapInterrupted = tracker.currentSnapshot()
            XCTAssertTrue(snapInterrupted.audioSessionInterrupted)
            XCTAssertFalse(snapInterrupted.audioSessionActive)
            XCTAssertFalse(snapInterrupted.backendReady)
            XCTAssertEqual(snapInterrupted.muteReason, .interrupted)
            XCTAssertEqual(driver.stopForInterruptionCallCount, 1)

            // Non-probe recovery request while interrupted MUST NOT probe AudioSession or wake playback.
            let activateBeforeNonProbe = driver.activateCallCount
            controller.requestRecovery(
                forReason: "engine_stopped",
                sessionGeneration: sessionGen,
                forceRebuild: false,
                reconfigureAudioSession: false,
                forceBypassBackoff: true,
                allowInterruptionProbe: false
            )
            controller.waitForPendingControlOperations()
            XCTAssertEqual(driver.activateCallCount, activateBeforeNonProbe)
            XCTAssertTrue(tracker.currentSnapshot().audioSessionInterrupted)

            // Returning to foreground probes AudioSession; activation succeeds -> clears interruption & recovers!
            driver.nextSessionActive = true
            driver.nextBackendStarted = true
            driver.nextEngineRunning = true
            driver.nextPlayerPlaying = true
            controller.ensureAudioPlaybackActive(forReason: "foreground")
            controller.waitForPendingControlOperations()

            let snapRecovered = tracker.currentSnapshot()
            XCTAssertFalse(snapRecovered.audioSessionInterrupted)
            XCTAssertTrue(snapRecovered.audioSessionActive)
            XCTAssertTrue(snapRecovered.backendReady)
            XCTAssertTrue(snapRecovered.engineRunning)
            XCTAssertTrue(snapRecovered.playerPlaying)
            XCTAssertEqual(snapRecovered.muteReason, .none)
            XCTAssertNil(snapRecovered.lastErrorDescription)
            XCTAssertEqual(driver.lastRestartedBackend, expectedBackend)
        }
    }

    func testMissingInterruptionEndedStaysInterruptedWhenForegroundActivationFails() {
        for useAV in [true, false] {
            let (tracker, driver, controller, sessionGen) = makeController(useAVAudioEngine: useAV)

            controller.handleInterruptionBegan(forSessionGeneration: sessionGen)
            controller.waitForPendingControlOperations()

            let restartsBefore = driver.restartCallCount
            driver.nextSessionActive = false
            driver.nextSessionError = "Phone call still active (AVAudioSessionErrorCodeCannotInterruptOthers)"
            driver.nextBackendStarted = true
            driver.nextEngineRunning = true
            driver.nextPlayerPlaying = true

            controller.ensureAudioPlaybackActive(forReason: "foreground")
            controller.waitForPendingControlOperations()

            let snap = tracker.currentSnapshot()
            // Must NOT clear interrupted state or touch/start backend while OS refuses AudioSession activation.
            XCTAssertTrue(snap.audioSessionInterrupted)
            XCTAssertFalse(snap.audioSessionActive)
            XCTAssertFalse(snap.backendReady)
            XCTAssertFalse(snap.engineRunning)
            XCTAssertFalse(snap.playerPlaying)
            XCTAssertEqual(snap.muteReason, .interrupted)
            XCTAssertEqual(snap.lastErrorDescription, "Phone call still active (AVAudioSessionErrorCodeCannotInterruptOthers)")
            XCTAssertEqual(driver.restartCallCount, restartsBefore, "Backend must not be started when AudioSession activation fails")
        }
    }

    func testNormalInterruptionBeganAndEndedRecoversForBothBackends() {
        for useAV in [true, false] {
            let (tracker, driver, controller, sessionGen) = makeController(useAVAudioEngine: useAV)

            controller.handleInterruptionBegan(forSessionGeneration: sessionGen)
            controller.waitForPendingControlOperations()
            XCTAssertTrue(tracker.currentSnapshot().audioSessionInterrupted)
            XCTAssertFalse(tracker.currentSnapshot().backendReady)

            controller.handleInterruptionEnded(forSessionGeneration: sessionGen, shouldResume: true)
            controller.waitForPendingControlOperations()

            let snap = tracker.currentSnapshot()
            XCTAssertFalse(snap.audioSessionInterrupted)
            XCTAssertTrue(snap.audioSessionActive)
            XCTAssertTrue(snap.backendReady)
            XCTAssertTrue(snap.engineRunning)
            XCTAssertTrue(snap.playerPlaying)
            XCTAssertEqual(snap.muteReason, .none)
            XCTAssertGreaterThanOrEqual(driver.restartCallCount, 2)
        }
    }

    func testAudioSessionActivationFailureNeverProducesFakeReadyEvenIfEngineReportsRunning() {
        for useAV in [true, false] {
            // 1. Initialization path: AudioSession activation fails while engine would report running
            let tracker = VLAudioPlaybackStateTracker()
            tracker.configuredUseSystemAudioEngine = useAV
            let driver = MockAudioPlaybackSystemDriver()
            driver.nextSessionActive = false
            driver.nextSessionError = "Session activation refused at launch"
            driver.nextBackendStarted = true
            driver.nextEngineRunning = true
            driver.nextPlayerPlaying = true
            driver.currentEngineRunning = true
            driver.currentPlayerPlaying = true

            let controller = VLAudioPlaybackController(
                tracker: tracker,
                driver: driver,
                controlQueue: DispatchQueue(label: "test.audio.fakeReady.\(UUID().uuidString)")
            )
            let sessionGen = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)
            var sessionActive: ObjCBool = true
            var errDesc: NSString?
            let initOK = controller.initializeSessionOnControlQueue(
                withSampleRate: 48_000,
                channelCount: 2,
                sessionGeneration: sessionGen,
                outSessionActive: &sessionActive,
                outErrorDescription: &errDesc
            )
            XCTAssertFalse(initOK)
            XCTAssertFalse(sessionActive.boolValue)
            XCTAssertEqual(errDesc as String?, "Session activation refused at launch")
            XCTAssertEqual(driver.restartCallCount, 0)

            let snapInit = tracker.currentSnapshot()
            XCTAssertFalse(snapInit.audioSessionActive)
            XCTAssertFalse(snapInit.backendReady)
            XCTAssertEqual(snapInit.muteReason, .initFailed)
            XCTAssertEqual(snapInit.lastErrorDescription, "Session activation refused at launch")

            // 2. Direct tracker invariant: even if a caller passes started=true, engineRunning=true, playerPlaying=true
            // with audioSessionActive=false, tracker MUST NOT mark backendReady=true or clear lastErrorDescription.
            XCTAssertTrue(tracker.markBackendStartResult(
                true,
                audioSessionActive: false,
                engineRunning: true,
                playerPlaying: true,
                sessionGeneration: sessionGen,
                errorDescription: "Activation still failed"
            ))
            let snapTracker = tracker.currentSnapshot()
            XCTAssertFalse(snapTracker.audioSessionActive)
            XCTAssertFalse(snapTracker.backendReady)
            XCTAssertEqual(snapTracker.muteReason, .initFailed)
            XCTAssertEqual(snapTracker.lastErrorDescription, "Activation still failed")

            // 3. Recovery path: AudioSession activation still fails -> must keep backendReady=false & error preserved.
            controller.ensureAudioPlaybackActive(forReason: "foreground")
            controller.waitForPendingControlOperations()
            let snapRecFail = tracker.currentSnapshot()
            XCTAssertFalse(snapRecFail.audioSessionActive)
            XCTAssertFalse(snapRecFail.backendReady)
            XCTAssertEqual(snapRecFail.lastErrorDescription, "Session activation refused at launch")
        }
    }

    func testInterruptionDuringInFlightRecoveryAbortsAndPreservesInterruptedState() {
        for useAV in [true, false] {
            let (tracker, driver, controller, sessionGen) = makeController(useAVAudioEngine: useAV)

            // Phase A: Interruption occurs right as AudioSession activation is running
            driver.currentEngineRunning = false
            driver.currentPlayerPlaying = false
            driver.onConfigureAndActivate = { _ in
                _ = tracker.markInterruptionBegan(forSessionGeneration: sessionGen)
            }

            let restartsBefore = driver.restartCallCount
            controller.ensureAudioPlaybackActive(forReason: "foreground")
            controller.waitForPendingControlOperations()

            let snapA = tracker.currentSnapshot()
            XCTAssertTrue(snapA.audioSessionInterrupted)
            XCTAssertFalse(snapA.backendReady)
            XCTAssertEqual(snapA.muteReason, .interrupted)
            XCTAssertEqual(driver.restartCallCount, restartsBefore, "Must not start backend after concurrent interruption")

            // Phase B: Interruption occurs during backend restart/rebuild itself
            driver.onConfigureAndActivate = nil
            driver.onRestartOrRebuild = { _, _, _ in
                _ = tracker.markInterruptionBegan(forSessionGeneration: sessionGen)
            }
            let stopsBefore = driver.stopForInterruptionCallCount
            controller.ensureAudioPlaybackActive(forReason: "foreground")
            controller.waitForPendingControlOperations()

            let snapB = tracker.currentSnapshot()
            XCTAssertTrue(snapB.audioSessionInterrupted)
            XCTAssertFalse(snapB.backendReady)
            XCTAssertFalse(snapB.engineRunning)
            XCTAssertFalse(snapB.playerPlaying)
            XCTAssertEqual(snapB.muteReason, .interrupted)
            XCTAssertGreaterThan(driver.stopForInterruptionCallCount, stopsBefore, "Newly started backend must be stopped if interrupted mid-restart")
        }
    }

    func testRepeatedForegroundBackgroundTransitionsStayConsistentWithoutDuplicateRebuilds() {
        let (tracker, driver, controller, sessionGen) = makeController(useAVAudioEngine: true)
        let initialRestarts = driver.restartCallCount

        // Rapid repeated foreground checks while healthy must be no-ops (no unnecessary rebuilds)
        for _ in 0..<5 {
            controller.ensureAudioPlaybackActive(forReason: "foreground")
        }
        controller.waitForPendingControlOperations()
        XCTAssertEqual(driver.restartCallCount, initialRestarts)
        XCTAssertTrue(tracker.currentSnapshot().backendReady)

        // Rapid background/interruption -> foreground cycles
        for _ in 0..<4 {
            controller.handleInterruptionBegan(forSessionGeneration: sessionGen)
            controller.ensureAudioPlaybackActive(forReason: "foreground")
            controller.ensureAudioPlaybackActive(forReason: "pip_restore")
        }
        controller.waitForPendingControlOperations()

        let finalSnap = tracker.currentSnapshot()
        XCTAssertFalse(finalSnap.audioSessionInterrupted)
        XCTAssertTrue(finalSnap.audioSessionActive)
        XCTAssertTrue(finalSnap.backendReady)
        XCTAssertTrue(finalSnap.engineRunning)
        XCTAssertTrue(finalSnap.playerPlaying)
        XCTAssertEqual(finalSnap.muteReason, .none)
    }

    func testStaleSessionRecoveryCallbackFinishingAfterNewSessionStartDoesNotMutateNewSession() {
        let tracker = VLAudioPlaybackStateTracker()
        tracker.configuredUseSystemAudioEngine = true
        let driver = MockAudioPlaybackSystemDriver()
        let controlQueue = DispatchQueue(label: "test.audio.staleSession.\(UUID().uuidString)")
        let controller = VLAudioPlaybackController(tracker: tracker, driver: driver, controlQueue: controlQueue)

        // Session 1 starts and enters recovery
        let gen1 = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)
        XCTAssertTrue(controller.initializeSessionOnControlQueue(
            withSampleRate: 48_000, channelCount: 2, sessionGeneration: gen1, outSessionActive: nil, outErrorDescription: nil
        ))

        let session1RecoveryStarted = expectation(description: "Session 1 recovery entered driver")
        let allowSession1RecoveryFinish = DispatchSemaphore(value: 0)
        var intercepted = false
        driver.onConfigureAndActivate = { _ in
            guard !intercepted else { return }
            intercepted = true
            session1RecoveryStarted.fulfill()
            allowSession1RecoveryFinish.wait()
        }

        // Trigger async recovery for session 1
        driver.nextSessionActive = false
        driver.nextSessionError = "Old session activation failed"
        controller.requestRecovery(
            forReason: "foreground",
            sessionGeneration: gen1,
            forceRebuild: true,
            reconfigureAudioSession: true,
            forceBypassBackoff: true,
            allowInterruptionProbe: true
        )
        wait(for: [session1RecoveryStarted], timeout: 2.0)

        // While session 1 recovery is blocked, session 1 ends and session 2 starts cleanly
        _ = tracker.endSession()
        let gen2 = tracker.beginSession(withSampleRate: 48_000, channelCount: 2)
        XCTAssertGreaterThan(gen2, gen1)
        XCTAssertTrue(tracker.markBackendStartResult(
            true,
            audioSessionActive: true,
            engineRunning: true,
            playerPlaying: true,
            sessionGeneration: gen2,
            errorDescription: nil
        ))

        // Unblock stale session 1 recovery
        allowSession1RecoveryFinish.signal()
        controller.waitForPendingControlOperations()

        // Session 2 MUST remain completely unaffected!
        let snap2 = tracker.currentSnapshot()
        XCTAssertEqual(snap2.sessionGeneration, gen2)
        XCTAssertTrue(snap2.sessionActive)
        XCTAssertTrue(snap2.audioSessionActive)
        XCTAssertTrue(snap2.backendReady)
        XCTAssertTrue(snap2.engineRunning)
        XCTAssertTrue(snap2.playerPlaying)
        XCTAssertEqual(snap2.muteReason, .none)
        XCTAssertNil(snap2.lastErrorDescription)
    }

    func testNormalBackpressureCooldownDoesNotBlockRealFaultRecoveryViaController() {
        let (tracker, driver, controller, sessionGen) = makeController(useAVAudioEngine: true)
        tracker.audioBufferLimitMs = 80
        tracker.backpressureCooldownSeconds = 20.0
        tracker.stallThresholdSeconds = 0.5

        var pbGen: UInt64 = 0
        var sGen: UInt64 = 0
        var reason: VLAudioMuteReason = .none

        // Fill queue and enter normal backpressure cooldown (20s)
        for i in 0..<17 {
            _ = tracker.evaluateAVAudioEngineSubmit(
                withFrames: 240,
                engineRunning: true,
                playerPlaying: true,
                inBackground: false,
                now: 10.0 + Double(i) * 0.005,
                outPlaybackGeneration: &pbGen,
                outSessionGeneration: &sGen,
                outMuteReason: &reason
            )
        }
        XCTAssertEqual(reason, .backpressure)

        // Simulate real engine failure right inside the 20s normal backpressure cooldown
        driver.currentEngineRunning = false
        driver.currentPlayerPlaying = false
        let action = tracker.evaluateAVAudioEngineSubmit(
            withFrames: 240,
            engineRunning: false,
            playerPlaying: false,
            inBackground: false,
            now: 10.5,
            outPlaybackGeneration: &pbGen,
            outSessionGeneration: &sGen,
            outMuteReason: &reason
        )
        XCTAssertEqual(action, .dropAndRecoverEngine)

        let restartsBefore = driver.restartCallCount
        controller.requestRecovery(
            forReason: "engine_stopped",
            sessionGeneration: sessionGen,
            forceRebuild: false,
            reconfigureAudioSession: true,
            forceBypassBackoff: false,
            allowInterruptionProbe: false
        )
        controller.waitForPendingControlOperations()

        let snap = tracker.currentSnapshot()
        XCTAssertTrue(snap.backendReady)
        XCTAssertTrue(snap.audioSessionActive)
        XCTAssertEqual(snap.muteReason, .none)
        XCTAssertGreaterThan(driver.restartCallCount, restartsBefore)
    }
}
