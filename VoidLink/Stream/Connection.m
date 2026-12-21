//
 // Connection.m
 // Moonlight
//
 // Created by Diego Waxemberg on 1/19/14.
 // Copyright (c) 2015 Moonlight Stream. All rights reserved.
//
 // Modified by True砖家 since 2025.9
 // Copyright © 2025 True砖家 on Bilibili. All rights reserved.
//
//  Modified in unofficial fork (suhli/VoidLink-previously-moonlight-zwm) on 2026-12-14:
//  remove EasyTier transport mapping, diagnostics, and lifecycle hooks. Licensed under GPL-3.0 (see LICENSE.txt).
//

#import "Connection.h"
#import "Plot.h"
#import "Utils.h"
#import "AppDelegate.h"
#import "TemporaryHost.h"
#import "TemporaryApp.h"
#import "VoidLink-Swift.h"

#import <VideoToolbox/VideoToolbox.h>

#define SDL_MAIN_HANDLED
#import <SDL.h>

#include "Limelight.h"
#include "opus_multistream.h"
#include <stdatomic.h>
#include <os/lock.h>
#include <math.h>

static NSLock* initLock;
#if !TARGET_OS_TV
static FoundationClipboardSession *activeClipboardSession;

static void ClClipboardData(const unsigned char *data, int length) {
    @autoreleasepool {
        [activeClipboardSession receiveData:[NSData dataWithBytes:data length:(NSUInteger)length]];
    }
}
#endif
static OpusMSDecoder* opusDecoder;
static id<ConnectionCallbacks> _callbacks;
static int lastFrameNumber;
static int activeVideoFormat;
static video_stats_t currentVideoStats;
static video_stats_t lastVideoStats;
static NSLock* videoStatsLock;
static uint64_t lastRenderedInterpolatedFrameCount;

static SDL_AudioDeviceID audioDevice;
static BOOL sdlAudioSubsystemInitialized;
static OPUS_MULTISTREAM_CONFIGURATION audioConfig;
static void* audioBuffer;
static _Atomic float volume = 1.0f;
static int audioFrameSize;

static AVAudioEngine *audioEngine;
static AVAudioPlayerNode *audioPlayerNode;
static AVAudioFormat *audioFormat;
static os_unfair_lock audioResourcesLock = OS_UNFAIR_LOCK_INIT;
static dispatch_queue_t audioControlQueue;
static void *kAudioControlQueueSpecificKey = &kAudioControlQueueSpecificKey;

static atomic_bool muteInBackground = false;
static bool fullColorRange;
static bool useDualSenseAuthoredPCM = false;

static VideoDecoderRenderer* renderer;

static BandwidthTracker *bwTracker;

static void EnsureAudioControlQueue(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
        audioControlQueue = dispatch_queue_create("com.voidlink.audio.playback.control", attr);
        dispatch_queue_set_specific(audioControlQueue, kAudioControlQueueSpecificKey, kAudioControlQueueSpecificKey, NULL);
    });
}

static void RunOnAudioControlQueueSync(dispatch_block_t block) {
    EnsureAudioControlQueue();
    if (dispatch_get_specific(kAudioControlQueueSpecificKey) == kAudioControlQueueSpecificKey) {
        block();
    } else {
        dispatch_sync(audioControlQueue, block);
    }
}

static void RunOnAudioControlQueueAsync(dispatch_block_t block) {
    EnsureAudioControlQueue();
    dispatch_async(audioControlQueue, block);
}

static NSString *FormatAudioRouteOutputs(AVAudioSession *session) {
    NSArray<AVAudioSessionPortDescription *> *outputs = session.currentRoute.outputs;
    if (outputs.count == 0) {
        return @"none";
    }
    NSMutableArray<NSString *> *types = [NSMutableArray arrayWithCapacity:outputs.count];
    for (AVAudioSessionPortDescription *port in outputs) {
        if (port.portType.length > 0) {
            [types addObject:port.portType];
        }
    }
    return types.count > 0 ? [types componentsJoinedByString:@","] : @"unknown";
}

@implementation VLAudioPlaybackSnapshot
@end

@implementation VLAudioPlaybackStateTracker {
    os_unfair_lock _lock;
    uint64_t _sessionGeneration;
    uint64_t _playbackGeneration;
    uint64_t _interruptionGeneration;
    VLAudioPlaybackBackend _activeBackend;
    BOOL _configuredUseSystemAudioEngine;
    BOOL _sessionActive;
    BOOL _backendReady;
    BOOL _engineRunning;
    BOOL _playerPlaying;
    BOOL _audioSessionActive;
    BOOL _audioSessionStateRecorded;
    BOOL _audioSessionInterrupted;
    BOOL _backpressureActive;
    int _sampleRate;
    int _channelCount;
    int _audioBufferLimitMs;
    double _backpressureCooldownSeconds;
    double _stallThresholdSeconds;
    double _faultRecoveryMinIntervalSeconds;

    int64_t _queuedFrames;
    CFTimeInterval _firstUnconsumedSubmitTime;
    CFTimeInterval _lastRenderCompletionTime;
    CFTimeInterval _backpressureStartTime;
    double _accumulatedBackpressureSeconds;
    BOOL _hasTriggeredNormalBackpressure;
    CFTimeInterval _lastNormalBackpressureTime;

    CFTimeInterval _lastFaultRecoveryTime;
    BOOL _faultRecoveryInFlight;
    uint32_t _consecutiveFaultRecoveries;
    uint32_t _recoveryAttempts;
    uint32_t _recoverySuccesses;
    uint32_t _recoveryFailures;
    NSString *_lastRecoveryReason;

    uint32_t _sdlLastObservedQueuedBytes;
    CFTimeInterval _sdlQueueStallStartTime;

    uint64_t _packetsReceived;
    uint64_t _opusDecodeSucceeded;
    uint64_t _opusDecodeFailed;
    uint64_t _renderedBuffers;
    uint64_t _renderedFrames;
    uint64_t _droppedBuffersTotal;
    uint64_t _droppedByBackpressure;
    uint64_t _droppedByInactiveBackend;
    uint64_t _droppedByPendingLimit;
    uint64_t _droppedByMutedBackground;
    float _pcmPeakWindow;
    VLAudioMuteReason _muteReason;
    VLAudioMuteReason _lastLoggedMuteReason;
    CFTimeInterval _lastTelemetryEmitTime;

    NSString *_audioSessionCategory;
    NSString *_audioSessionMode;
    NSString *_audioSessionOutputRoutes;
    NSString *_lastErrorDescription;
}

+ (instancetype)sharedTracker {
    static VLAudioPlaybackStateTracker *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[VLAudioPlaybackStateTracker alloc] init];
    });
    return instance;
}

+ (NSString *)backendName:(VLAudioPlaybackBackend)backend {
    switch (backend) {
        case VLAudioPlaybackBackendAVAudioEngine: return @"av_audio_engine";
        case VLAudioPlaybackBackendSDL: return @"sdl";
        case VLAudioPlaybackBackendNone:
        default: return @"none";
    }
}

+ (NSString *)muteReasonName:(VLAudioMuteReason)reason {
    switch (reason) {
        case VLAudioMuteReasonNone: return @"none";
        case VLAudioMuteReasonBackgroundMuted: return @"background_muted";
        case VLAudioMuteReasonInterrupted: return @"interrupted";
        case VLAudioMuteReasonInitFailed: return @"init_failed";
        case VLAudioMuteReasonEngineStopped: return @"engine_stopped";
        case VLAudioMuteReasonBackpressure: return @"backpressure";
        case VLAudioMuteReasonBufferStall: return @"buffer_stall";
        case VLAudioMuteReasonSDLNotPlaying: return @"sdl_not_playing";
        case VLAudioMuteReasonBackendUnready: return @"backend_unready";
    }
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _audioBufferLimitMs = 80;
        _backpressureCooldownSeconds = 20.0;
        _stallThresholdSeconds = 0.6;
        _faultRecoveryMinIntervalSeconds = 1.0;
        _lastRecoveryReason = @"none";
        _audioSessionCategory = @"unknown";
        _audioSessionMode = @"unknown";
        _audioSessionOutputRoutes = @"unknown";
    }
    return self;
}

- (BOOL)configuredUseSystemAudioEngine {
    os_unfair_lock_lock(&_lock);
    BOOL value = _configuredUseSystemAudioEngine;
    os_unfair_lock_unlock(&_lock);
    return value;
}

- (void)setConfiguredUseSystemAudioEngine:(BOOL)configuredUseSystemAudioEngine {
    VLAudioPlaybackBackend active = VLAudioPlaybackBackendNone;
    uint64_t sessionGen = 0;
    BOOL midstreamDeferred = NO;
    os_unfair_lock_lock(&_lock);
    _configuredUseSystemAudioEngine = configuredUseSystemAudioEngine;
    if (_sessionActive) {
        active = _activeBackend;
        sessionGen = _sessionGeneration;
        VLAudioPlaybackBackend requested = configuredUseSystemAudioEngine ? VLAudioPlaybackBackendAVAudioEngine : VLAudioPlaybackBackendSDL;
        midstreamDeferred = (active != VLAudioPlaybackBackendNone && active != requested);
    }
    os_unfair_lock_unlock(&_lock);

    if (midstreamDeferred) {
        VLLog(LOG_I, "media.audio.playback", @"audio.backend.midstream_change_deferred",
              @"Deferred audio backend change while session is active: session=%llu active=%@ requested=%@",
              (unsigned long long)sessionGen,
              [VLAudioPlaybackStateTracker backendName:active],
              configuredUseSystemAudioEngine ? @"av_audio_engine" : @"sdl");
    }
}

- (int)audioBufferLimitMs {
    os_unfair_lock_lock(&_lock);
    int val = _audioBufferLimitMs;
    os_unfair_lock_unlock(&_lock);
    return val;
}

- (void)setAudioBufferLimitMs:(int)audioBufferLimitMs {
    int clamped = MIN(300, MAX(35, audioBufferLimitMs));
    os_unfair_lock_lock(&_lock);
    _audioBufferLimitMs = clamped;
    os_unfair_lock_unlock(&_lock);
}

- (double)backpressureCooldownSeconds {
    os_unfair_lock_lock(&_lock);
    double val = _backpressureCooldownSeconds;
    os_unfair_lock_unlock(&_lock);
    return val;
}

- (void)setBackpressureCooldownSeconds:(double)backpressureCooldownSeconds {
    os_unfair_lock_lock(&_lock);
    _backpressureCooldownSeconds = MAX(0.0, backpressureCooldownSeconds);
    os_unfair_lock_unlock(&_lock);
}

- (double)stallThresholdSeconds {
    os_unfair_lock_lock(&_lock);
    double val = _stallThresholdSeconds;
    os_unfair_lock_unlock(&_lock);
    return val;
}

- (void)setStallThresholdSeconds:(double)stallThresholdSeconds {
    os_unfair_lock_lock(&_lock);
    _stallThresholdSeconds = MAX(0.1, stallThresholdSeconds);
    os_unfair_lock_unlock(&_lock);
}

- (double)faultRecoveryMinIntervalSeconds {
    os_unfair_lock_lock(&_lock);
    double val = _faultRecoveryMinIntervalSeconds;
    os_unfair_lock_unlock(&_lock);
    return val;
}

- (void)setFaultRecoveryMinIntervalSeconds:(double)faultRecoveryMinIntervalSeconds {
    os_unfair_lock_lock(&_lock);
    _faultRecoveryMinIntervalSeconds = MAX(0.0, faultRecoveryMinIntervalSeconds);
    os_unfair_lock_unlock(&_lock);
}

- (uint64_t)beginSessionWithSampleRate:(int)sampleRate channelCount:(int)channelCount {
    os_unfair_lock_lock(&_lock);
    _sessionGeneration++;
    _playbackGeneration++;
    _interruptionGeneration = 0;
    _sessionActive = YES;
    _activeBackend = _configuredUseSystemAudioEngine ? VLAudioPlaybackBackendAVAudioEngine : VLAudioPlaybackBackendSDL;
    _backendReady = NO;
    _engineRunning = NO;
    _playerPlaying = NO;
    _audioSessionActive = NO;
    _audioSessionStateRecorded = NO;
    _audioSessionInterrupted = NO;
    _backpressureActive = NO;
    _sampleRate = sampleRate;
    _channelCount = channelCount;
    _queuedFrames = 0;
    _firstUnconsumedSubmitTime = 0;
    _lastRenderCompletionTime = 0;
    _backpressureStartTime = 0;
    _accumulatedBackpressureSeconds = 0;
    _hasTriggeredNormalBackpressure = NO;
    _lastNormalBackpressureTime = 0;
    _lastFaultRecoveryTime = 0;
    _faultRecoveryInFlight = NO;
    _consecutiveFaultRecoveries = 0;
    _recoveryAttempts = 0;
    _recoverySuccesses = 0;
    _recoveryFailures = 0;
    _lastRecoveryReason = @"none";
    _sdlLastObservedQueuedBytes = 0;
    _sdlQueueStallStartTime = 0;
    _packetsReceived = 0;
    _opusDecodeSucceeded = 0;
    _opusDecodeFailed = 0;
    _renderedBuffers = 0;
    _renderedFrames = 0;
    _droppedBuffersTotal = 0;
    _droppedByBackpressure = 0;
    _droppedByInactiveBackend = 0;
    _droppedByPendingLimit = 0;
    _droppedByMutedBackground = 0;
    _pcmPeakWindow = 0;
    _muteReason = VLAudioMuteReasonBackendUnready;
    _lastLoggedMuteReason = VLAudioMuteReasonNone;
    _lastTelemetryEmitTime = 0;
    _lastErrorDescription = nil;
    uint64_t sessionGen = _sessionGeneration;
    os_unfair_lock_unlock(&_lock);
    return sessionGen;
}

- (VLAudioPlaybackSnapshot *)snapshotLockedAt:(CFTimeInterval)now resetPeakWindow:(BOOL)resetPeak {
    VLAudioPlaybackSnapshot *snap = [[VLAudioPlaybackSnapshot alloc] init];
    snap.sessionGeneration = _sessionGeneration;
    snap.playbackGeneration = _playbackGeneration;
    snap.interruptionGeneration = _interruptionGeneration;
    snap.activeBackend = _activeBackend;
    snap.configuredUseSystemAudioEngine = _configuredUseSystemAudioEngine;
    snap.sessionActive = _sessionActive;
    snap.backendReady = _backendReady;
    snap.engineRunning = _engineRunning;
    snap.playerPlaying = _playerPlaying;
    snap.audioSessionActive = _audioSessionActive;
    snap.audioSessionInterrupted = _audioSessionInterrupted;
    snap.backpressureActive = _backpressureActive;
    snap.sampleRate = _sampleRate;
    snap.channelCount = _channelCount;
    snap.queuedFrames = _queuedFrames;
    snap.queuedMs = _sampleRate > 0 ? (1000.0 * (double)_queuedFrames / (double)_sampleRate) : 0.0;
    snap.packetsReceived = _packetsReceived;
    snap.opusDecodeSucceeded = _opusDecodeSucceeded;
    snap.opusDecodeFailed = _opusDecodeFailed;
    snap.renderedBuffers = _renderedBuffers;
    snap.renderedFrames = _renderedFrames;
    snap.droppedBuffersTotal = _droppedBuffersTotal;
    snap.droppedByBackpressure = _droppedByBackpressure;
    snap.droppedByInactiveBackend = _droppedByInactiveBackend;
    snap.droppedByPendingLimit = _droppedByPendingLimit;
    snap.droppedByMutedBackground = _droppedByMutedBackground;
    snap.pcmPeak = _pcmPeakWindow;
    double bpSeconds = _accumulatedBackpressureSeconds;
    if (_backpressureActive && _backpressureStartTime > 0 && now > _backpressureStartTime) {
        bpSeconds += (now - _backpressureStartTime);
    }
    snap.backpressureDurationMs = bpSeconds * 1000.0;
    snap.muteReason = _muteReason;
    snap.recoveryAttempts = _recoveryAttempts;
    snap.recoverySuccesses = _recoverySuccesses;
    snap.recoveryFailures = _recoveryFailures;
    snap.lastRecoveryReason = _lastRecoveryReason ?: @"none";
    snap.audioSessionCategory = _audioSessionCategory ?: @"unknown";
    snap.audioSessionMode = _audioSessionMode ?: @"unknown";
    snap.audioSessionOutputRoutes = _audioSessionOutputRoutes ?: @"unknown";
    snap.lastErrorDescription = _lastErrorDescription;
    if (resetPeak) {
        _pcmPeakWindow = 0.0f;
    }
    return snap;
}

