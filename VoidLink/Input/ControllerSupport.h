//
//  ControllerSupport.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamConfiguration.h"
#import "VoidController.h"

@class OnScreenControls;
@class OSCProfile;

NS_ASSUME_NONNULL_BEGIN

/// Unified launch & runtime virtual/physical gamepad eligibility and mask snapshot.
@interface VLGamepadLaunchConfiguration : NSObject
@property (nonatomic, assign, readonly) int gamepadMask;
@property (nonatomic, assign, readonly) uint16_t physicalGamepadMask;
@property (nonatomic, assign, readonly) BOOL virtualGamepadEnabled;
@property (nonatomic, assign, readonly) int virtualPlayerIndex;
@property (nonatomic, assign, readonly) int physicalGamepadCount;
@property (nonatomic, assign, readonly) BOOL multiController;
@property (nonatomic, assign, readonly) NSInteger oscLevel;
@property (nonatomic, assign, readonly) int effectiveTouchMode;
@property (nonatomic, assign, readonly) BOOL hasKeyboardOrMouse;
@property (nonatomic, copy, readonly) NSString *profileName;
@property (nonatomic, copy, readonly) NSString *deviceIdiom;
@property (nonatomic, copy, readonly) NSString *virtualEnableReasons;
@end

NS_ASSUME_NONNULL_END

@protocol ControllerSupportDelegate <NSObject>

- (void)gamepadPresenceChanged;
- (void)mousePresenceChanged;
- (void)mouseConnected;
- (void)keyboardConnected;
- (void)streamExitRequested;
- (void)controllerArrivalWithPlayerIndex:(int8_t)index;

@end

@interface ControllerSupport : NSObject

@property (readonly) bool shallDisableGyroHotSwitch;
@property (nonatomic, assign, readonly) uint64_t instanceId;
@property (nonatomic, assign, readonly) BOOL oscEnabled;
@property (nonatomic, assign, readonly) BOOL connectionEstablishedFlag;
@property (nonatomic, strong, readonly, nullable) VLGamepadLaunchConfiguration *lastResolvedLaunchConfig;
@property (nonatomic, assign, readonly) int lastArrivalResult;
@property (nonatomic, assign, readonly) int lastSendResult;
@property (nonatomic, assign, readonly) uint16_t lastSentActiveGamepadMask;
@property (nonatomic, assign, readonly) short lastSentPlayerIndex;

+(nullable ControllerSupport*) sharedInstance;
+(BOOL)hasKeyboardOrMouse;

-(id) initWithConfig:(StreamConfiguration*)streamConfig delegate:(id<ControllerSupportDelegate>)delegate;
-(void) connectionEstablished;

-(void) initAutoOnScreenControlMode:(OnScreenControls*)osc;
-(void) cleanup;
-(VoidController*) getOscController;

-(void) updateLeftStick:(VoidController*)controller x:(short)x y:(short)y;
-(void) updateRightStick:(VoidController*)controller x:(short)x y:(short)y;

-(void) updateLeftTrigger:(VoidController*)controller left:(unsigned char)left;
-(void) updateRightTrigger:(VoidController*)controller right:(unsigned char)right;
-(void) updateTriggers:(VoidController*)controller left:(unsigned char)left right:(unsigned char)right;

-(void) updateButtonFlags:(VoidController*)controller flags:(int)flags;
-(void) setButtonFlag:(VoidController*)controller flags:(int)flags;
-(void) clearButtonFlag:(VoidController*)controller flags:(int)flags;

-(void) updateFinished:(VoidController*)controller;

-(void) rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor;
-(void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger;
-(void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz;
-(void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b;
-(void) setAdaptiveTriggers:(uint16_t)controllerNumber eventFlags:(uint8_t)eventFlags
                    typeLeft:(uint8_t)typeLeft typeRight:(uint8_t)typeRight
                        left:(const uint8_t*)left right:(const uint8_t*)right;
-(void) renderDualSenseHaptics:(uint16_t)controllerNumber
                 leftAmplitude:(float)leftAmplitude
                 leftSharpness:(float)leftSharpness
                 leftTransient:(float)leftTransient
                rightAmplitude:(float)rightAmplitude
                rightSharpness:(float)rightSharpness
                rightTransient:(float)rightTransient
                   delaySeconds:(double)delaySeconds;
-(BOOL) hasDualSenseController:(uint16_t)controllerNumber;
-(void) renderDeviceDualSenseHaptics:(uint16_t)controllerNumber
                        leftAmplitude:(float)leftAmplitude
                        leftSharpness:(float)leftSharpness
                        leftTransient:(float)leftTransient
                       rightAmplitude:(float)rightAmplitude
                       rightSharpness:(float)rightSharpness
                       rightTransient:(float)rightTransient
                          delaySeconds:(double)delaySeconds;
-(void) cancelScheduledDualSenseHaptics;
-(void) updateTimerStateForOsc;

-(uint16_t) getActiveGamepadMask;

+(nonnull VLGamepadLaunchConfiguration *)resolveGamepadConfigurationWithMultiController:(BOOL)multiController
                                                                  emulatedControllerType:(int)emulatedControllerType
                                                                                gyroMode:(int)gyroMode
                                                                                oscLevel:(NSInteger)oscLevel
                                                                       settingsTouchMode:(int)settingsTouchMode
                                                                                 profile:(nullable OSCProfile *)profile
                                                                          defaultProfile:(nullable OSCProfile *)defaultProfile
                                                                    physicalGamepadCount:(int)physicalGamepadCount
                                                                      hasKeyboardOrMouse:(BOOL)hasKeyboardOrMouse
                                                                                  isTVOS:(BOOL)isTVOS
                                                                             deviceIdiom:(nonnull NSString *)deviceIdiom;

+(nonnull VLGamepadLaunchConfiguration *)resolveCurrentGamepadConfigurationForStreamConfig:(nonnull StreamConfiguration *)streamConfig;
+(int) getConnectedGamepadMask:(StreamConfiguration*)streamConfig;

-(NSUInteger) getConnectedGamepadCount;

-(void)updateControllerSupport:(StreamConfiguration*)streamConfig delegate:(id<ControllerSupportDelegate>)delegate;

-(void) reinitiatePrimaryController;
-(void)sendNavigationButtonPress;

@end
