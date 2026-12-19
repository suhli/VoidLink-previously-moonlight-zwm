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
}