- (VLAudioPlaybackSnapshot *)endSession {
    CFTimeInterval now = CACurrentMediaTime();
    os_unfair_lock_lock(&_lock);
    VLAudioPlaybackSnapshot *finalSnap = [self snapshotLockedAt:now resetPeakWindow:YES];
    _sessionGeneration++;
    _playbackGeneration++;
    _interruptionGeneration++;
    _sessionActive = NO;
    _activeBackend = VLAudioPlaybackBackendNone;
    _backendReady = NO;
    _engineRunning = NO;
    _playerPlaying = NO;
    _audioSessionActive = NO;
    _audioSessionStateRecorded = NO;
    _audioSessionInterrupted = NO;
    _backpressureActive = NO;
    _queuedFrames = 0;
    _firstUnconsumedSubmitTime = 0;
    _backpressureStartTime = 0;
    _faultRecoveryInFlight = NO;
    _sdlLastObservedQueuedBytes = 0;
    _sdlQueueStallStartTime = 0;
    os_unfair_lock_unlock(&_lock);
    return finalSnap;
}

- (uint64_t)advancePlaybackGeneration {
    os_unfair_lock_lock(&_lock);
    _playbackGeneration++;
    _queuedFrames = 0;
    _firstUnconsumedSubmitTime = 0;
    if (_backpressureActive && _backpressureStartTime > 0) {
        CFTimeInterval now = CACurrentMediaTime();
        if (now > _backpressureStartTime) {
            _accumulatedBackpressureSeconds += (now - _backpressureStartTime);
        }
    }
    _backpressureActive = NO;
    _backpressureStartTime = 0;
    uint64_t gen = _playbackGeneration;
    os_unfair_lock_unlock(&_lock);
    return gen;
}

- (void)resetNormalBackpressureCooldown {
    os_unfair_lock_lock(&_lock);
    _hasTriggeredNormalBackpressure = NO;
    _lastNormalBackpressureTime = 0;
    os_unfair_lock_unlock(&_lock);
}

- (void)recordAudioSessionStateWithActive:(BOOL)active
                                 category:(NSString *)category
                                     mode:(NSString *)mode
                             outputRoutes:(NSString *)outputRoutes
                         errorDescription:(nullable NSString *)errorDescription {
    os_unfair_lock_lock(&_lock);
    _audioSessionStateRecorded = YES;
    _audioSessionActive = active;
    if (!active) {
        _backendReady = NO;
    }
    _audioSessionCategory = [category copy] ?: @"unknown";
    _audioSessionMode = [mode copy] ?: @"unknown";
    _audioSessionOutputRoutes = [outputRoutes copy] ?: @"unknown";
    if (errorDescription != nil) {
        _lastErrorDescription = [errorDescription copy];
    }
    os_unfair_lock_unlock(&_lock);
}

- (BOOL)markBackendStartResult:(BOOL)started
                 engineRunning:(BOOL)engineRunning
                 playerPlaying:(BOOL)playerPlaying
             sessionGeneration:(uint64_t)sessionGen
              errorDescription:(nullable NSString *)errorDescription {
    os_unfair_lock_lock(&_lock);
    BOOL effectiveSessionActive = started && (!_audioSessionStateRecorded || _audioSessionActive);
    os_unfair_lock_unlock(&_lock);
    return [self markBackendStartResult:started
                     audioSessionActive:effectiveSessionActive
                          engineRunning:engineRunning
                          playerPlaying:playerPlaying
                      sessionGeneration:sessionGen
                       errorDescription:errorDescription];
}

- (BOOL)markBackendStartResult:(BOOL)started
            audioSessionActive:(BOOL)audioSessionActive
                 engineRunning:(BOOL)engineRunning
                 playerPlaying:(BOOL)playerPlaying
             sessionGeneration:(uint64_t)sessionGen
              errorDescription:(nullable NSString *)errorDescription {
    os_unfair_lock_lock(&_lock);
    if (!_sessionActive || sessionGen != _sessionGeneration) {
        os_unfair_lock_unlock(&_lock);
        return NO;
    }
    _audioSessionStateRecorded = YES;
    _audioSessionActive = audioSessionActive;
    BOOL ready = started && audioSessionActive && engineRunning && playerPlaying && !_audioSessionInterrupted;
    _backendReady = ready;
    _engineRunning = engineRunning;
    _playerPlaying = playerPlaying;
    if (ready) {
        _muteReason = VLAudioMuteReasonNone;
        _lastErrorDescription = nil;
    } else {
        _muteReason = _audioSessionInterrupted ? VLAudioMuteReasonInterrupted : VLAudioMuteReasonInitFailed;
        if (errorDescription != nil) {
            _lastErrorDescription = [errorDescription copy];
        } else if (!audioSessionActive && _lastErrorDescription == nil) {
            _lastErrorDescription = @"AVAudioSession is not active";
        }
    }
    os_unfair_lock_unlock(&_lock);
    return YES;
}

- (BOOL)markInterruptionBeganForSessionGeneration:(uint64_t)sessionGen {
    os_unfair_lock_lock(&_lock);
    if (!_sessionActive || sessionGen != _sessionGeneration) {
        os_unfair_lock_unlock(&_lock);
        return NO;
    }
    _interruptionGeneration++;
    _audioSessionInterrupted = YES;
    _audioSessionStateRecorded = YES;
    _audioSessionActive = NO;
    _backendReady = NO;
    _engineRunning = NO;
    _playerPlaying = NO;
    _playbackGeneration++;
    _queuedFrames = 0;
    _firstUnconsumedSubmitTime = 0;
    _backpressureActive = NO;
    _backpressureStartTime = 0;
    _muteReason = VLAudioMuteReasonInterrupted;
    os_unfair_lock_unlock(&_lock);
    return YES;
}

- (BOOL)markInterruptionEndedForSessionGeneration:(uint64_t)sessionGen {
    os_unfair_lock_lock(&_lock);
    if (!_sessionActive || sessionGen != _sessionGeneration) {
        os_unfair_lock_unlock(&_lock);
        return NO;
    }
    _interruptionGeneration++;
    _audioSessionInterrupted = NO;
    if (_backendReady && _audioSessionActive && _engineRunning && _playerPlaying) {
        _muteReason = VLAudioMuteReasonNone;
    }
    os_unfair_lock_unlock(&_lock);
    return YES;
}

- (VLAudioSubmitAction)evaluateAVAudioEngineSubmitWithFrames:(AVAudioFrameCount)frameCount
                                               engineRunning:(BOOL)engineRunning
                                               playerPlaying:(BOOL)playerPlaying
                                                inBackground:(BOOL)inBackground
                                                         now:(CFTimeInterval)now
                                       outPlaybackGeneration:(uint64_t *)outPlaybackGen
                                        outSessionGeneration:(uint64_t *)outSessionGen
                                               outMuteReason:(VLAudioMuteReason *)outMuteReason {
    os_unfair_lock_lock(&_lock);
    if (outSessionGen) *outSessionGen = _sessionGeneration;
    if (outPlaybackGen) *outPlaybackGen = _playbackGeneration;

    if (!_sessionActive || _activeBackend != VLAudioPlaybackBackendAVAudioEngine) {
        _droppedBuffersTotal++;
        _droppedByInactiveBackend++;
        _muteReason = VLAudioMuteReasonBackendUnready;
        if (outMuteReason) *outMuteReason = _muteReason;
        os_unfair_lock_unlock(&_lock);
        return VLAudioSubmitActionDropInactive;
    }

    if (_audioSessionInterrupted) {
        _droppedBuffersTotal++;
        _droppedByInactiveBackend++;
        _muteReason = VLAudioMuteReasonInterrupted;
        if (outMuteReason) *outMuteReason = _muteReason;
        os_unfair_lock_unlock(&_lock);
        return VLAudioSubmitActionDropInactive;
    }

    _engineRunning = engineRunning;
    _playerPlaying = playerPlaying;

    // Never enqueue buffers into a stopped or unready playback engine (which would
    // inflate playbackQueuedFrames permanently with no completion callbacks).
    if (!_backendReady || !_audioSessionActive || !engineRunning || !playerPlaying) {
        _droppedBuffersTotal++;
        _droppedByInactiveBackend++;
        _muteReason = (!_backendReady || !_audioSessionActive) ? VLAudioMuteReasonInitFailed : VLAudioMuteReasonEngineStopped;
        if (outMuteReason) *outMuteReason = _muteReason;
        os_unfair_lock_unlock(&_lock);
        return VLAudioSubmitActionDropAndRecoverEngine;
    }

    double foregroundLimitSeconds = (double)_audioBufferLimitMs / 1000.0;
    double sampleRate = _sampleRate > 0 ? (double)_sampleRate : 48000.0;
    int64_t triggerLimit = MAX((int64_t)frameCount, (int64_t)(sampleRate * (inBackground ? 100.0 : foregroundLimitSeconds)));
    int64_t resumeLimit = MIN(triggerLimit, MAX((int64_t)frameCount, (int64_t)(sampleRate * 0.025)));
    int64_t limit = _backpressureActive ? resumeLimit : triggerLimit;

    // Consumer-stall detection: if frames have been queued with zero completion progress
    // past the stall threshold and the queue is full, treat as a real playback engine stall
    // rather than ordinary backpressure (independent of the normal backpressure cooldown).
    if (_queuedFrames > 0 && _queuedFrames + (int64_t)frameCount > triggerLimit) {
        CFTimeInterval lastProgress = MAX(_firstUnconsumedSubmitTime, _lastRenderCompletionTime);
        double stallThreshold = inBackground ? MAX(2.0, _stallThresholdSeconds) : _stallThresholdSeconds;
        if (lastProgress > 0 && (now - lastProgress) >= stallThreshold) {
            _droppedBuffersTotal++;
            _droppedByBackpressure++;
            _muteReason = VLAudioMuteReasonBufferStall;
            if (outMuteReason) *outMuteReason = _muteReason;
            os_unfair_lock_unlock(&_lock);
            return VLAudioSubmitActionDropAndRecoverStall;
        }
    }

    if (_queuedFrames + (int64_t)frameCount > limit) {
        BOOL canEnterBackpressure = _backpressureActive ||
            !_hasTriggeredNormalBackpressure ||
            (now - _lastNormalBackpressureTime > _backpressureCooldownSeconds);
        if (canEnterBackpressure) {
            if (!_backpressureActive) {
                _backpressureActive = YES;
                _backpressureStartTime = now;
                _hasTriggeredNormalBackpressure = YES;
                _lastNormalBackpressureTime = now;
            }
            _droppedBuffersTotal++;
            _droppedByBackpressure++;
            _muteReason = VLAudioMuteReasonBackpressure;
            if (outMuteReason) *outMuteReason = _muteReason;
            os_unfair_lock_unlock(&_lock);
            return VLAudioSubmitActionDropBackpressure;
        }
    }

    if (_backpressureActive) {
        if (_backpressureStartTime > 0 && now > _backpressureStartTime) {
            _accumulatedBackpressureSeconds += (now - _backpressureStartTime);
        }
        _backpressureActive = NO;
        _backpressureStartTime = 0;
    }

    if (_queuedFrames == 0) {
        _firstUnconsumedSubmitTime = now;
    }
    _queuedFrames += (int64_t)frameCount;
    _muteReason = VLAudioMuteReasonNone;
    if (outPlaybackGen) *outPlaybackGen = _playbackGeneration;
    if (outSessionGen) *outSessionGen = _sessionGeneration;
    if (outMuteReason) *outMuteReason = VLAudioMuteReasonNone;
    os_unfair_lock_unlock(&_lock);
    return VLAudioSubmitActionSchedule;
}

- (BOOL)recordBufferRenderedWithFrames:(AVAudioFrameCount)frameCount
                     sessionGeneration:(uint64_t)sessionGen
                    playbackGeneration:(uint64_t)playbackGen
                                   now:(CFTimeInterval)now {
    os_unfair_lock_lock(&_lock);
    if (!_sessionActive || sessionGen != _sessionGeneration || playbackGen != _playbackGeneration) {
        os_unfair_lock_unlock(&_lock);
        return NO;
    }
    _queuedFrames = MAX(0, _queuedFrames - (int64_t)frameCount);
    _renderedBuffers++;
    _renderedFrames += (uint64_t)frameCount;
    _lastRenderCompletionTime = now;
    _consecutiveFaultRecoveries = 0;
    if (_queuedFrames == 0) {
        _firstUnconsumedSubmitTime = 0;
    }
    os_unfair_lock_unlock(&_lock);
    return YES;
}

- (BOOL)tryBeginFaultRecoveryForReason:(NSString *)reason
                     sessionGeneration:(uint64_t)sessionGen
                                   now:(CFTimeInterval)now
                                 force:(BOOL)force {
    os_unfair_lock_lock(&_lock);
    if (!_sessionActive || sessionGen != _sessionGeneration || _faultRecoveryInFlight) {
        os_unfair_lock_unlock(&_lock);
        return NO;
    }
    if (!force && _lastFaultRecoveryTime > 0) {
        double shift = (double)MIN(_consecutiveFaultRecoveries, 3u);
        double backoff = MIN(8.0, _faultRecoveryMinIntervalSeconds * pow(2.0, shift));
        if ((now - _lastFaultRecoveryTime) < backoff) {
            os_unfair_lock_unlock(&_lock);
            return NO;
        }
    }
    _faultRecoveryInFlight = YES;
    _lastFaultRecoveryTime = now;
    _consecutiveFaultRecoveries++;
    _recoveryAttempts++;
    _lastRecoveryReason = [reason copy] ?: @"unknown";
    os_unfair_lock_unlock(&_lock);
    return YES;
}

- (BOOL)finishFaultRecoverySucceeded:(BOOL)succeeded
                       engineRunning:(BOOL)engineRunning
                       playerPlaying:(BOOL)playerPlaying
                   sessionGeneration:(uint64_t)sessionGen
                    errorDescription:(nullable NSString *)errorDescription {
    os_unfair_lock_lock(&_lock);
    uint64_t currentInterruptionGen = _interruptionGeneration;
    BOOL effectiveSessionActive = succeeded;
    os_unfair_lock_unlock(&_lock);
    return [self finishFaultRecoverySucceeded:succeeded
                           audioSessionActive:effectiveSessionActive
                                engineRunning:engineRunning
                                playerPlaying:playerPlaying
                            sessionGeneration:sessionGen
                       interruptionGeneration:currentInterruptionGen
                            clearInterruption:NO
                             errorDescription:errorDescription];
}

- (BOOL)finishFaultRecoverySucceeded:(BOOL)succeeded
                  audioSessionActive:(BOOL)audioSessionActive
                       engineRunning:(BOOL)engineRunning
                       playerPlaying:(BOOL)playerPlaying
                   sessionGeneration:(uint64_t)sessionGen
              interruptionGeneration:(uint64_t)interruptionGen
                   clearInterruption:(BOOL)clearInterruption
                    errorDescription:(nullable NSString *)errorDescription {
    os_unfair_lock_lock(&_lock);
    if (sessionGen != _sessionGeneration) {
        // Stale recovery finished after session ended or restarted; do not touch new session state.
        os_unfair_lock_unlock(&_lock);
        return NO;
    }
    _faultRecoveryInFlight = NO;
    if (!_sessionActive) {
        os_unfair_lock_unlock(&_lock);
        return NO;
    }
    if (interruptionGen != _interruptionGeneration) {
        // A newer interruption state transition occurred while recovery was executing.
        _recoveryFailures++;
        _backendReady = NO;
        _engineRunning = NO;
        _playerPlaying = NO;
        _muteReason = _audioSessionInterrupted ? VLAudioMuteReasonInterrupted : VLAudioMuteReasonEngineStopped;
        if (errorDescription != nil) {
            _lastErrorDescription = [errorDescription copy];
        }
        os_unfair_lock_unlock(&_lock);
        return NO;
    }

    _audioSessionStateRecorded = YES;
    _audioSessionActive = audioSessionActive;
    if (clearInterruption && audioSessionActive) {
        _audioSessionInterrupted = NO;
    }
    BOOL ready = succeeded && audioSessionActive && engineRunning && playerPlaying && !_audioSessionInterrupted;
    _backendReady = ready;
    _engineRunning = engineRunning;
    _playerPlaying = playerPlaying;
    if (ready) {
        _recoverySuccesses++;
        _playbackGeneration++;
        _queuedFrames = 0;
        _firstUnconsumedSubmitTime = 0;
        _backpressureActive = NO;
        _backpressureStartTime = 0;
        _sdlLastObservedQueuedBytes = 0;
        _sdlQueueStallStartTime = 0;
        _muteReason = VLAudioMuteReasonNone;
        _lastErrorDescription = nil;
    } else {
        _recoveryFailures++;
        if (_audioSessionInterrupted) {
            _muteReason = VLAudioMuteReasonInterrupted;
        } else if (!audioSessionActive) {
            _muteReason = VLAudioMuteReasonInitFailed;
        } else {
            _muteReason = VLAudioMuteReasonEngineStopped;
        }
        if (errorDescription != nil) {
            _lastErrorDescription = [errorDescription copy];
        } else if (!audioSessionActive && _lastErrorDescription == nil) {
            _lastErrorDescription = @"AVAudioSession activation failed";
        }
    }
    os_unfair_lock_unlock(&_lock);
    return YES;
}

