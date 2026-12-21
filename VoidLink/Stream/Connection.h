//
//  Connection.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//
//  Modified by True砖家 since 2025.9
//  Copyright © 2025 True砖家 on Bilibili. All rights reserved.
//


#import "ConnectionCallbacks.h"
#import "VideoDecoderRenderer.h"
#import "StreamConfiguration.h"
#import "BandwidthTracker.h"
#import "Plot.h"
#import <AVFoundation/AVFoundation.h>

#define CONN_TEST_SERVER "www.baidu.com"

typedef NS_ENUM(NSInteger, VLAudioPlaybackBackend) {
    VLAudioPlaybackBackendNone = 0,
    VLAudioPlaybackBackendAVAudioEngine = 1,
    VLAudioPlaybackBackendSDL = 2
};

typedef NS_ENUM(NSInteger, VLAudioMuteReason) {
    VLAudioMuteReasonNone = 0,
    VLAudioMuteReasonBackgroundMuted = 1,
    VLAudioMuteReasonInterrupted = 2,
    VLAudioMuteReasonInitFailed = 3,
    VLAudioMuteReasonEngineStopped = 4,
    VLAudioMuteReasonBackpressure = 5,
    VLAudioMuteReasonBufferStall = 6,
    VLAudioMuteReasonSDLNotPlaying = 7,
    VLAudioMuteReasonBackendUnready = 8
};

typedef NS_ENUM(NSInteger, VLAudioSubmitAction) {
    VLAudioSubmitActionSchedule = 0,
    VLAudioSubmitActionDropBackpressure = 1,
    VLAudioSubmitActionDropAndRecoverStall = 2,
    VLAudioSubmitActionDropAndRecoverEngine = 3,
    VLAudioSubmitActionDropInactive = 4
};

NS_ASSUME_NONNULL_BEGIN

@interface VLAudioPlaybackSnapshot : NSObject
@property (nonatomic, assign) uint64_t sessionGeneration;
@property (nonatomic, assign) uint64_t playbackGeneration;
@property (nonatomic, assign) uint64_t interruptionGeneration;
@property (nonatomic, assign) VLAudioPlaybackBackend activeBackend;
@property (nonatomic, assign) BOOL configuredUseSystemAudioEngine;
@property (nonatomic, assign) BOOL sessionActive;
@property (nonatomic, assign) BOOL backendReady;
@property (nonatomic, assign) BOOL engineRunning;
@property (nonatomic, assign) BOOL playerPlaying;
@property (nonatomic, assign) BOOL audioSessionActive;
@property (nonatomic, assign) BOOL audioSessionInterrupted;
@property (nonatomic, assign) BOOL backpressureActive;
@property (nonatomic, assign) int sampleRate;
@property (nonatomic, assign) int channelCount;
@property (nonatomic, assign) int64_t queuedFrames;
@property (nonatomic, assign) double queuedMs;
@property (nonatomic, assign) uint64_t packetsReceived;
@property (nonatomic, assign) uint64_t opusDecodeSucceeded;
@property (nonatomic, assign) uint64_t opusDecodeFailed;
@property (nonatomic, assign) uint64_t renderedBuffers;
@property (nonatomic, assign) uint64_t renderedFrames;
@property (nonatomic, assign) uint64_t droppedBuffersTotal;
@property (nonatomic, assign) uint64_t droppedByBackpressure;
@property (nonatomic, assign) uint64_t droppedByInactiveBackend;
@property (nonatomic, assign) uint64_t droppedByPendingLimit;
@property (nonatomic, assign) uint64_t droppedByMutedBackground;
@property (nonatomic, assign) float pcmPeak;
@property (nonatomic, assign) double backpressureDurationMs;
@property (nonatomic, assign) VLAudioMuteReason muteReason;
@property (nonatomic, assign) uint32_t recoveryAttempts;
@property (nonatomic, assign) uint32_t recoverySuccesses;
@property (nonatomic, assign) uint32_t recoveryFailures;
@property (nonatomic, copy) NSString *lastRecoveryReason;
@property (nonatomic, copy) NSString *audioSessionCategory;
@property (nonatomic, copy) NSString *audioSessionMode;
@property (nonatomic, copy) NSString *audioSessionOutputRoutes;
@property (nonatomic, copy, nullable) NSString *lastErrorDescription;
@end

/// Thread-safe playback state machine shared by Connection and unit tests.
@interface VLAudioPlaybackStateTracker : NSObject

+ (instancetype)sharedTracker;
+ (NSString *)backendName:(VLAudioPlaybackBackend)backend;
+ (NSString *)muteReasonName:(VLAudioMuteReason)reason;