- (void)recordPacketReceivedWithDecodeLength:(int)decodeLen pcmPeak:(float)pcmPeak {
    os_unfair_lock_lock(&_lock);
    _packetsReceived++;
    if (decodeLen > 0) {
        _opusDecodeSucceeded++;
        if (pcmPeak > _pcmPeakWindow) {
            _pcmPeakWindow = pcmPeak;
        }
    } else {
        _opusDecodeFailed++;
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)recordDroppedPacketForReason:(VLAudioMuteReason)reason isPendingLimit:(BOOL)isPendingLimit {
    os_unfair_lock_lock(&_lock);
    _packetsReceived++;
    _droppedBuffersTotal++;
    if (isPendingLimit) {
        _droppedByPendingLimit++;
    } else if (reason == VLAudioMuteReasonBackgroundMuted) {
        _droppedByMutedBackground++;
        _muteReason = reason;
    } else {
        _droppedByInactiveBackend++;
        if (reason != VLAudioMuteReasonNone) {
            _muteReason = reason;
        }
    }
    os_unfair_lock_unlock(&_lock);
}

- (BOOL)recordSDLQueueStateWithQueuedBytes:(uint32_t)queuedBytes
                                 frameSize:(int)frameSize
                                 isPlaying:(BOOL)isPlaying
                                       now:(CFTimeInterval)now
                             outShouldDrop:(BOOL *)outShouldDrop
                           outNeedsRecover:(BOOL *)outNeedsRecover
                             outMuteReason:(VLAudioMuteReason *)outMuteReason {
    os_unfair_lock_lock(&_lock);
    BOOL shouldDrop = NO;
    BOOL needsRecover = NO;
    VLAudioMuteReason reason = VLAudioMuteReasonNone;

    if (!_sessionActive || _activeBackend != VLAudioPlaybackBackendSDL || _audioSessionInterrupted) {
        shouldDrop = YES;
        reason = _audioSessionInterrupted ? VLAudioMuteReasonInterrupted : VLAudioMuteReasonBackendUnready;
        _droppedBuffersTotal++;
        _droppedByInactiveBackend++;
        _muteReason = reason;
        if (outShouldDrop) *outShouldDrop = shouldDrop;
        if (outNeedsRecover) *outNeedsRecover = NO;
        if (outMuteReason) *outMuteReason = reason;
        os_unfair_lock_unlock(&_lock);
        return NO;
    }

    _engineRunning = isPlaying;
    _playerPlaying = isPlaying;
    int bytesPerSampleFrame = MAX(1, _channelCount * (int)sizeof(float));
    _queuedFrames = (int64_t)(queuedBytes / (uint32_t)bytesPerSampleFrame);

    if (!_backendReady || !_audioSessionActive || !isPlaying) {
        shouldDrop = YES;
        needsRecover = YES;
        reason = !isPlaying ? VLAudioMuteReasonSDLNotPlaying : VLAudioMuteReasonInitFailed;
        _droppedBuffersTotal++;
        _droppedByInactiveBackend++;
        _muteReason = reason;
        if (outShouldDrop) *outShouldDrop = shouldDrop;
        if (outNeedsRecover) *outNeedsRecover = needsRecover;
        if (outMuteReason) *outMuteReason = reason;
        os_unfair_lock_unlock(&_lock);
        return NO;
    }

    uint32_t maxQueuedBytes = (uint32_t)MAX(frameSize * 4, frameSize * 10);
    if (queuedBytes > maxQueuedBytes) {
        if (_sdlQueueStallStartTime == 0 || queuedBytes < _sdlLastObservedQueuedBytes) {
            _sdlQueueStallStartTime = now;
        }
        _sdlLastObservedQueuedBytes = queuedBytes;
        shouldDrop = YES;
        _droppedBuffersTotal++;
        _droppedByBackpressure++;
        if ((now - _sdlQueueStallStartTime) >= _stallThresholdSeconds) {
            needsRecover = YES;
            reason = VLAudioMuteReasonBufferStall;
        } else {
            reason = VLAudioMuteReasonBackpressure;
        }
        _muteReason = reason;
    } else {
        _sdlQueueStallStartTime = 0;
        _sdlLastObservedQueuedBytes = queuedBytes;
        _muteReason = VLAudioMuteReasonNone;
        _renderedBuffers++;
    }

    if (outShouldDrop) *outShouldDrop = shouldDrop;
    if (outNeedsRecover) *outNeedsRecover = needsRecover;
    if (outMuteReason) *outMuteReason = reason;
    os_unfair_lock_unlock(&_lock);
    return !shouldDrop;
}

- (nullable VLAudioPlaybackSnapshot *)takeTelemetrySnapshotIfDueAt:(CFTimeInterval)now
                                                             force:(BOOL)force
                                              minIntervalSeconds:(double)minInterval {
    os_unfair_lock_lock(&_lock);
    BOOL muteChanged = (_muteReason != _lastLoggedMuteReason);
    BOOL due = force || muteChanged || _lastTelemetryEmitTime == 0 || (now - _lastTelemetryEmitTime) >= minInterval;
    if (!due) {
        os_unfair_lock_unlock(&_lock);
        return nil;
    }
    _lastTelemetryEmitTime = now;
    _lastLoggedMuteReason = _muteReason;
    VLAudioPlaybackSnapshot *snap = [self snapshotLockedAt:now resetPeakWindow:YES];
    os_unfair_lock_unlock(&_lock);
    return snap;
}

- (VLAudioPlaybackSnapshot *)currentSnapshot {
    CFTimeInterval now = CACurrentMediaTime();
    os_unfair_lock_lock(&_lock);
    VLAudioPlaybackSnapshot *snap = [self snapshotLockedAt:now resetPeakWindow:NO];
    os_unfair_lock_unlock(&_lock);
    return snap;
}

@end

@implementation Connection {
    SERVER_INFORMATION _serverInfo;
    STREAM_CONFIGURATION _streamConfig;
    CONNECTION_LISTENER_CALLBACKS _clCallbacks;
    DECODER_RENDERER_CALLBACKS _drCallbacks;
    AUDIO_RENDERER_CALLBACKS _arCallbacks;
    char _hostString[256];
    char _appVersionString[32];
    char _gfeVersionString[32];
    char _rtspSessionUrl[128];
#if !TARGET_OS_TV
    USBStreamVideoChannel *_directUSBVideoChannel;
    FoundationClipboardSession *_clipboardSession;
#endif
    atomic_bool _audioPlaybackTerminated;
}

int DrDecoderSetup(int videoFormat, int width, int height, int redrawRate, void* context, int drFlags)
{
    [renderer setupWithVideoFormat:videoFormat width:width height:height frameRate:redrawRate fullRange:fullColorRange];
    lastFrameNumber = 0;
    activeVideoFormat = videoFormat;
    Log(LOG_I, @"Active video format: 0x%x", activeVideoFormat);
    memset(&currentVideoStats, 0, sizeof(currentVideoStats));
    memset(&lastVideoStats, 0, sizeof(lastVideoStats));
    lastRenderedInterpolatedFrameCount = [renderer renderedInterpolatedFrameCount];
    bwTracker = [[BandwidthTracker alloc] initWithWindowSeconds:10 bucketIntervalMs:250];
    return 0;
}

void DrCleanup(void)
{
    [renderer cleanup];
    // Drop the static reference so the old renderer (and its decoder resources)
    // doesn't outlive the session; otherwise it stays alive until the next
    // Connection init overwrites it, which can interleave with a new session.
    renderer = nil;
}

-(BandwidthTracker *) getBwTracker
{
    return bwTracker;
}

-(BOOL) getVideoStats:(video_stats_t*)stats
{
    // We return lastVideoStats because it is a complete 1 second window
    [videoStatsLock lock];
    if (lastVideoStats.endTime != 0) {
        memcpy(stats, &lastVideoStats, sizeof(*stats));
        [videoStatsLock unlock];

        // Pull in the separately-collected renderer stats
        [renderer getAllStats:stats];

        return YES;
    }
    [videoStatsLock unlock];
    return NO;
}

-(NSString*) getActiveCodecName
{
    VideoDecoderOutputFormat output = renderer.decoderOutputFormat;
    // Before renderer setup (or during cleanup), preserve the negotiated fallback.
    if (output.bitDepth == 0) {
        output.bitDepth = (activeVideoFormat & VIDEO_FORMAT_MASK_10BIT) ? 10 : 8;
        output.yuv444 = (activeVideoFormat & VIDEO_FORMAT_MASK_YUV444) != 0;
    }

    NSString *codec;
    if (activeVideoFormat & VIDEO_FORMAT_MASK_H264) {
        codec = output.bitDepth == 10 ? @"H.264 10-bit" : @"H.264";
    } else if (activeVideoFormat & VIDEO_FORMAT_MASK_H265) {
        codec = output.bitDepth == 10 ? @"HEVC Main 10" : @"HEVC";
    } else if (activeVideoFormat & VIDEO_FORMAT_MASK_AV1) {
        codec = output.bitDepth == 10 ? @"AV1 10-bit" : @"AV1";
    } else {
        return @"UNKNOWN";
    }

    if (output.yuv444) {
        codec = [codec stringByAppendingString:@" YUV444"];
    }
    if (output.bitDepth == 10) {
        codec = [codec stringByAppendingString:LiGetCurrentHostDisplayHdrMode() ? @" HDR" : @" SDR"];
    }
    return codec;
}

int DrSubmitDecodeUnit(PDECODE_UNIT decodeUnit)
{
    int offset = 0;
    int ret;
    CFTimeInterval decodeStartTime = CACurrentMediaTime();

    unsigned char* data = (unsigned char*) malloc(decodeUnit->fullLength);
    if (data == NULL) {
        // A frame was lost due to OOM condition
        return DR_NEED_IDR;
    }
    
    CFTimeInterval now = CACurrentMediaTime();
    if (!lastFrameNumber) {
        currentVideoStats.startTime = now;
        lastFrameNumber = decodeUnit->frameNumber;
    }
    else {
        // Flip stats roughly every second
        if (now - currentVideoStats.startTime >= 1.0f) {
            currentVideoStats.endTime = now;
            uint64_t renderedInterpolatedFrameCount = [renderer renderedInterpolatedFrameCount];
            currentVideoStats.interpolatedFrames = (int)(renderedInterpolatedFrameCount - lastRenderedInterpolatedFrameCount);
            lastRenderedInterpolatedFrameCount = renderedInterpolatedFrameCount;
            
            [videoStatsLock lock];
            lastVideoStats = currentVideoStats;
            [videoStatsLock unlock];
            
            memset(&currentVideoStats, 0, sizeof(currentVideoStats));
            currentVideoStats.startTime = now;
        }
        
        // Any frame number greater than m_LastFrameNumber + 1 represents a dropped frame
        int droppedFrames = decodeUnit->frameNumber - (lastFrameNumber + 1);
        if (droppedFrames > 0) {
            currentVideoStats.networkDroppedFrames += droppedFrames;
            currentVideoStats.totalFrames += droppedFrames;

            VLLogRateLimited(LOG_W, "network.transport", @"video.network_drop", @"conn.net_drop", 1.0,
                             @"Network dropped %d frame(s): %d - %d",
                             droppedFrames, lastFrameNumber + 1, decodeUnit->frameNumber - 1);
        }
        lastFrameNumber = decodeUnit->frameNumber;
    }
    
    if (decodeUnit->frameHostProcessingLatency != 0) {
        if (currentVideoStats.minHostProcessingLatency == 0 || decodeUnit->frameHostProcessingLatency < currentVideoStats.minHostProcessingLatency) {
            currentVideoStats.minHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        if (decodeUnit->frameHostProcessingLatency > currentVideoStats.maxHostProcessingLatency) {
            currentVideoStats.maxHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        currentVideoStats.framesWithHostProcessingLatency++;
        currentVideoStats.totalHostProcessingLatency += decodeUnit->frameHostProcessingLatency;
    }
    
    currentVideoStats.receivedFrames++;
    currentVideoStats.totalFrames++;

    [bwTracker addBytes:decodeUnit->fullLength];

    PLENTRY entry = decodeUnit->bufferList;
    while (entry != NULL) {
        // Submit parameter set NALUs directly since no copy is required by the decoder
        if (entry->bufferType != BUFFER_TYPE_PICDATA) {
            ret = [renderer submitDecodeBuffer:(unsigned char*)entry->data
                                        length:entry->length
                                    bufferType:entry->bufferType
                                    decodeUnit:decodeUnit
                               decodeStartTime:decodeStartTime];
            if (ret != DR_OK) {
                free(data);
                return ret;
            }
        }
        else {
            memcpy(&data[offset], entry->data, entry->length);
            offset += entry->length;
        }

        entry = entry->next;
    }

    // This function will take our picture data buffer
    return [renderer submitDecodeBuffer:data
                                 length:offset
                             bufferType:BUFFER_TYPE_PICDATA
                             decodeUnit:decodeUnit
                        decodeStartTime:decodeStartTime];
}

static void EmitAggregatedAudioTelemetry(VLAudioPlaybackSnapshot *snap, NSString *eventName) {
    if (!snap) return;
    int level = (snap.muteReason != VLAudioMuteReasonNone || snap.opusDecodeFailed > 0 || snap.recoveryFailures > 0)
        ? LOG_W : LOG_D;
    if (!vl_log_is_enabled(level, "media.audio.playback")) {
        return;
    }
    VLLog(level, "media.audio.playback", eventName,
          @"session=%llu gen=%llu backend=%@ ready=%d engineRunning=%d playerPlaying=%d sessionActive=%d interrupted=%d "
          @"category=%@ mode=%@ routes=%@ rate=%d ch=%d pkts=%llu decodeOk=%llu decodeErr=%llu "
          @"peak=%.3f queuedFrames=%lld queuedMs=%.1f renderedBufs=%llu renderedFrames=%llu "
          @"dropTotal=%llu dropBP=%llu dropInactive=%llu dropPending=%llu dropBgMute=%llu "
          @"bpActive=%d bpMs=%.1f mute=%@ recAttempts=%u recOk=%u recFail=%u lastRec=%@",
          (unsigned long long)snap.sessionGeneration,
          (unsigned long long)snap.playbackGeneration,
          [VLAudioPlaybackStateTracker backendName:snap.activeBackend],
          snap.backendReady ? 1 : 0,
          snap.engineRunning ? 1 : 0,
          snap.playerPlaying ? 1 : 0,
          snap.audioSessionActive ? 1 : 0,
          snap.audioSessionInterrupted ? 1 : 0,
          snap.audioSessionCategory,
          snap.audioSessionMode,
          snap.audioSessionOutputRoutes,
          snap.sampleRate,
          snap.channelCount,
          (unsigned long long)snap.packetsReceived,
          (unsigned long long)snap.opusDecodeSucceeded,
          (unsigned long long)snap.opusDecodeFailed,
          snap.pcmPeak,
          (long long)snap.queuedFrames,
          snap.queuedMs,
          (unsigned long long)snap.renderedBuffers,
          (unsigned long long)snap.renderedFrames,
          (unsigned long long)snap.droppedBuffersTotal,
          (unsigned long long)snap.droppedByBackpressure,
          (unsigned long long)snap.droppedByInactiveBackend,
          (unsigned long long)snap.droppedByPendingLimit,
          (unsigned long long)snap.droppedByMutedBackground,
          snap.backpressureActive ? 1 : 0,
          snap.backpressureDurationMs,
          [VLAudioPlaybackStateTracker muteReasonName:snap.muteReason],
          snap.recoveryAttempts,
          snap.recoverySuccesses,
          snap.recoveryFailures,
          snap.lastRecoveryReason);
}

static BOOL ConfigureAndActivateAudioSessionOnControlQueue(TemporarySettings *tempSettings,
                                                           BOOL configureCategory,
                                                           NSError **outError) {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *sessionError = nil;
    BOOL activeOK = NO;

    if (configureCategory) {
#if TARGET_OS_TV
        AVAudioSessionCategory category = AVAudioSessionCategoryPlayback;
        AVAudioSessionCategoryOptions options = 0;
        if (@available(tvOS 17.0, *)) {
            if (tempSettings.redirectMic && [MicHandler permissionGranted]) {
                // Continuity may not be paired yet. Keep desktop playback available
                // until MicHandler can activate the connected phone's input.
                if (!tempSettings.useBuiltinMic || session.isInputAvailable) {
                    category = AVAudioSessionCategoryPlayAndRecord;
                    options = (tempSettings.useBuiltinMic ? AVAudioSessionCategoryOptionAllowBluetoothA2DP : AVAudioSessionCategoryOptionAllowBluetoothHFP)
                            | AVAudioSessionCategoryOptionMixWithOthers;
                }
            }
        }
        if (![session setCategory:category mode:AVAudioSessionModeDefault options:options error:&sessionError]) {
            VLLog(LOG_W, "media.audio.playback", @"audio.session.category_fallback",
                  @"AudioSession setCategory(%@) failed (domain=%@ code=%ld err=%@); falling back to Playback",
                  category, sessionError.domain ?: @"unknown", (long)sessionError.code,
                  sessionError.localizedDescription ?: @"unknown");
            sessionError = nil;
            [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:&sessionError];
        }
#else
        BOOL canUsePlayAndRecord = tempSettings.redirectMic && [MicHandler permissionGranted];
        AVAudioSessionCategoryOptions volumeMixOption = tempSettings.duckOtherApps
            ? AVAudioSessionCategoryOptionDuckOthers
            : AVAudioSessionCategoryOptionMixWithOthers;
        AVAudioSessionCategory targetCategory = canUsePlayAndRecord
            ? AVAudioSessionCategoryPlayAndRecord
            : AVAudioSessionCategoryPlayback;
        // Playback implicitly supports A2DP; Bluetooth & speaker options apply only to PlayAndRecord.
        AVAudioSessionCategoryOptions bluetoothOption = canUsePlayAndRecord
            ? (tempSettings.useBuiltinMic ? AVAudioSessionCategoryOptionAllowBluetoothA2DP : AVAudioSessionCategoryOptionAllowBluetooth)
            : 0;
        AVAudioSessionCategoryOptions speakerOption = canUsePlayAndRecord ? AVAudioSessionCategoryOptionDefaultToSpeaker : 0;
        AVAudioSessionCategoryOptions targetOptions = volumeMixOption | bluetoothOption | speakerOption;

        if (![session setCategory:targetCategory mode:AVAudioSessionModeDefault options:targetOptions error:&sessionError]) {
            VLLog(LOG_W, "media.audio.playback", @"audio.session.category_fallback",
                  @"AudioSession setCategory(%@ opts=0x%lx) failed (domain=%@ code=%ld err=%@); falling back to Playback",
                  targetCategory, (unsigned long)targetOptions,
                  sessionError.domain ?: @"unknown", (long)sessionError.code,
                  sessionError.localizedDescription ?: @"unknown");
            sessionError = nil;
            [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:volumeMixOption error:&sessionError];
        }
        if (canUsePlayAndRecord) {
            if (@available(iOS 13.0, *)) {
                NSError *hapticsErr = nil;
                if (![session setAllowHapticsAndSystemSoundsDuringRecording:YES error:&hapticsErr]) {
                    VLLog(LOG_D, "media.audio.playback", @"audio.session.haptics_opt_failed",
                          @"setAllowHapticsAndSystemSoundsDuringRecording failed: %@",
                          hapticsErr.localizedDescription ?: @"unknown");
                }
            }
        }
#endif
    }

    NSError *activateError = nil;
    activeOK = [session setActive:YES error:&activateError];
    NSError *effectiveError = activateError ?: sessionError;
    if (outError) {
        *outError = effectiveError;
    }

    NSString *routes = FormatAudioRouteOutputs(session);
    [[VLAudioPlaybackStateTracker sharedTracker] recordAudioSessionStateWithActive:activeOK
                                                                          category:session.category
                                                                              mode:session.mode
                                                                      outputRoutes:routes
                                                                  errorDescription:effectiveError.localizedDescription];

    if (activeOK) {
        VLLog(LOG_I, "media.audio.playback", @"audio.session.configured",
              @"AudioSession active: category=%@ mode=%@ options=0x%lx routes=%@ rate=%.0f ioBufMs=%.2f",
              session.category, session.mode, (unsigned long)session.categoryOptions,
              routes, session.sampleRate, session.IOBufferDuration * 1000.0);
    } else {
        VLLog(LOG_E, "media.audio.playback", @"audio.session.activation_failed",
              @"AudioSession setActive(YES) failed: category=%@ mode=%@ options=0x%lx routes=%@ domain=%@ code=%ld err=%@",
              session.category, session.mode, (unsigned long)session.categoryOptions, routes,
              effectiveError.domain ?: @"unknown", (long)effectiveError.code,
              effectiveError.localizedDescription ?: @"unknown");
    }
    return activeOK;
}

static void TeardownAVAudioEngineOnControlQueue(void) {
    AVAudioEngine *oldEngine = nil;
    AVAudioPlayerNode *oldPlayer = nil;
    os_unfair_lock_lock(&audioResourcesLock);
    oldEngine = audioEngine;
    oldPlayer = audioPlayerNode;
    audioEngine = nil;
    audioPlayerNode = nil;
    audioFormat = nil;
    os_unfair_lock_unlock(&audioResourcesLock);

    @try {
        if (oldPlayer) {
            [oldPlayer stop];
        }
        if (oldEngine) {
            [oldEngine stop];
            [oldEngine reset];
            if (oldPlayer) {
                [oldEngine disconnectNodeInput:oldPlayer];
                [oldEngine disconnectNodeOutput:oldPlayer];
                [oldEngine detachNode:oldPlayer];
            }
        }
    }
    @catch (NSException *exception) {
        VLLog(LOG_W, "media.audio.playback", @"audio.engine.teardown_exception",
              @"AVAudioEngine teardown exception: name=%@ reason=%@",
              exception.name, exception.reason);
    }
}

static BOOL StartAVAudioEngineOnControlQueue(int sampleRate, int channelCount, uint64_t sessionGen, NSError **outError) {
    TeardownAVAudioEngineOnControlQueue();
    [[VLAudioPlaybackStateTracker sharedTracker] advancePlaybackGeneration];

    AVAudioFormat *format = nil;
    switch (channelCount) {
        case 2:
        default:
            format = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                      sampleRate:sampleRate
                                                        channels:channelCount
                                                     interleaved:NO];
            break;
        case 6: {
            AVAudioChannelLayout *layout = [[AVAudioChannelLayout alloc] initWithLayoutTag:kAudioChannelLayoutTag_MPEG_5_1_A];
            format = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                      sampleRate:sampleRate
                                                     interleaved:NO
                                                   channelLayout:layout];
            break;
        }
        case 8: {
            AVAudioChannelLayout *layout = [[AVAudioChannelLayout alloc] initWithLayoutTag:kAudioChannelLayoutTag_MPEG_7_1_A];
            format = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                      sampleRate:sampleRate
                                                     interleaved:NO
                                                   channelLayout:layout];
            break;
        }
    }

    if (!format) {
        NSError *fmtErr = [NSError errorWithDomain:@"VoidLinkAudio" code:1001
                                          userInfo:@{NSLocalizedDescriptionKey: @"Failed to create AVAudioFormat"}];
        if (outError) *outError = fmtErr;
        return NO;
    }

    AVAudioEngine *newEngine = [[AVAudioEngine alloc] init];
    AVAudioPlayerNode *newPlayer = [[AVAudioPlayerNode alloc] init];
    BOOL started = NO;
    BOOL running = NO;
    BOOL playing = NO;
    NSError *startErr = nil;

    @try {
        [newEngine attachNode:newPlayer];
        AVAudioFormat *mixerFormat = [newEngine.mainMixerNode outputFormatForBus:0];
        AVAudioFormat *outputFormat = [newEngine.outputNode inputFormatForBus:0];
        VLLog(LOG_D, "media.audio.playback", @"audio.engine.format",
              @"AVAudioEngine graph format: session=%llu inRate=%d inCh=%d mixerCh=%d outRate=%.0f outCh=%d",
              (unsigned long long)sessionGen, sampleRate, channelCount,
              (int)mixerFormat.channelCount, outputFormat.sampleRate, (int)outputFormat.channelCount);

        [newEngine connect:newPlayer to:newEngine.mainMixerNode format:format];
        [newEngine prepare];
        started = [newEngine startAndReturnError:&startErr];
        running = started && newEngine.isRunning;
        if (running) {
            [newPlayer play];
            playing = newPlayer.isPlaying;
        }
    }
    @catch (NSException *exception) {
        started = NO;
        running = NO;
        playing = NO;
        startErr = [NSError errorWithDomain:@"VoidLinkAudio" code:1002
                                   userInfo:@{NSLocalizedDescriptionKey: exception.reason ?: exception.name ?: @"AVAudioEngine exception"}];
    }

    BOOL ready = started && running && playing;
    if (ready) {
        os_unfair_lock_lock(&audioResourcesLock);
        audioEngine = newEngine;
        audioPlayerNode = newPlayer;
        audioFormat = format;
        os_unfair_lock_unlock(&audioResourcesLock);
        VLLog(LOG_I, "media.audio.playback", @"audio.engine.started",
              @"AVAudioEngine started cleanly: session=%llu rate=%d ch=%d running=%d playing=%d",
              (unsigned long long)sessionGen, sampleRate, channelCount, running ? 1 : 0, playing ? 1 : 0);
    } else {
        @try {
            [newPlayer stop];
            [newEngine stop];
            [newEngine reset];
        } @catch (__unused NSException *ex) {}
        if (!startErr) {
            startErr = [NSError errorWithDomain:@"VoidLinkAudio" code:1003
                                       userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"AVAudioEngine not ready after start (started=%d running=%d playing=%d)", started ? 1 : 0, running ? 1 : 0, playing ? 1 : 0]}];
        }
        VLLog(LOG_E, "media.audio.playback", @"audio.engine.start_failed",
              @"AVAudioEngine start failed: session=%llu started=%d running=%d playing=%d err=%@",
              (unsigned long long)sessionGen, started ? 1 : 0, running ? 1 : 0, playing ? 1 : 0,
              startErr.localizedDescription ?: @"unknown");
    }

    if (outError) *outError = startErr;
    return ready;
}

static void TeardownSDLBackendOnControlQueue(void) {
    SDL_AudioDeviceID dev = 0;
    BOOL quitSubsys = NO;
    os_unfair_lock_lock(&audioResourcesLock);
    dev = audioDevice;
    audioDevice = 0;
    quitSubsys = sdlAudioSubsystemInitialized;
    sdlAudioSubsystemInitialized = NO;
    os_unfair_lock_unlock(&audioResourcesLock);

    if (dev != 0) {
        SDL_CloseAudioDevice(dev);
    }
    if (quitSubsys) {
        SDL_QuitSubSystem(SDL_INIT_AUDIO);
    }
}

static BOOL StartSDLBackendOnControlQueue(const OPUS_MULTISTREAM_CONFIGURATION *opusConfig, uint64_t sessionGen, NSError **outError) {
    TeardownSDLBackendOnControlQueue();
    if (SDL_InitSubSystem(SDL_INIT_AUDIO) < 0) {
        NSString *msg = [NSString stringWithFormat:@"SDL_InitSubSystem(AUDIO) failed: %s", SDL_GetError()];
        NSError *err = [NSError errorWithDomain:@"VoidLinkSDL" code:2001 userInfo:@{NSLocalizedDescriptionKey: msg}];
        if (outError) *outError = err;
        VLLog(LOG_E, "media.audio.playback", @"audio.sdl.init_failed", @"%@ (session=%llu)", msg, (unsigned long long)sessionGen);
        return NO;
    }

    SDL_AudioSpec want, have;
    SDL_zero(want);
    want.freq = opusConfig->sampleRate;
    want.format = AUDIO_F32;
    want.channels = opusConfig->channelCount;
    want.samples = opusConfig->samplesPerFrame;

    SDL_AudioDeviceID dev = SDL_OpenAudioDevice(NULL, 0, &want, &have, 0);
    if (dev == 0) {
        NSString *msg = [NSString stringWithFormat:@"SDL_OpenAudioDevice failed: %s", SDL_GetError()];
        NSError *err = [NSError errorWithDomain:@"VoidLinkSDL" code:2002 userInfo:@{NSLocalizedDescriptionKey: msg}];
        if (outError) *outError = err;
        SDL_QuitSubSystem(SDL_INIT_AUDIO);
        VLLog(LOG_E, "media.audio.playback", @"audio.sdl.open_failed", @"%@ (session=%llu)", msg, (unsigned long long)sessionGen);
        return NO;
    }

    SDL_PauseAudioDevice(dev, 0);
    BOOL playing = (SDL_GetAudioDeviceStatus(dev) == SDL_AUDIO_PLAYING);
    os_unfair_lock_lock(&audioResourcesLock);
    sdlAudioSubsystemInitialized = YES;
    audioDevice = dev;
    os_unfair_lock_unlock(&audioResourcesLock);

    VLLog(LOG_I, "media.audio.playback", @"audio.sdl.started",
          @"SDL audio backend started: session=%llu dev=%u rate=%d ch=%d samples=%d playing=%d",
          (unsigned long long)sessionGen, (unsigned int)dev, have.freq, (int)have.channels, (int)have.samples, playing ? 1 : 0);

    if (!playing && outError) {
        *outError = [NSError errorWithDomain:@"VoidLinkSDL" code:2003
                                    userInfo:@{NSLocalizedDescriptionKey: @"SDL audio device is not playing after unpause"}];
    }
    return playing;
}

@implementation VLAudioSessionActivationResult
@end

@implementation VLAudioBackendExecutionResult
@end

@interface VLDefaultAudioPlaybackSystemDriver : NSObject <VLAudioPlaybackSystemDriver>
@end

@implementation VLDefaultAudioPlaybackSystemDriver

- (VLAudioSessionActivationResult *)configureAndActivateAudioSession:(BOOL)configureCategory {
    NSError *sessionErr = nil;
    TemporarySettings *settings = [[[DataManager alloc] init] getSettings];
    BOOL activeOK = ConfigureAndActivateAudioSessionOnControlQueue(settings, configureCategory, &sessionErr);
    AVAudioSession *session = [AVAudioSession sharedInstance];
    VLAudioSessionActivationResult *result = [[VLAudioSessionActivationResult alloc] init];
    result.active = activeOK;
    result.category = session.category ?: @"unknown";
    result.mode = session.mode ?: @"unknown";
    result.outputRoutes = FormatAudioRouteOutputs(session);
    result.errorDescription = activeOK ? nil : (sessionErr.localizedDescription ?: @"AVAudioSession activation failed");
    return result;
}