@property (nonatomic, assign) BOOL configuredUseSystemAudioEngine;
@property (nonatomic, assign) int audioBufferLimitMs;
@property (nonatomic, assign) double backpressureCooldownSeconds;
@property (nonatomic, assign) double stallThresholdSeconds;
@property (nonatomic, assign) double faultRecoveryMinIntervalSeconds;

- (uint64_t)beginSessionWithSampleRate:(int)sampleRate channelCount:(int)channelCount;
- (VLAudioPlaybackSnapshot *)endSession;
- (uint64_t)advancePlaybackGeneration;
- (void)resetNormalBackpressureCooldown;

- (void)recordAudioSessionStateWithActive:(BOOL)active
                                 category:(NSString *)category
                                     mode:(NSString *)mode
                             outputRoutes:(NSString *)outputRoutes
                         errorDescription:(nullable NSString *)errorDescription;

- (BOOL)markBackendStartResult:(BOOL)started
                 engineRunning:(BOOL)engineRunning
                 playerPlaying:(BOOL)playerPlaying
             sessionGeneration:(uint64_t)sessionGen
              errorDescription:(nullable NSString *)errorDescription;

- (BOOL)markBackendStartResult:(BOOL)started
            audioSessionActive:(BOOL)audioSessionActive
                 engineRunning:(BOOL)engineRunning
                 playerPlaying:(BOOL)playerPlaying
             sessionGeneration:(uint64_t)sessionGen
              errorDescription:(nullable NSString *)errorDescription;

- (BOOL)markInterruptionBeganForSessionGeneration:(uint64_t)sessionGen;
- (BOOL)markInterruptionEndedForSessionGeneration:(uint64_t)sessionGen;

- (VLAudioSubmitAction)evaluateAVAudioEngineSubmitWithFrames:(AVAudioFrameCount)frameCount
                                               engineRunning:(BOOL)engineRunning
                                               playerPlaying:(BOOL)playerPlaying
                                                inBackground:(BOOL)inBackground
                                                         now:(CFTimeInterval)now
                                       outPlaybackGeneration:(uint64_t *)outPlaybackGen
                                        outSessionGeneration:(uint64_t *)outSessionGen
                                               outMuteReason:(VLAudioMuteReason *)outMuteReason;

- (BOOL)recordBufferRenderedWithFrames:(AVAudioFrameCount)frameCount
                     sessionGeneration:(uint64_t)sessionGen
                    playbackGeneration:(uint64_t)playbackGen
                                   now:(CFTimeInterval)now;

- (BOOL)tryBeginFaultRecoveryForReason:(NSString *)reason
                     sessionGeneration:(uint64_t)sessionGen
                                   now:(CFTimeInterval)now
                                 force:(BOOL)force;

- (BOOL)finishFaultRecoverySucceeded:(BOOL)succeeded
                       engineRunning:(BOOL)engineRunning
                       playerPlaying:(BOOL)playerPlaying
                   sessionGeneration:(uint64_t)sessionGen
                    errorDescription:(nullable NSString *)errorDescription;

- (BOOL)finishFaultRecoverySucceeded:(BOOL)succeeded
                  audioSessionActive:(BOOL)audioSessionActive
                       engineRunning:(BOOL)engineRunning
                       playerPlaying:(BOOL)playerPlaying
                   sessionGeneration:(uint64_t)sessionGen
              interruptionGeneration:(uint64_t)interruptionGen
                   clearInterruption:(BOOL)clearInterruption
                    errorDescription:(nullable NSString *)errorDescription;

- (void)recordPacketReceivedWithDecodeLength:(int)decodeLen pcmPeak:(float)pcmPeak;
- (void)recordDroppedPacketForReason:(VLAudioMuteReason)reason isPendingLimit:(BOOL)isPendingLimit;
- (BOOL)recordSDLQueueStateWithQueuedBytes:(uint32_t)queuedBytes
                                 frameSize:(int)frameSize
                                 isPlaying:(BOOL)isPlaying
                                       now:(CFTimeInterval)now
                             outShouldDrop:(BOOL *)outShouldDrop
                           outNeedsRecover:(BOOL *)outNeedsRecover
                             outMuteReason:(VLAudioMuteReason *)outMuteReason;

- (nullable VLAudioPlaybackSnapshot *)takeTelemetrySnapshotIfDueAt:(CFTimeInterval)now
                                                             force:(BOOL)force
                                              minIntervalSeconds:(double)minInterval;
- (VLAudioPlaybackSnapshot *)currentSnapshot;

@end