- (BOOL)isBackendHealthy:(VLAudioPlaybackBackend)backend
           engineRunning:(BOOL *)outEngineRunning
           playerPlaying:(BOOL *)outPlayerPlaying {
    BOOL running = NO;
    BOOL playing = NO;
    if (backend == VLAudioPlaybackBackendAVAudioEngine) {
        AVAudioEngine *curEngine = nil;
        AVAudioPlayerNode *curPlayer = nil;
        os_unfair_lock_lock(&audioResourcesLock);
        curEngine = audioEngine;
        curPlayer = audioPlayerNode;
        os_unfair_lock_unlock(&audioResourcesLock);
        running = (curEngine != nil && curEngine.isRunning);
        playing = (curPlayer != nil && curPlayer.isPlaying);
    } else if (backend == VLAudioPlaybackBackendSDL) {
        SDL_AudioDeviceID dev = 0;
        os_unfair_lock_lock(&audioResourcesLock);
        dev = audioDevice;
        os_unfair_lock_unlock(&audioResourcesLock);
        BOOL sdlPlaying = (dev != 0 && SDL_GetAudioDeviceStatus(dev) == SDL_AUDIO_PLAYING);
        running = sdlPlaying;
        playing = sdlPlaying;
    }
    if (outEngineRunning) *outEngineRunning = running;
    if (outPlayerPlaying) *outPlayerPlaying = playing;
    return running && playing;
}

- (VLAudioBackendExecutionResult *)restartOrRebuildBackend:(VLAudioPlaybackBackend)backend
                                                sampleRate:(int)sampleRate
                                              channelCount:(int)channelCount
                                         sessionGeneration:(uint64_t)sessionGen
                                              forceRebuild:(BOOL)forceRebuild {
    VLAudioBackendExecutionResult *result = [[VLAudioBackendExecutionResult alloc] init];
    if (backend == VLAudioPlaybackBackendAVAudioEngine) {
        AVAudioEngine *curEngine = nil;
        AVAudioPlayerNode *curPlayer = nil;
        os_unfair_lock_lock(&audioResourcesLock);
        curEngine = audioEngine;
        curPlayer = audioPlayerNode;
        os_unfair_lock_unlock(&audioResourcesLock);

        BOOL recovered = NO;
        BOOL running = NO;
        BOOL playing = NO;
        NSError *engineErr = nil;

        if (!forceRebuild && curEngine != nil && curPlayer != nil) {
            @try {
                [curPlayer stop];
                [[VLAudioPlaybackStateTracker sharedTracker] advancePlaybackGeneration];
                BOOL started = curEngine.isRunning || [curEngine startAndReturnError:&engineErr];
                running = started && curEngine.isRunning;
                if (running) {
                    [curPlayer play];
                    playing = curPlayer.isPlaying;
                }
                recovered = running && playing;
            } @catch (NSException *ex) {
                recovered = NO;
                running = NO;
                playing = NO;
                engineErr = [NSError errorWithDomain:@"VoidLinkAudio" code:1004
                                            userInfo:@{NSLocalizedDescriptionKey: ex.reason ?: ex.name ?: @"lightweight restart exception"}];
            }
        }

        if (!recovered) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([[VLAudioPlaybackStateTracker sharedTracker] currentSnapshot].sessionGeneration == sessionGen) {
                    [[NSNotificationCenter defaultCenter] postNotificationName:@"VoidLinkAudioPlaybackWillReset" object:nil];
                }
            });
            recovered = StartAVAudioEngineOnControlQueue(sampleRate, channelCount, sessionGen, &engineErr);
            os_unfair_lock_lock(&audioResourcesLock);
            running = (audioEngine != nil && audioEngine.isRunning);
            playing = (audioPlayerNode != nil && audioPlayerNode.isPlaying);
            os_unfair_lock_unlock(&audioResourcesLock);
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([[VLAudioPlaybackStateTracker sharedTracker] currentSnapshot].sessionGeneration == sessionGen) {
                    [[NSNotificationCenter defaultCenter] postNotificationName:@"VoidLinkAudioPlaybackDidReset" object:nil];
                }
            });
        }

        result.started = recovered;
        result.engineRunning = running;
        result.playerPlaying = playing;
        result.errorDescription = recovered ? nil : (engineErr.localizedDescription ?: @"AVAudioEngine start failed");
        return result;
    } else if (backend == VLAudioPlaybackBackendSDL) {
        SDL_AudioDeviceID dev = 0;
        os_unfair_lock_lock(&audioResourcesLock);
        dev = audioDevice;
        os_unfair_lock_unlock(&audioResourcesLock);

        BOOL recovered = NO;
        NSError *sdlErr = nil;
        if (!forceRebuild && dev != 0 && SDL_GetAudioDeviceStatus(dev) != SDL_AUDIO_STOPPED) {
            SDL_ClearQueuedAudio(dev);
            SDL_PauseAudioDevice(dev, 0);
            recovered = (SDL_GetAudioDeviceStatus(dev) == SDL_AUDIO_PLAYING);
        }
        if (!recovered) {
            recovered = StartSDLBackendOnControlQueue(&audioConfig, sessionGen, &sdlErr);
        }
        result.started = recovered;
        result.engineRunning = recovered;
        result.playerPlaying = recovered;
        result.errorDescription = recovered ? nil : (sdlErr.localizedDescription ?: @"SDL audio backend start failed");
        return result;
    }

    result.started = NO;
    result.engineRunning = NO;
    result.playerPlaying = NO;
    result.errorDescription = @"no_active_backend";
    return result;
}

- (void)stopBackendForInterruption:(VLAudioPlaybackBackend)backend {
    if (backend == VLAudioPlaybackBackendAVAudioEngine) {
        AVAudioEngine *eng = nil;
        AVAudioPlayerNode *player = nil;
        os_unfair_lock_lock(&audioResourcesLock);
        eng = audioEngine;
        player = audioPlayerNode;
        os_unfair_lock_unlock(&audioResourcesLock);
        @try {
            if (player) [player stop];
            if (eng) [eng stop];
        } @catch (__unused NSException *ex) {}
    } else if (backend == VLAudioPlaybackBackendSDL) {
        SDL_AudioDeviceID dev = 0;
        os_unfair_lock_lock(&audioResourcesLock);
        dev = audioDevice;
        os_unfair_lock_unlock(&audioResourcesLock);
        if (dev != 0) SDL_PauseAudioDevice(dev, 1);
    }
}

@end

@implementation VLAudioPlaybackController {
    void *_queueKey;
}

+ (BOOL)reasonAllowsInterruptionRecoveryProbe:(nullable NSString *)reason {
    if (reason.length == 0) {
        return NO;
    }
    static NSSet<NSString *> *probeReasons;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        probeReasons = [NSSet setWithArray:@[
            @"interruption_ended",
            @"foreground",
            @"pip_restore",
            @"pip_start",
            @"explicit_reset",
            @"media_services_reset",
            @"mic_interruption_ended",
            @"mic_unmuted",
            @"mic_muted",
            @"mic_engine_started",
            @"user_resume"
        ]];
    });
    return [probeReasons containsObject:reason];
}

- (instancetype)initWithTracker:(VLAudioPlaybackStateTracker *)tracker
                         driver:(id<VLAudioPlaybackSystemDriver>)driver
                   controlQueue:(nullable dispatch_queue_t)controlQueue {
    self = [super init];
    if (self) {
        _tracker = tracker;
        _driver = driver;
        if (controlQueue != nil) {
            _controlQueue = controlQueue;
        } else {
            dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
            _controlQueue = dispatch_queue_create("com.voidlink.audio.playback.controller", attr);
        }
        _queueKey = (__bridge void *)self;
        dispatch_queue_set_specific(_controlQueue, _queueKey, _queueKey, NULL);
    }
    return self;
}

- (void)runOnControlQueueAsync:(dispatch_block_t)block {
    dispatch_async(_controlQueue, block);
}

- (void)runOnControlQueueSync:(dispatch_block_t)block {
    if (dispatch_get_specific(_queueKey) == _queueKey) {
        block();
    } else {
        dispatch_sync(_controlQueue, block);
    }
}

- (BOOL)initializeSessionOnControlQueueWithSampleRate:(int)sampleRate
                                         channelCount:(int)channelCount
                                    sessionGeneration:(uint64_t)sessionGen
                                     outSessionActive:(nullable BOOL *)outSessionActive
                                  outErrorDescription:(NSString * _Nullable * _Nullable)outErrorDescription {
    VLAudioPlaybackSnapshot *snap = [_tracker currentSnapshot];
    if (!snap.sessionActive || snap.sessionGeneration != sessionGen) {
        if (outSessionActive) *outSessionActive = NO;
        if (outErrorDescription) *outErrorDescription = @"stale_session";
        return NO;
    }

    VLAudioSessionActivationResult *sessionRes = [_driver configureAndActivateAudioSession:YES];
    [_tracker recordAudioSessionStateWithActive:sessionRes.active
                                       category:sessionRes.category ?: @"unknown"
                                           mode:sessionRes.mode ?: @"unknown"
                                   outputRoutes:sessionRes.outputRoutes ?: @"unknown"
                               errorDescription:sessionRes.active ? nil : sessionRes.errorDescription];
    if (outSessionActive) *outSessionActive = sessionRes.active;

    if (!sessionRes.active) {
        NSString *errDesc = sessionRes.errorDescription ?: @"AVAudioSession activation failed";
        if (outErrorDescription) *outErrorDescription = errDesc;
        [_driver stopBackendForInterruption:snap.activeBackend];
        [_tracker markBackendStartResult:NO
                      audioSessionActive:NO
                           engineRunning:NO
                           playerPlaying:NO
                       sessionGeneration:sessionGen
                        errorDescription:errDesc];
        return NO;
    }

    VLAudioBackendExecutionResult *backendRes = [_driver restartOrRebuildBackend:snap.activeBackend
                                                                      sampleRate:sampleRate
                                                                    channelCount:channelCount
                                                               sessionGeneration:sessionGen
                                                                    forceRebuild:YES];
    BOOL ready = backendRes.started && backendRes.engineRunning && backendRes.playerPlaying;
    NSString *errDesc = ready ? nil : (backendRes.errorDescription ?: @"Audio backend start failed");
    if (outErrorDescription) *outErrorDescription = errDesc;
    [_tracker markBackendStartResult:ready
                  audioSessionActive:YES
                       engineRunning:backendRes.engineRunning
                       playerPlaying:backendRes.playerPlaying
                   sessionGeneration:sessionGen
                    errorDescription:errDesc];
    return ready;
}

- (void)ensureAudioPlaybackActiveForReason:(NSString *)reason {
    NSString *effectiveReason = reason.length > 0 ? [reason copy] : @"ensure_active";
    BOOL allowInterruptionProbe = [VLAudioPlaybackController reasonAllowsInterruptionRecoveryProbe:effectiveReason];
    [self runOnControlQueueAsync:^{
        VLAudioPlaybackSnapshot *snap = [self->_tracker currentSnapshot];
        if (!snap.sessionActive) {
            return;
        }
        if (snap.audioSessionInterrupted) {
            if (!allowInterruptionProbe) {
                VLLog(LOG_D, "media.audio.playback", @"audio.recovery.skipped_interrupted",
                      @"Skipped audio check while interrupted (non-probe reason): session=%llu reason=%@",
                      (unsigned long long)snap.sessionGeneration, effectiveReason);
                return;
            }
            [self requestRecoveryForReason:effectiveReason
                         sessionGeneration:snap.sessionGeneration
                              forceRebuild:YES
                   reconfigureAudioSession:YES
                        forceBypassBackoff:YES
                    allowInterruptionProbe:YES];
            return;
        }

        BOOL engineRunning = NO;
        BOOL playerPlaying = NO;
        BOOL driverHealthy = [self->_driver isBackendHealthy:snap.activeBackend
                                               engineRunning:&engineRunning
                                               playerPlaying:&playerPlaying];
        BOOL healthy = snap.backendReady && snap.audioSessionActive && driverHealthy;
        if (!healthy) {
            BOOL needsSessionReconfig = !snap.audioSessionActive;
            BOOL needsRebuild = !snap.backendReady || !snap.audioSessionActive;
            [self requestRecoveryForReason:effectiveReason
                         sessionGeneration:snap.sessionGeneration
                              forceRebuild:needsRebuild
                   reconfigureAudioSession:needsSessionReconfig
                        forceBypassBackoff:YES
                    allowInterruptionProbe:allowInterruptionProbe];
        }
    }];
}

- (void)requestRecoveryForReason:(NSString *)reason
               sessionGeneration:(uint64_t)expectedSessionGen
                    forceRebuild:(BOOL)forceRebuild
         reconfigureAudioSession:(BOOL)reconfigureAudioSession
              forceBypassBackoff:(BOOL)forceBypassBackoff
          allowInterruptionProbe:(BOOL)allowInterruptionProbe {
    VLAudioPlaybackSnapshot *initialSnap = [_tracker currentSnapshot];
    if (!initialSnap.sessionActive || initialSnap.sessionGeneration != expectedSessionGen) {
        return;
    }
    if (initialSnap.audioSessionInterrupted && !allowInterruptionProbe) {
        return;
    }

    CFTimeInterval now = CACurrentMediaTime();
    if (![_tracker tryBeginFaultRecoveryForReason:reason
                                sessionGeneration:expectedSessionGen
                                              now:now
                                            force:forceBypassBackoff]) {
        return;
    }

    VLAudioPlaybackSnapshot *beforeSnap = [_tracker currentSnapshot];
    VLLog(LOG_W, "media.audio.playback", @"audio.recovery.triggered",
          @"Audio recovery triggered: session=%llu backend=%@ reason=%@ forceRebuild=%d reconfigSession=%d probeInterruption=%d interrupted=%d attempts=%u queuedMs=%.1f dropTotal=%llu",
          (unsigned long long)expectedSessionGen,
          [VLAudioPlaybackStateTracker backendName:beforeSnap.activeBackend],
          reason,
          forceRebuild ? 1 : 0,
          reconfigureAudioSession ? 1 : 0,
          allowInterruptionProbe ? 1 : 0,
          beforeSnap.audioSessionInterrupted ? 1 : 0,
          beforeSnap.recoveryAttempts,
          beforeSnap.queuedMs,
          (unsigned long long)beforeSnap.droppedBuffersTotal);

    NSString *reasonCopy = [reason copy] ?: @"unknown";
    if (dispatch_get_specific(_queueKey) == _queueKey) {
        [self executeRecoveryOnControlQueueForReason:reasonCopy
                                   sessionGeneration:expectedSessionGen
                                        forceRebuild:forceRebuild
                             reconfigureAudioSession:reconfigureAudioSession
                              allowInterruptionProbe:allowInterruptionProbe];
    } else {
        [self runOnControlQueueAsync:^{
            [self executeRecoveryOnControlQueueForReason:reasonCopy
                                       sessionGeneration:expectedSessionGen
                                            forceRebuild:forceRebuild
                                 reconfigureAudioSession:reconfigureAudioSession
                                  allowInterruptionProbe:allowInterruptionProbe];
        }];
    }
}

- (void)executeRecoveryOnControlQueueForReason:(NSString *)reason
                             sessionGeneration:(uint64_t)expectedSessionGen
                                  forceRebuild:(BOOL)forceRebuild
                       reconfigureAudioSession:(BOOL)reconfigureAudioSession
                        allowInterruptionProbe:(BOOL)allowInterruptionProbe {
    VLAudioPlaybackSnapshot *snap = [_tracker currentSnapshot];
    if (!snap.sessionActive || snap.sessionGeneration != expectedSessionGen) {
        [_tracker finishFaultRecoverySucceeded:NO
                            audioSessionActive:NO
                                 engineRunning:NO
                                 playerPlaying:NO
                             sessionGeneration:expectedSessionGen
                        interruptionGeneration:snap.interruptionGeneration
                             clearInterruption:NO
                              errorDescription:@"stale_session"];
        return;
    }

    uint64_t startInterruptionGen = snap.interruptionGeneration;
    BOOL wasInterrupted = snap.audioSessionInterrupted;
    if (wasInterrupted && !allowInterruptionProbe) {
        [_tracker finishFaultRecoverySucceeded:NO
                            audioSessionActive:NO
                                 engineRunning:NO
                                 playerPlaying:NO
                             sessionGeneration:expectedSessionGen
                        interruptionGeneration:startInterruptionGen
                             clearInterruption:NO
                              errorDescription:@"interruption_active"];
        return;
    }

    BOOL shouldReconfigCategory = reconfigureAudioSession || wasInterrupted;
    VLAudioSessionActivationResult *sessionRes = [_driver configureAndActivateAudioSession:shouldReconfigCategory];

    // Re-check session and interruption generation after AVAudioSession activation attempt
    VLAudioPlaybackSnapshot *postActivateSnap = [_tracker currentSnapshot];
    if (!postActivateSnap.sessionActive || postActivateSnap.sessionGeneration != expectedSessionGen) {
        [_tracker finishFaultRecoverySucceeded:NO
                            audioSessionActive:NO
                                 engineRunning:NO
                                 playerPlaying:NO
                             sessionGeneration:expectedSessionGen
                        interruptionGeneration:startInterruptionGen
                             clearInterruption:NO
                              errorDescription:@"stale_session_after_activate"];
        return;
    }

    [_tracker recordAudioSessionStateWithActive:sessionRes.active
                                       category:sessionRes.category ?: @"unknown"
                                           mode:sessionRes.mode ?: @"unknown"
                                   outputRoutes:sessionRes.outputRoutes ?: @"unknown"
                               errorDescription:sessionRes.active ? nil : sessionRes.errorDescription];

    if (postActivateSnap.interruptionGeneration != startInterruptionGen) {
        // A new interruption occurred while attempting to activate AVAudioSession.
        [_driver stopBackendForInterruption:snap.activeBackend];
        [_tracker finishFaultRecoverySucceeded:NO
                            audioSessionActive:NO
                                 engineRunning:NO
                                 playerPlaying:NO
                             sessionGeneration:expectedSessionGen
                        interruptionGeneration:startInterruptionGen
                             clearInterruption:NO
                              errorDescription:@"interrupted_during_recovery"];
        VLLog(LOG_W, "media.audio.playback", @"audio.recovery.aborted_interruption",
              @"Audio recovery aborted due to concurrent interruption: session=%llu reason=%@",
              (unsigned long long)expectedSessionGen, reason);
        return;
    }

    if (!sessionRes.active) {
        // Never mark backend ready or start audio engine when AVAudioSession activation fails.
        [_driver stopBackendForInterruption:snap.activeBackend];
        NSString *errDesc = sessionRes.errorDescription ?: @"AVAudioSession activation failed";
        [_tracker finishFaultRecoverySucceeded:NO
                            audioSessionActive:NO
                                 engineRunning:NO
                                 playerPlaying:NO
                             sessionGeneration:expectedSessionGen
                        interruptionGeneration:startInterruptionGen
                             clearInterruption:NO
                              errorDescription:errDesc];
        VLLog(LOG_E, "media.audio.playback", @"audio.recovery.session_activation_failed",
              @"Audio recovery stopped because AudioSession activation failed: session=%llu backend=%@ reason=%@ interrupted=%d err=%@",
              (unsigned long long)expectedSessionGen,
              [VLAudioPlaybackStateTracker backendName:snap.activeBackend],
              reason,
              wasInterrupted ? 1 : 0,
              errDesc);
        return;
    }

    BOOL effectiveForceRebuild = forceRebuild || wasInterrupted;
    VLAudioBackendExecutionResult *backendRes = [_driver restartOrRebuildBackend:snap.activeBackend
                                                                      sampleRate:snap.sampleRate
                                                                    channelCount:snap.channelCount
                                                               sessionGeneration:expectedSessionGen
                                                                    forceRebuild:effectiveForceRebuild];

    // Re-check session and interruption generation after backend start/rebuild
    VLAudioPlaybackSnapshot *postBackendSnap = [_tracker currentSnapshot];
    if (!postBackendSnap.sessionActive || postBackendSnap.sessionGeneration != expectedSessionGen) {
        [_tracker finishFaultRecoverySucceeded:NO
                            audioSessionActive:NO
                                 engineRunning:NO
                                 playerPlaying:NO
                             sessionGeneration:expectedSessionGen
                        interruptionGeneration:startInterruptionGen
                             clearInterruption:NO
                              errorDescription:@"stale_session_after_backend"];
        return;
    }

    if (postBackendSnap.interruptionGeneration != startInterruptionGen) {
        [_driver stopBackendForInterruption:snap.activeBackend];
        [_tracker finishFaultRecoverySucceeded:NO
                            audioSessionActive:NO
                                 engineRunning:NO
                                 playerPlaying:NO
                             sessionGeneration:expectedSessionGen
                        interruptionGeneration:startInterruptionGen
                             clearInterruption:NO
                              errorDescription:@"interrupted_during_backend_restart"];
        VLLog(LOG_W, "media.audio.playback", @"audio.recovery.aborted_interruption",
              @"Audio recovery aborted after backend restart due to concurrent interruption: session=%llu reason=%@",
              (unsigned long long)expectedSessionGen, reason);
        return;
    }

    BOOL recovered = backendRes.started && backendRes.engineRunning && backendRes.playerPlaying;
    [_tracker finishFaultRecoverySucceeded:recovered
                        audioSessionActive:YES
                             engineRunning:backendRes.engineRunning
                             playerPlaying:backendRes.playerPlaying
                         sessionGeneration:expectedSessionGen
                    interruptionGeneration:startInterruptionGen
                         clearInterruption:wasInterrupted
                          errorDescription:recovered ? nil : backendRes.errorDescription];

    VLLog(recovered ? LOG_I : LOG_E, "media.audio.playback", @"audio.recovery.finished",
          @"Audio backend recovery %@: session=%llu backend=%@ reason=%@ clearedInterruption=%d running=%d playing=%d err=%@",
          recovered ? @"succeeded" : @"failed",
          (unsigned long long)expectedSessionGen,
          [VLAudioPlaybackStateTracker backendName:snap.activeBackend],
          reason,
          (wasInterrupted && recovered) ? 1 : 0,
          backendRes.engineRunning ? 1 : 0,
          backendRes.playerPlaying ? 1 : 0,
          recovered ? @"none" : (backendRes.errorDescription ?: @"unknown"));
}

- (void)handleInterruptionBeganForSessionGeneration:(uint64_t)expectedSessionGen {
    if (![_tracker markInterruptionBeganForSessionGeneration:expectedSessionGen]) {
        return;
    }
    VLAudioPlaybackSnapshot *markedSnap = [_tracker currentSnapshot];
    uint64_t beganInterruptionGen = markedSnap.interruptionGeneration;
    [self runOnControlQueueAsync:^{
        VLAudioPlaybackSnapshot *snap = [self->_tracker currentSnapshot];
        if (!snap.sessionActive || snap.sessionGeneration != expectedSessionGen ||
            snap.interruptionGeneration != beganInterruptionGen || !snap.audioSessionInterrupted) {
            return;
        }
        [self->_driver stopBackendForInterruption:snap.activeBackend];
    }];
}

- (void)handleInterruptionEndedForSessionGeneration:(uint64_t)expectedSessionGen
                                       shouldResume:(BOOL)shouldResume {
    [self runOnControlQueueAsync:^{
        VLAudioPlaybackSnapshot *snap = [self->_tracker currentSnapshot];
        if (!snap.sessionActive || snap.sessionGeneration != expectedSessionGen) {
            return;
        }
        VLLog(LOG_D, "media.audio.playback", @"audio.interruption.ended_probing",
              @"Probing AudioSession activation after interruption ended: session=%llu shouldResume=%d",
              (unsigned long long)expectedSessionGen, shouldResume ? 1 : 0);
        [self requestRecoveryForReason:@"interruption_ended"
                     sessionGeneration:expectedSessionGen
                          forceRebuild:YES
               reconfigureAudioSession:YES
                    forceBypassBackoff:YES
                allowInterruptionProbe:YES];
    }];
}

- (void)handleMediaServicesResetForSessionGeneration:(uint64_t)expectedSessionGen {
    [self requestRecoveryForReason:@"media_services_reset"
                 sessionGeneration:expectedSessionGen
                      forceRebuild:YES
           reconfigureAudioSession:YES
                forceBypassBackoff:YES
            allowInterruptionProbe:YES];
}

- (void)handlePlaybackConfigurationChangeForReason:(NSString *)reason
                                 sessionGeneration:(uint64_t)expectedSessionGen
                                    isConfigChange:(BOOL)isConfigChange {
    VLAudioPlaybackSnapshot *snap = [_tracker currentSnapshot];
    if (!snap.sessionActive || snap.sessionGeneration != expectedSessionGen || snap.audioSessionInterrupted) {
        return;
    }
    BOOL engineRunning = NO;
    BOOL playerPlaying = NO;
    BOOL healthy = [_driver isBackendHealthy:snap.activeBackend
                               engineRunning:&engineRunning
                               playerPlaying:&playerPlaying];
    if (!isConfigChange && snap.backendReady && snap.audioSessionActive && healthy) {
        return;
    }
    [self requestRecoveryForReason:reason
                 sessionGeneration:expectedSessionGen
                      forceRebuild:!snap.audioSessionActive
           reconfigureAudioSession:!snap.audioSessionActive
                forceBypassBackoff:YES
            allowInterruptionProbe:NO];
}

- (void)waitForPendingControlOperations {
    [self runOnControlQueueSync:^{}];
}

@end

static VLAudioPlaybackController *SharedAudioPlaybackController(void) {
    static VLAudioPlaybackController *controller;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        EnsureAudioControlQueue();
        VLDefaultAudioPlaybackSystemDriver *driver = [[VLDefaultAudioPlaybackSystemDriver alloc] init];
        controller = [[VLAudioPlaybackController alloc] initWithTracker:[VLAudioPlaybackStateTracker sharedTracker]
                                                                 driver:driver
                                                           controlQueue:audioControlQueue];
    });
    return controller;
}

static void RequestAudioPlaybackRecovery(NSString *reason,
                                         uint64_t expectedSessionGen,
                                         BOOL forceRebuild,
                                         BOOL reconfigureAudioSession,
                                         BOOL forceBypassBackoff) {
    BOOL allowProbe = [VLAudioPlaybackController reasonAllowsInterruptionRecoveryProbe:reason];
    [SharedAudioPlaybackController() requestRecoveryForReason:reason
                                            sessionGeneration:expectedSessionGen
                                                 forceRebuild:forceRebuild
                                      reconfigureAudioSession:reconfigureAudioSession
                                           forceBypassBackoff:forceBypassBackoff
                                       allowInterruptionProbe:allowProbe];
}

int ArInit(int audioConfiguration, POPUS_MULTISTREAM_CONFIGURATION opusConfig, void* context, int flags)
{
    __block int initResult = 0;
    RunOnAudioControlQueueSync(^{
        int err = 0;
        VLAudioPlaybackStateTracker *tracker = [VLAudioPlaybackStateTracker sharedTracker];
        VLAudioPlaybackController *controller = SharedAudioPlaybackController();
        DataManager *dataMan = [[DataManager alloc] init];
        TemporarySettings *tempSettings = [dataMan getSettings];
        [Connection setAudioBufferLimitMs:tempSettings.audioBufferLimitMs.intValue];

        uint64_t sessionGen = [tracker beginSessionWithSampleRate:opusConfig->sampleRate
                                                     channelCount:opusConfig->channelCount];
        VLAudioPlaybackBackend selectedBackend = [tracker currentSnapshot].activeBackend;

        audioConfig = *opusConfig;
        audioFrameSize = opusConfig->samplesPerFrame * (int)sizeof(float) * opusConfig->channelCount;
        audioBuffer = calloc(1, (size_t)audioFrameSize);
        if (audioBuffer == NULL) {
            VLLog(LOG_E, "media.audio.playback", @"audio.init.buffer_alloc_failed",
                  @"Failed to allocate audio frame buffer (%d bytes, session=%llu)",
                  audioFrameSize, (unsigned long long)sessionGen);
            [tracker endSession];
            initResult = -1;
            return;
        }

        opusDecoder = opus_multistream_decoder_create(opusConfig->sampleRate,
                                                      opusConfig->channelCount,
                                                      opusConfig->streams,
                                                      opusConfig->coupledStreams,
                                                      opusConfig->mapping,
                                                      &err);
        if (opusDecoder == NULL) {
            VLLog(LOG_E, "media.audio.playback", @"audio.init.opus_failed",
                  @"Failed to create Opus multistream decoder: err=%d session=%llu",
                  err, (unsigned long long)sessionGen);
            free(audioBuffer);
            audioBuffer = NULL;
            [tracker endSession];
            initResult = -1;
            return;
        }

        // Exclusive backend ownership & AudioSession consistency enforced by VLAudioPlaybackController.
        BOOL sessionActive = NO;
        NSString *initErrDesc = nil;
        BOOL started = [controller initializeSessionOnControlQueueWithSampleRate:audioConfig.sampleRate
                                                                    channelCount:audioConfig.channelCount
                                                               sessionGeneration:sessionGen
                                                                outSessionActive:&sessionActive
                                                             outErrorDescription:&initErrDesc];
        VLLog(started ? LOG_I : LOG_E, "media.audio.playback", @"audio.session.initialized",
              @"Audio session initialized: session=%llu backend=%@ ready=%d sessionActive=%d rate=%d ch=%d config=0x%x err=%@",
              (unsigned long long)sessionGen,
              [VLAudioPlaybackStateTracker backendName:selectedBackend],
              started ? 1 : 0, sessionActive ? 1 : 0,
              audioConfig.sampleRate, audioConfig.channelCount, audioConfiguration,
              started ? @"none" : (initErrDesc ?: @"unknown"));

        if (!started) {
            if (selectedBackend == VLAudioPlaybackBackendSDL && sessionActive) {
                TeardownSDLBackendOnControlQueue();
                opus_multistream_decoder_destroy(opusDecoder);
                opusDecoder = NULL;
                free(audioBuffer);
                audioBuffer = NULL;
                [tracker endSession];
                initResult = -1;
                return;
            }
            // Keep the stream alive and schedule a bounded retry in case AudioSession
            // activation/start failed transiently (e.g. Siri/Control Center at stream launch).
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), audioControlQueue, ^{
                VLAudioPlaybackSnapshot *snap = [tracker currentSnapshot];
                if (snap.sessionActive && snap.sessionGeneration == sessionGen && !snap.backendReady && !snap.audioSessionInterrupted) {
                    RequestAudioPlaybackRecovery(@"init_retry", sessionGen, YES, YES, YES);
                }
            });
        }
        initResult = 0;
    });
    return initResult;
}

void ArCleanup(void)
{
    RunOnAudioControlQueueSync(^{
        VLAudioPlaybackSnapshot *finalSnap = [[VLAudioPlaybackStateTracker sharedTracker] endSession];
        EmitAggregatedAudioTelemetry(finalSnap, @"audio.session.cleanup");

        TeardownAVAudioEngineOnControlQueue();
        TeardownSDLBackendOnControlQueue();

        if (opusDecoder != NULL) {
            opus_multistream_decoder_destroy(opusDecoder);
            opusDecoder = NULL;
        }

        if (audioBuffer != NULL) {
            free(audioBuffer);
            audioBuffer = NULL;
        }
    });
}

+ (void)setVolume:(float)linearVolume{
    if (linearVolume <= 0.0f) linearVolume = 0.0f;
    if (linearVolume >= 1.0f) linearVolume = 1.0f;
    CGFloat exponent = 2.5;
    atomic_store_explicit(&volume, powf(linearVolume, (float)exponent), memory_order_relaxed);
}

+ (void)setAudioBufferLimitMs:(int)milliseconds {
    [VLAudioPlaybackStateTracker sharedTracker].audioBufferLimitMs = milliseconds;
}

+ (bool)muteInBackground {
    return atomic_load_explicit(&muteInBackground, memory_order_relaxed);
}

+ (void)setMuteInBackground:(bool)mute {
    atomic_store_explicit(&muteInBackground, mute, memory_order_relaxed);
}

+ (bool)useSystemAudioEngine {
    return [VLAudioPlaybackStateTracker sharedTracker].configuredUseSystemAudioEngine ? true : false;
}

+ (void)setUseSystemAudioEngine:(bool)useSysAudioEngine {
    [VLAudioPlaybackStateTracker sharedTracker].configuredUseSystemAudioEngine = useSysAudioEngine ? YES : NO;
}

+ (bool)useDualSenseAuthoredPCM {
    return useDualSenseAuthoredPCM;
}

+ (void)setuseDualSenseAuthoredPCM:(bool)use {
    useDualSenseAuthoredPCM = use;
}