@interface VLAudioSessionActivationResult : NSObject
@property (nonatomic, assign) BOOL active;
@property (nonatomic, copy) NSString *category;
@property (nonatomic, copy) NSString *mode;
@property (nonatomic, copy) NSString *outputRoutes;
@property (nonatomic, copy, nullable) NSString *errorDescription;
@end

@interface VLAudioBackendExecutionResult : NSObject
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL engineRunning;
@property (nonatomic, assign) BOOL playerPlaying;
@property (nonatomic, copy, nullable) NSString *errorDescription;
@end

@protocol VLAudioPlaybackSystemDriver <NSObject>
- (VLAudioSessionActivationResult *)configureAndActivateAudioSession:(BOOL)configureCategory;
- (BOOL)isBackendHealthy:(VLAudioPlaybackBackend)backend
           engineRunning:(BOOL *)outEngineRunning
           playerPlaying:(BOOL *)outPlayerPlaying;
- (VLAudioBackendExecutionResult *)restartOrRebuildBackend:(VLAudioPlaybackBackend)backend
                                                sampleRate:(int)sampleRate
                                              channelCount:(int)channelCount
                                         sessionGeneration:(uint64_t)sessionGen
                                              forceRebuild:(BOOL)forceRebuild;
- (void)stopBackendForInterruption:(VLAudioPlaybackBackend)backend;
@end

/// Serialized audio playback recovery and lifecycle controller shared by Connection and unit tests.
@interface VLAudioPlaybackController : NSObject

@property (nonatomic, strong, readonly) VLAudioPlaybackStateTracker *tracker;
@property (nonatomic, strong, readonly) id<VLAudioPlaybackSystemDriver> driver;
@property (nonatomic, strong, readonly) dispatch_queue_t controlQueue;

+ (BOOL)reasonAllowsInterruptionRecoveryProbe:(nullable NSString *)reason;

- (instancetype)initWithTracker:(VLAudioPlaybackStateTracker *)tracker
                         driver:(id<VLAudioPlaybackSystemDriver>)driver
                   controlQueue:(nullable dispatch_queue_t)controlQueue;

- (BOOL)initializeSessionOnControlQueueWithSampleRate:(int)sampleRate
                                         channelCount:(int)channelCount
                                    sessionGeneration:(uint64_t)sessionGen
                                     outSessionActive:(nullable BOOL *)outSessionActive
                                  outErrorDescription:(NSString * _Nullable * _Nullable)outErrorDescription;

- (void)ensureAudioPlaybackActiveForReason:(NSString *)reason;

- (void)requestRecoveryForReason:(NSString *)reason
               sessionGeneration:(uint64_t)expectedSessionGen
                    forceRebuild:(BOOL)forceRebuild
         reconfigureAudioSession:(BOOL)reconfigureAudioSession
              forceBypassBackoff:(BOOL)forceBypassBackoff
          allowInterruptionProbe:(BOOL)allowInterruptionProbe;

- (void)handleInterruptionBeganForSessionGeneration:(uint64_t)expectedSessionGen;
- (void)handleInterruptionEndedForSessionGeneration:(uint64_t)expectedSessionGen
                                       shouldResume:(BOOL)shouldResume;
- (void)handleMediaServicesResetForSessionGeneration:(uint64_t)expectedSessionGen;
- (void)handlePlaybackConfigurationChangeForReason:(NSString *)reason
                                 sessionGeneration:(uint64_t)expectedSessionGen
                                    isConfigChange:(BOOL)isConfigChange;
- (void)waitForPendingControlOperations;

@end

NS_ASSUME_NONNULL_END

@interface Connection : NSOperation <NSStreamDelegate>
@property (class, nonatomic, assign) bool muteInBackground;
@property (class, nonatomic, assign) bool useSystemAudioEngine;
@property (class, nonatomic, assign) bool useDualSenseHapticsIrV2;

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks;
-(void) terminate;
-(void) main;
-(BandwidthTracker *) getBwTracker;
-(BOOL) getVideoStats:(video_stats_t*)stats;
-(NSString*) getActiveCodecName;

+ (void)setVolume:(float)newVolume;
+ (void)setAudioBufferLimitMs:(int)milliseconds;
+ (void)resetSysAudioPlayback;
+ (void)resetSysAudioPlaybackCooldown;
+ (void)ensureAudioPlaybackActiveForReason:(NSString *)reason;
+ (void)logSysAudioPlaybackLatency;
+ (VLAudioPlaybackSnapshot *)currentAudioPlaybackSnapshot;
#if TARGET_OS_TV
+ (BOOL)resumeSysAudioPlaybackBeforeMicWithError:(NSError **)error;
#endif

+ (bool)useDualSenseAuthoredPCM;
+ (void)setuseDualSenseAuthoredPCM:(bool)use;


@end