+ (VLAudioPlaybackSnapshot *)currentAudioPlaybackSnapshot {
    return [[VLAudioPlaybackStateTracker sharedTracker] currentSnapshot];
}

+ (void)logSysAudioPlaybackLatency {
    VLAudioPlaybackSnapshot *snap = [[VLAudioPlaybackStateTracker sharedTracker] currentSnapshot];
    EmitAggregatedAudioTelemetry(snap, @"audio.playback.snapshot");
}

#if TARGET_OS_TV
+ (BOOL)resumeSysAudioPlaybackBeforeMicWithError:(NSError **)error {
    __block BOOL started = NO;
    __block NSError *localError = nil;
    RunOnAudioControlQueueSync(^{
        VLAudioPlaybackStateTracker *tracker = [VLAudioPlaybackStateTracker sharedTracker];
        VLAudioPlaybackSnapshot *snap = [tracker currentSnapshot];
        if (snap.activeBackend != VLAudioPlaybackBackendAVAudioEngine) {
            started = YES;
            return;
        }
        AVAudioEngine *curEngine = nil;
        AVAudioPlayerNode *curPlayer = nil;
        os_unfair_lock_lock(&audioResourcesLock);
        curEngine = audioEngine;
        curPlayer = audioPlayerNode;
        os_unfair_lock_unlock(&audioResourcesLock);

        if (!snap.sessionActive || !curEngine || !curPlayer || audioBuffer == NULL || snap.audioSessionInterrupted) {
            localError = [NSError errorWithDomain:@"TVAudio" code:1
                                         userInfo:@{NSLocalizedDescriptionKey: @"Playback is not ready for microphone startup"}];
            started = NO;
            return;
        }
        if (curEngine.isRunning && curPlayer.isPlaying) {
            started = YES;
            return;
        }
        [curPlayer stop];
        [tracker advancePlaybackGeneration];
        started = curEngine.isRunning || [curEngine startAndReturnError:&localError];
        if (started) {
            [curPlayer play];
        }
        BOOL running = started && curEngine.isRunning;
        BOOL playing = running && curPlayer.isPlaying;
        started = running && playing;
        [tracker markBackendStartResult:started
                          engineRunning:running
                          playerPlaying:playing
                      sessionGeneration:snap.sessionGeneration
                       errorDescription:started ? nil : localError.localizedDescription];
    });
    if (error && localError) *error = localError;
    return started;
}
#endif

+ (void)resetSysAudioPlaybackCooldown {
    [[VLAudioPlaybackStateTracker sharedTracker] resetNormalBackpressureCooldown];
}

+ (void)ensureAudioPlaybackActiveForReason:(NSString *)reason {
    [SharedAudioPlaybackController() ensureAudioPlaybackActiveForReason:reason ?: @"ensure_active"];
}

+ (void)resetSysAudioPlayback {
    VLAudioPlaybackSnapshot *snap = [[VLAudioPlaybackStateTracker sharedTracker] currentSnapshot];
    if (!snap.sessionActive) {
        return;
    }
    [SharedAudioPlaybackController() requestRecoveryForReason:@"explicit_reset"
                                            sessionGeneration:snap.sessionGeneration
                                                 forceRebuild:YES
                                      reconfigureAudioSession:YES
                                           forceBypassBackoff:NO
                                       allowInterruptionProbe:YES];
}

void ArDecodeAndPlaySample(char* sampleData, int sampleLength)
{
    VLAudioPlaybackStateTracker *tracker = [VLAudioPlaybackStateTracker sharedTracker];
    CFTimeInterval now = CACurrentMediaTime();

    if (appDidEnterBackgroundWithoutPip && atomic_load_explicit(&muteInBackground, memory_order_relaxed)) {
        [tracker recordDroppedPacketForReason:VLAudioMuteReasonBackgroundMuted isPendingLimit:NO];
        VLAudioPlaybackSnapshot *snap = [tracker takeTelemetrySnapshotIfDueAt:now force:NO minIntervalSeconds:2.0];
        if (snap) EmitAggregatedAudioTelemetry(snap, @"audio.playback.telemetry");
        return;
    }

    // Don't queue if there's already more than 30 ms of audio data waiting
    // in Moonlight's audio queue.
    if (LiGetPendingAudioDuration() > 30) {
        [tracker recordDroppedPacketForReason:VLAudioMuteReasonNone isPendingLimit:YES];
        VLAudioPlaybackSnapshot *snap = [tracker takeTelemetrySnapshotIfDueAt:now force:NO minIntervalSeconds:2.0];
        if (snap) EmitAggregatedAudioTelemetry(snap, @"audio.playback.telemetry");
        return;
    }

    if (opusDecoder == NULL || audioBuffer == NULL) {
        [tracker recordDroppedPacketForReason:VLAudioMuteReasonBackendUnready isPendingLimit:NO];
        return;
    }

    int decodeLen = opus_multistream_decode_float(opusDecoder,
                                                  (unsigned char*)sampleData,
                                                  sampleLength,
                                                  (float*)audioBuffer,
                                                  audioConfig.samplesPerFrame,
                                                  0);

    if (decodeLen <= 0) {
        [tracker recordPacketReceivedWithDecodeLength:decodeLen pcmPeak:0.0f];
        VLLogRateLimited(LOG_W, "media.audio.playback", @"audio.opus.decode_failed", @"audio.opus.err", 2.0,
                         @"Opus multistream decode failed: code=%d sampleLength=%d", decodeLen, sampleLength);
        return;
    }

    float *fbuf = (float *)audioBuffer;
    float currentVolume = atomic_load_explicit(&volume, memory_order_relaxed);
    VLAudioPlaybackSnapshot *modeSnap = [tracker currentSnapshot];
    VLAudioPlaybackBackend activeBackend = modeSnap.activeBackend;

    if (activeBackend == VLAudioPlaybackBackendAVAudioEngine) {
        AVAudioEngine *engine = nil;
        AVAudioPlayerNode *player = nil;
        AVAudioFormat *format = nil;
        os_unfair_lock_lock(&audioResourcesLock);
        engine = audioEngine;
        player = audioPlayerNode;
        format = audioFormat;
        os_unfair_lock_unlock(&audioResourcesLock);

        BOOL engineRunning = (engine != nil && engine.isRunning);
        BOOL playerPlaying = (player != nil && player.isPlaying);
        uint64_t playbackGen = 0;
        uint64_t sessionGen = 0;
        VLAudioMuteReason muteReason = VLAudioMuteReasonNone;
        AVAudioFrameCount frameCount = (AVAudioFrameCount)decodeLen;

        // Compute PCM peak before buffer decision so diagnostics observe incoming host signal
        // even when playback is stalled or muted.
        float peak = 0.0f;
        int totalSamples = decodeLen * audioConfig.channelCount;
        for (int i = 0; i < totalSamples; i++) {
            float a = fabsf(fbuf[i]);
            if (a > peak) peak = a;
        }
        [tracker recordPacketReceivedWithDecodeLength:decodeLen pcmPeak:peak];

        VLAudioSubmitAction action = [tracker evaluateAVAudioEngineSubmitWithFrames:frameCount
                                                                      engineRunning:engineRunning
                                                                      playerPlaying:playerPlaying
                                                                       inBackground:PublicUtils.appDidEnterBackground
                                                                                now:now
                                                              outPlaybackGeneration:&playbackGen
                                                               outSessionGeneration:&sessionGen
                                                                      outMuteReason:&muteReason];

        if (action == VLAudioSubmitActionSchedule && player != nil && format != nil) {
            AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:frameCount];
            if (buffer != nil) {
                buffer.frameLength = frameCount;
                for (int ch = 0; ch < audioConfig.channelCount; ch++) {
                    float *dst = buffer.floatChannelData[ch];
                    for (int i = 0; i < decodeLen; i++) {
                        dst[i] = fbuf[i * audioConfig.channelCount + ch] * currentVolume;
                    }
                }
                @try {
                    [player scheduleBuffer:buffer
                    completionCallbackType:AVAudioPlayerNodeCompletionDataRendered
                         completionHandler:^(__unused AVAudioPlayerNodeCompletionCallbackType callbackType) {
                        [tracker recordBufferRenderedWithFrames:frameCount
                                              sessionGeneration:sessionGen
                                             playbackGeneration:playbackGen
                                                            now:CACurrentMediaTime()];
                    }];
                } @catch (NSException *exception) {
                    [tracker recordBufferRenderedWithFrames:frameCount
                                          sessionGeneration:sessionGen
                                         playbackGeneration:playbackGen
                                                        now:now];
                    VLLogRateLimited(LOG_W, "media.audio.playback", @"audio.engine.schedule_exception", @"audio.sched_exc", 2.0,
                                     @"AVAudioPlayerNode scheduleBuffer exception: session=%llu name=%@ reason=%@",
                                     (unsigned long long)sessionGen, exception.name, exception.reason);
                    RequestAudioPlaybackRecovery(@"schedule_exception", sessionGen, YES, YES, NO);
                }
            }
        } else if (action == VLAudioSubmitActionDropAndRecoverStall) {
            RequestAudioPlaybackRecovery(@"buffer_stall", sessionGen, YES, YES, NO);
        } else if (action == VLAudioSubmitActionDropAndRecoverEngine) {
            NSString *reason = (muteReason == VLAudioMuteReasonInitFailed) ? @"init_not_ready" : @"engine_stopped";
            RequestAudioPlaybackRecovery(reason, sessionGen, muteReason == VLAudioMuteReasonInitFailed, YES, NO);
        }
    } else if (activeBackend == VLAudioPlaybackBackendSDL) {
        float peak = 0.0f;
        int totalSamples = decodeLen * audioConfig.channelCount;
        for (int i = 0; i < totalSamples; i++) {
            float s = fbuf[i];
            float a = fabsf(s);
            if (a > peak) peak = a;
            if (currentVolume != 1.0f) {
                fbuf[i] = s * currentVolume;
            }
        }
        [tracker recordPacketReceivedWithDecodeLength:decodeLen pcmPeak:peak];

        SDL_AudioDeviceID dev = 0;
        os_unfair_lock_lock(&audioResourcesLock);
        dev = audioDevice;
        os_unfair_lock_unlock(&audioResourcesLock);

        BOOL isPlaying = (dev != 0 && SDL_GetAudioDeviceStatus(dev) == SDL_AUDIO_PLAYING);
        uint32_t queuedBytes = (dev != 0) ? SDL_GetQueuedAudioSize(dev) : 0;
        BOOL shouldDrop = NO;
        BOOL needsRecover = NO;
        VLAudioMuteReason muteReason = VLAudioMuteReasonNone;

        BOOL canQueue = [tracker recordSDLQueueStateWithQueuedBytes:queuedBytes
                                                          frameSize:audioFrameSize
                                                          isPlaying:isPlaying
                                                                now:now
                                                      outShouldDrop:&shouldDrop
                                                    outNeedsRecover:&needsRecover
                                                      outMuteReason:&muteReason];
        if (canQueue && dev != 0) {
            if (SDL_QueueAudio(dev, audioBuffer, (Uint32)(sizeof(float) * (size_t)totalSamples)) < 0) {
                VLLogRateLimited(LOG_E, "media.audio.playback", @"audio.sdl.queue_failed", @"audio.sdl.queue_err", 2.0,
                                 @"Failed to queue SDL audio sample: %s", SDL_GetError());
            }
        } else if (needsRecover) {
            NSString *reason = (muteReason == VLAudioMuteReasonBufferStall) ? @"sdl_buffer_stall" : @"sdl_not_playing";
            RequestAudioPlaybackRecovery(reason, modeSnap.sessionGeneration, muteReason == VLAudioMuteReasonBufferStall, YES, NO);
        }
    } else {
        [tracker recordDroppedPacketForReason:VLAudioMuteReasonBackendUnready isPendingLimit:NO];
    }

    VLAudioPlaybackSnapshot *telemetrySnap = [tracker takeTelemetrySnapshotIfDueAt:now force:NO minIntervalSeconds:2.0];
    if (telemetrySnap) {
        EmitAggregatedAudioTelemetry(telemetrySnap, @"audio.playback.telemetry");
    }
}

void ClStageStarting(int stage)
{
    [_callbacks stageStarting:LiGetStageName(stage)];
}

void ClStageComplete(int stage)
{
    [_callbacks stageComplete:LiGetStageName(stage)];
}

void ClStageFailed(int stage, int errorCode)
{
    [_callbacks stageFailed:LiGetStageName(stage) withError:errorCode portTestFlags:LiGetPortFlagsFromStage(stage)];
}

void ClConnectionStarted(void)
{
#if !TARGET_OS_TV
    [activeClipboardSession start];
#endif
    [_callbacks connectionStarted];
}

void ClConnectionTerminated(int errorCode)
{
#if !TARGET_OS_TV
    // Queue clipboard/UI cleanup without delaying the stream's termination callback.
    [activeClipboardSession stopWithCompletion:nil];
#endif
    [_callbacks connectionTerminated: errorCode];
}

void ClLogMessage(const char* format, ...)
{
    va_list va;
    va_start(va, format);
    vl_log_moonlight_c_vprintf(format, va);
    va_end(va);
}

void ClRumble(unsigned short controllerNumber, unsigned short lowFreqMotor, unsigned short highFreqMotor)
{
    [_callbacks rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

void ClConnectionStatusUpdate(int status)
{
    [_callbacks connectionStatusUpdate:status];
}

void ClSetHdrMode(bool enabled)
{
    [renderer setHdrMode:enabled];
    [_callbacks setHdrMode:enabled];
}

void ClRumbleTriggers(uint16_t controllerNumber, uint16_t leftTriggerMotor, uint16_t rightTriggerMotor)
{
    [_callbacks rumbleTriggers:controllerNumber leftTrigger:leftTriggerMotor rightTrigger:rightTriggerMotor];
}

void ClSetMotionEventState(uint16_t controllerNumber, uint8_t motionType, uint16_t reportRateHz)
{
    [_callbacks setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

void ClSetControllerLED(uint16_t controllerNumber, uint8_t r, uint8_t g, uint8_t b)
{
    [_callbacks setControllerLed:controllerNumber r:r g:g b:b];
}

void ClSetAdaptiveTriggers(uint16_t controllerNumber, uint8_t eventFlags,
                           uint8_t typeLeft, uint8_t typeRight,
                           uint8_t* left, uint8_t* right)
{
    [_callbacks setAdaptiveTriggers:controllerNumber
                         eventFlags:eventFlags
                           typeLeft:typeLeft
                          typeRight:typeRight
                               left:left
                              right:right];
}

void ClDs5HapticsPcm(const LI_DS5_HAPTICS_PCM_FRAME* frame)
{
    if (frame == NULL || frame->pcmData == NULL) {
        return;
    }

    // common-c owns pcmData only for this callback, so copy before returning.
    NSData* pcmData = [NSData dataWithBytes:frame->pcmData length:frame->pcmDataLength];
    [ControllerUtil enqueueDualSenseHapticsPCMWithControllerNumber:frame->controllerNumber
                                                             flags:frame->flags
                                                    sequenceNumber:frame->sequenceNumber
                                                presentationTimeUs:frame->presentationTimeUs
                                                        frameCount:frame->frameCount
                                                           pcmData:pcmData];
}

void ClDs5HapticsIrV2(const LI_DS5_HAPTICS_IR_FRAME_V2* frame)
{
    if (frame == NULL) {
        return;
    }

    [ControllerUtil enqueueDualSenseHapticsIRV2WithControllerNumber:frame->controllerNumber
                                                              flags:frame->flags
                                               sourceSequenceNumber:frame->sourceSequenceNumber
                                                        timestampUs:frame->timestampUs
                                                   sourceFrameCount:frame->sourceFrameCount
                                                            leftRms:frame->lanes[0].rmsAmplitude
                                                           leftPeak:frame->lanes[0].peakAmplitude
                                                      leftTransient:frame->lanes[0].transientStrength
                                                       leftLowRatio:frame->lanes[0].lowBandRatio
                                                    leftZeroCrossHz:frame->lanes[0].zeroCrossingRateHz
                                                           rightRms:frame->lanes[1].rmsAmplitude
                                                          rightPeak:frame->lanes[1].peakAmplitude
                                                     rightTransient:frame->lanes[1].transientStrength
                                                      rightLowRatio:frame->lanes[1].lowBandRatio
                                                   rightZeroCrossHz:frame->lanes[1].zeroCrossingRateHz
                                                    laneCorrelation:frame->laneCorrelation];
}

-(void) terminate
{
    atomic_store_explicit(&_audioPlaybackTerminated, true, memory_order_release);
    // Interrupt any action blocking LiStartConnection(). This is
    // thread-safe and done outside initLock on purpose, since we
    // won't be able to acquire it if LiStartConnection is in
    // progress.
    LiInterruptConnection();
#if !TARGET_OS_TV
    if (_directUSBVideoChannel) {
        [self cancel];
    }
#endif
    uint64_t terminatedSessionGen = [[VLAudioPlaybackStateTracker sharedTracker] currentSnapshot].sessionGeneration;
    [[VLAudioPlaybackStateTracker sharedTracker] advancePlaybackGeneration];
    RunOnAudioControlQueueAsync(^{
        VLAudioPlaybackSnapshot *snap = [[VLAudioPlaybackStateTracker sharedTracker] currentSnapshot];
        if (snap.sessionGeneration != terminatedSessionGen) {
            return;
        }
        AVAudioEngine *curEngine = nil;
        AVAudioPlayerNode *curPlayer = nil;
        SDL_AudioDeviceID curDev = 0;
        os_unfair_lock_lock(&audioResourcesLock);
        curEngine = audioEngine;
        curPlayer = audioPlayerNode;
        curDev = audioDevice;
        os_unfair_lock_unlock(&audioResourcesLock);
        if (curPlayer) [curPlayer stop];
        if (curEngine) [curEngine stop];
        if (curDev != 0) SDL_PauseAudioDevice(curDev, 1);
    });
    [ControllerUtil stopAllDualSenseHaptics];
    [[NSNotificationCenter defaultCenter] removeObserver:self];

    // We dispatch this async to get out because this can be invoked
    // on a thread inside common and we don't want to deadlock. It also avoids
    // blocking on the caller's thread waiting to acquire initLock.
    dispatch_block_t finishNativeTeardown = ^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
            [initLock lock];
            LiStopConnection();
#if !TARGET_OS_TV
            // The read callback borrows its Swift context until common-c joins the receive thread.
            [self->_directUSBVideoChannel close];
#endif
            [initLock unlock];
        });
    };
#if !TARGET_OS_TV
    if (_clipboardSession) {
        // Run cleanup on main without blocking this callback thread. Only
        // schedule common-c destruction once clipboard senders have stopped.
        [_clipboardSession stopWithCompletion:finishNativeTeardown];
    } else {
        finishNativeTeardown();
    }
#else
    finishNativeTeardown();
#endif
}

- (void)handlePlaybackConfigurationChange:(NSNotification *)notification {
    if (atomic_load_explicit(&_audioPlaybackTerminated, memory_order_acquire)) {
        return;
    }
    VLAudioPlaybackStateTracker *tracker = [VLAudioPlaybackStateTracker sharedTracker];
    VLAudioPlaybackSnapshot *initialSnap = [tracker currentSnapshot];
    if (!initialSnap.sessionActive) {
        return;
    }

    AVAudioEngine *curEngine = nil;
    os_unfair_lock_lock(&audioResourcesLock);
    curEngine = audioEngine;
    os_unfair_lock_unlock(&audioResourcesLock);

    BOOL isConfigChange = [notification.name isEqualToString:AVAudioEngineConfigurationChangeNotification];
    if (isConfigChange && (initialSnap.activeBackend != VLAudioPlaybackBackendAVAudioEngine || notification.object != curEngine)) {
        return;
    }

    NSUInteger routeReason = 0;
    if ([notification.name isEqualToString:AVAudioSessionRouteChangeNotification]) {
        routeReason = [notification.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
        AVAudioSession *session = [AVAudioSession sharedInstance];
        NSString *routes = FormatAudioRouteOutputs(session);
        [tracker recordAudioSessionStateWithActive:initialSnap.audioSessionActive
                                          category:session.category
                                              mode:session.mode
                                      outputRoutes:routes
                                  errorDescription:nil];
        VLLog(LOG_I, "media.audio.playback", @"audio.route.changed",
              @"AudioSession route changed: session=%llu backend=%@ routeReason=%lu category=%@ mode=%@ routes=%@",
              (unsigned long long)initialSnap.sessionGeneration,
              [VLAudioPlaybackStateTracker backendName:initialSnap.activeBackend],
              (unsigned long)routeReason,
              session.category, session.mode, routes);
    } else if (isConfigChange) {
        VLLog(LOG_I, "media.audio.playback", @"audio.engine.config_changed",
              @"AVAudioEngine configuration changed: session=%llu running=%d",
              (unsigned long long)initialSnap.sessionGeneration,
              curEngine.isRunning ? 1 : 0);
    }

    uint64_t expectedSessionGen = initialSnap.sessionGeneration;
    __weak Connection *weakSelf = self;
    NSString *reason = isConfigChange
        ? @"engine_config_change"
        : [NSString stringWithFormat:@"route_change_%lu", (unsigned long)routeReason];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), audioControlQueue, ^{
        Connection *strongSelf = weakSelf;
        if (!strongSelf || atomic_load_explicit(&strongSelf->_audioPlaybackTerminated, memory_order_acquire)) {
            return;
        }
        [SharedAudioPlaybackController() handlePlaybackConfigurationChangeForReason:reason
                                                                  sessionGeneration:expectedSessionGen
                                                                     isConfigChange:isConfigChange];
    });
}

- (void)handleMediaServicesReset:(NSNotification *)notification {
    if (atomic_load_explicit(&_audioPlaybackTerminated, memory_order_acquire)) {
        return;
    }
    VLAudioPlaybackSnapshot *snap = [[VLAudioPlaybackStateTracker sharedTracker] currentSnapshot];
    if (!snap.sessionActive) {
        return;
    }
    VLLog(LOG_W, "media.audio.playback", @"audio.media_services.reset",
          @"AVAudioSessionMediaServicesWereResetNotification received: session=%llu backend=%@",
          (unsigned long long)snap.sessionGeneration,
          [VLAudioPlaybackStateTracker backendName:snap.activeBackend]);
    [SharedAudioPlaybackController() handleMediaServicesResetForSessionGeneration:snap.sessionGeneration];
}

- (void)handleAudioSessionInterruption:(NSNotification *)notification {
    if (atomic_load_explicit(&_audioPlaybackTerminated, memory_order_acquire)) {
        return;
    }
    NSDictionary *info = notification.userInfo;
    AVAudioSessionInterruptionType type =
        [info[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
    VLAudioPlaybackStateTracker *tracker = [VLAudioPlaybackStateTracker sharedTracker];
    VLAudioPlaybackSnapshot *initialSnap = [tracker currentSnapshot];
    if (!initialSnap.sessionActive) {
        return;
    }
    uint64_t expectedSessionGen = initialSnap.sessionGeneration;

    switch (type) {
        case AVAudioSessionInterruptionTypeBegan: {
            VLLog(LOG_I, "media.audio.playback", @"audio.interruption.began",
                  @"AudioSession interruption began: session=%llu backend=%@",
                  (unsigned long long)expectedSessionGen,
                  [VLAudioPlaybackStateTracker backendName:initialSnap.activeBackend]);
            [SharedAudioPlaybackController() handleInterruptionBeganForSessionGeneration:expectedSessionGen];
            break;
        }
        case AVAudioSessionInterruptionTypeEnded: {
            AVAudioSessionInterruptionOptions options =
                [info[AVAudioSessionInterruptionOptionKey] unsignedIntegerValue];
            BOOL shouldResume = (options & AVAudioSessionInterruptionOptionShouldResume) != 0;
            VLLog(LOG_I, "media.audio.playback", @"audio.interruption.ended",
                  @"AudioSession interruption ended: session=%llu backend=%@ shouldResume=%d",
                  (unsigned long long)expectedSessionGen,
                  [VLAudioPlaybackStateTracker backendName:initialSnap.activeBackend],
                  shouldResume ? 1 : 0);
            [SharedAudioPlaybackController() handleInterruptionEndedForSessionGeneration:expectedSessionGen
                                                                            shouldResume:shouldResume];
            break;
        }
        default:
            break;
    }
}

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks
{
    self = [super init];
#if !TARGET_OS_TV
    _directUSBVideoChannel = config.directUSBVideoChannel;
    _clipboardSession = [[FoundationClipboardSession alloc] initWithConfig:config];
#endif

    // Use a lock to ensure that only one thread is initializing
    // or deinitializing a connection at a time.
    if (initLock == nil) {
        initLock = [[NSLock alloc] init];
    }
    
    if (videoStatsLock == nil) {
        videoStatsLock = [[NSLock alloc] init];
    }
    
    NSString *rawAddress = [Utils addressPortStringToAddress:config.host];
    strncpy(_hostString,
            [rawAddress cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_hostString) - 1);
    strncpy(_appVersionString,
            [config.appVersion cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_appVersionString) - 1);
    if (config.gfeVersion != nil) {
        strncpy(_gfeVersionString,
                [config.gfeVersion cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_gfeVersionString) - 1);
    }
    if (config.rtspSessionUrl != nil) {
        strncpy(_rtspSessionUrl,
                [config.rtspSessionUrl cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_rtspSessionUrl) - 1);
    }

    LiInitializeServerInformation(&_serverInfo);
    _serverInfo.address = _hostString;
    _serverInfo.serverInfoAppVersion = _appVersionString;
    if (config.gfeVersion != nil) {
        _serverInfo.serverInfoGfeVersion = _gfeVersionString;
    }
    if (config.rtspSessionUrl != nil) {
        _serverInfo.rtspSessionUrl = _rtspSessionUrl;
    }
    _serverInfo.serverCodecModeSupport = config.serverCodecModeSupport;

    renderer = myRenderer;
    _callbacks = callbacks;

    LiInitializeStreamConfiguration(&_streamConfig);
    _streamConfig.colorSpace = COLORSPACE_REC_709;
    _streamConfig.colorRange = config.fullColorRange ? 1 : 0;
    fullColorRange = config.fullColorRange;
    _streamConfig.width = config.width;
    _streamConfig.height = config.height;
    _streamConfig.fps = config.frameRate;
    _streamConfig.bitrate = config.bitRate;
    _streamConfig.supportedVideoFormats = config.supportedVideoFormats;
    _streamConfig.audioConfiguration = config.audioConfiguration;
    // Negotiate the channel for in-session push-to-talk; local capture remains opt-in.
    _streamConfig.redirectMic = true;
    [Connection setVolume:config.localVolume];
    
    // Since we require iOS 12 or above, we're guaranteed to be running
    // on a 64-bit device with ARMv8 crypto instructions, so we don't
    // need to check for that here.
    _streamConfig.encryptionFlags = ENCFLG_ALL;
    
    if (config.usesUSBStreamTunnel) {
        _streamConfig.streamingRemotely = STREAM_CFG_LOCAL;
        _streamConfig.packetSize = 1392;
    }
    else if ([Utils isActiveNetworkVPN]) {
        // Force remote streaming mode when a VPN is connected
        _streamConfig.streamingRemotely = STREAM_CFG_REMOTE;
        _streamConfig.packetSize = 1024;
    }
    else {
        // Detect remote streaming automatically based on the IP address of the target
        _streamConfig.streamingRemotely = STREAM_CFG_AUTO;
        _streamConfig.packetSize = 1392;
    }

    memcpy(_streamConfig.remoteInputAesKey, [config.riKey bytes], [config.riKey length]);
    memset(_streamConfig.remoteInputAesIv, 0, 16);
    int riKeyId = htonl(config.riKeyId);
    memcpy(_streamConfig.remoteInputAesIv, &riKeyId, sizeof(riKeyId));

    LiInitializeVideoCallbacks(&_drCallbacks);
    _drCallbacks.setup = DrDecoderSetup;
    _drCallbacks.cleanup = DrCleanup;
    // Use pull renderer for legacy and off frame pacing, direct submit for queue-based frame pacing
    DataManager* dataMan = [[DataManager alloc] init];
    FramePacingMode framePacingMode = [[dataMan getSettings].framePacingMode integerValue];
    if (framePacingMode == FramePacingModeLegacy || framePacingMode == FramePacingModeOff) {
        _drCallbacks.capabilities = CAPABILITY_PULL_RENDERER |
                                    CAPABILITY_REFERENCE_FRAME_INVALIDATION_HEVC |
                                    CAPABILITY_REFERENCE_FRAME_INVALIDATION_AV1;
        _drCallbacks.submitDecodeUnit = NULL;
    } else {
        _drCallbacks.capabilities = CAPABILITY_DIRECT_SUBMIT |
                                    CAPABILITY_REFERENCE_FRAME_INVALIDATION_HEVC |
                                    CAPABILITY_REFERENCE_FRAME_INVALIDATION_AV1;
        _drCallbacks.submitDecodeUnit = DrSubmitDecodeUnit;
    }

    LiInitializeAudioCallbacks(&_arCallbacks);
    _arCallbacks.init = ArInit;
    _arCallbacks.cleanup = ArCleanup;
    _arCallbacks.decodeAndPlaySample = ArDecodeAndPlaySample;
    _arCallbacks.capabilities = CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION;

    LiInitializeConnectionCallbacks(&_clCallbacks);
    _clCallbacks.stageStarting = ClStageStarting;
    _clCallbacks.stageComplete = ClStageComplete;
    _clCallbacks.stageFailed = ClStageFailed;
    _clCallbacks.connectionStarted = ClConnectionStarted;
#if !TARGET_OS_TV
    _clCallbacks.clipboardData = ClClipboardData;
#endif
    _clCallbacks.connectionTerminated = ClConnectionTerminated;
    // Always wire Moonlight Common C log callback so runtime diagnostics work in Release builds
    // (vl_log_moonlight_c_vprintf performs pre-format level gating on the hot path).
    _clCallbacks.logMessage = ClLogMessage;
    _clCallbacks.rumble = ClRumble;
    _clCallbacks.connectionStatusUpdate = ClConnectionStatusUpdate;
    _clCallbacks.setHdrMode = ClSetHdrMode;
    _clCallbacks.rumbleTriggers = ClRumbleTriggers;
    _clCallbacks.setMotionEventState = ClSetMotionEventState;
    _clCallbacks.setControllerLED = ClSetControllerLED;
    _clCallbacks.setAdaptiveTriggers = ClSetAdaptiveTriggers;
    useDualSenseAuthoredPCM = (config.emulatedControllerType == ControllerEmulationPsEnhancedHaptic
                               && ControllerUtil.hasDualSenseController) || config.hapticEngine == HapticEnginePreferenceRumbleDevice;
    if (useDualSenseAuthoredPCM) {
        _clCallbacks.ds5HapticsPcm = ClDs5HapticsPcm;
        // _clCallbacks.ds5HapticsIrV2 = ClDs5HapticsIrV2;
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
           selector:@selector(handleAudioSessionInterruption:)
               name:AVAudioSessionInterruptionNotification
             object:nil];
    for (NSNotificationName name in @[AVAudioEngineConfigurationChangeNotification, AVAudioSessionRouteChangeNotification]) {
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handlePlaybackConfigurationChange:)
                                                     name:name
                                                   object:nil];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self
           selector:@selector(handleMediaServicesReset:)
               name:AVAudioSessionMediaServicesWereResetNotification
             object:nil];
    
    return self;
}

-(void) main
{
    [initLock lock];
#if !TARGET_OS_TV
    activeClipboardSession = _clipboardSession;
    if (_directUSBVideoChannel) {
        LI_VIDEO_TRANSPORT transport = [_directUSBVideoChannel videoTransport];
        if (self.cancelled ||
            LiStartConnectionWithVideoTransport(&_serverInfo, &_streamConfig, &_clCallbacks, &_drCallbacks,
                                               &_arCallbacks, NULL, 0, NULL, 0, &transport) != 0) {
            [_directUSBVideoChannel close];
        }
        [initLock unlock];
        return;
    }
#endif
    LiStartConnection(&_serverInfo,
                      &_streamConfig,
                      &_clCallbacks,
                      &_drCallbacks,
                      &_arCallbacks,
                      NULL, 0,
                      NULL, 0);
    [initLock unlock];
}

@end
