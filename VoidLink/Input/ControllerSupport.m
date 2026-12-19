//
//  ControllerSupport.m
//  Moonlight
//
//  Created by Cameron Gutman on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//
//  Modified by True砖家 since 2024.6.16
//  Copyright © 2024 True砖家 @ Bilibili. All rights reserved.
//

#import "ControllerSupport.h"
#import "OnScreenControls.h"
#import "VoidController.h"
#import "VoidLink-Swift.h"

#import "AppDelegate.h"
#import "TemporaryHost.h"
#import "TemporaryApp.h"
#include "Limelight.h"
#include <stdatomic.h>

@import GameController;
#if !TARGET_OS_TV
    @import CoreMotion;
#endif
@import AudioToolbox;

// This is an SDK check, not just a runtime availability check: Xcode 26.6
// must never parse references to CMBodyIdentifiable or deviceMotionBody.
#if TARGET_OS_IOS && !TARGET_OS_MACCATALYST && __has_include(<CoreMotion/CMBody.h>) && defined(__IPHONE_27_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_27_0
#define VL_HAS_DEVICE_MOTION_BODY 1
#else
#define VL_HAS_DEVICE_MOTION_BODY 0
#endif

static const double MOUSE_SPEED_DIVISOR = 1.25;
static __weak ControllerSupport *VLSharedControllerSupport = nil;
static _Atomic uint64_t sNextControllerSupportInstanceId = 1;

@interface ControllerSupport()

@property (assign,nonatomic) bool shallDisableGyroHotSwitch;
@property (nonatomic, assign, readwrite) uint64_t instanceId;
@property (nonatomic, assign, readwrite) int lastArrivalResult;
@property (nonatomic, assign, readwrite) int lastSendResult;
@property (nonatomic, assign, readwrite) uint16_t lastSentActiveGamepadMask;
@property (nonatomic, assign, readwrite) short lastSentPlayerIndex;

@end


@interface VLGamepadLaunchConfiguration ()
@property (nonatomic, assign, readwrite) int gamepadMask;
@property (nonatomic, assign, readwrite) uint16_t physicalGamepadMask;
@property (nonatomic, assign, readwrite) BOOL virtualGamepadEnabled;
@property (nonatomic, assign, readwrite) int virtualPlayerIndex;
@property (nonatomic, assign, readwrite) int physicalGamepadCount;
@property (nonatomic, assign, readwrite) BOOL multiController;
@property (nonatomic, assign, readwrite) NSInteger oscLevel;
@property (nonatomic, assign, readwrite) int effectiveTouchMode;
@property (nonatomic, assign, readwrite) BOOL hasKeyboardOrMouse;
@property (nonatomic, copy, readwrite) NSString *profileName;
@property (nonatomic, copy, readwrite) NSString *deviceIdiom;
@property (nonatomic, copy, readwrite) NSString *virtualEnableReasons;
@end

@implementation VLGamepadLaunchConfiguration
@end

@implementation ControllerSupport {
    id _controllerConnectObserver;
    id _controllerDisconnectObserver;
    id _mouseConnectObserver;
    id _mouseDisconnectObserver;
    id _keyboardConnectObserver;
    id _keyboardDisconnectObserver;
    
    NSLock *_controllerStreamLock;
    NSMutableDictionary *_voidControllers;
    StreamConfiguration* _streamConfig;
    __weak id<ControllerSupportDelegate> _delegate;
    
    float accumulatedDeltaX;
    float accumulatedDeltaY;
    float accumulatedScrollX;
    float accumulatedScrollY;
    
    bool _controllerNavigationEnabled;

    float stickMaxOffset;
    float _leftStickMinOffset;
    float _rightStickMinOffset;

    OnScreenControls *_osc;
    VoidController *_oscController;
    TemporarySettings* tempSettings;
    OSCProfile* oscProfile;
    OSCProfilesManager* oscProfileMan;
#if !TARGET_OS_TV
    GameSirG8MFiRumbler *_gameSirG8MFiRumbler;
    KishiV3ProXLRumbler *_kishiRumbler;
#endif

#define EMULATING_SELECT     0x1
#define EMULATING_SPECIAL    0x2
    
    bool _oscEnabled;
    BOOL _connectionEstablished;
    VLGamepadLaunchConfiguration *_lastResolvedLaunchConfig;
    char _controllerNumbers;
    bool _multiController;
    bool _swapABXYButtons;
    int _gyroMode;
    CGFloat _gyroSensitivity;
    bool _captureMouse;
    
    bool _controllerGyroSwitchEnabled;
    bool _gyroEnabledFlag; // bool flag for both DS4 gyro & VL motion control
    int _controllerGyroSwitchToggle;
    int _controllerGyroSwitchHold;
    bool _reverseHoldButton;
    bool _controllerGyroSwitchTogglePressed;
    bool _controllerGyroSwitchHoldPressed;
    ControllerGyroSwitchMode _gyroSwitchMode;

    uint64_t _authoredHapticsGeneration;

    __weak MotionHandler* motionHandler;
#if !TARGET_OS_TV
    BOOL _isFoldable;
    BOOL _usesViewDeviceMotion;
    NSTimeInterval _deviceMotionPreviousTimestamp;
#endif
}

+(ControllerSupport*) sharedInstance
{
    return VLSharedControllerSupport;
}

// UPDATE_BUTTON_FLAG(controller, flag, pressed)
#define UPDATE_BUTTON_FLAG(controller, x, y) \
((y) ? [self setButtonFlag:controller flags:x] : [self clearButtonFlag:controller flags:x])

#define MAX_MAGNITUDE(x, y) (abs(x) > abs(y) ? (x) : (y))

-(void) applyPhysicalControllerRumble:(VoidController*)controller lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor
{
#if !TARGET_OS_TV
    switch (controller.hardware) {
        case ControllerHardwareRazerKishi:
            [_kishiRumbler setLowFrequencyMotor:lowFreqMotor highFrequencyMotor:highFreqMotor];
            return;
        case ControllerHardwareG8PlusMFi:
            [_gameSirG8MFiRumbler setLowFrequencyMotor:lowFreqMotor highFrequencyMotor:highFreqMotor];
            return;
        default:
            break;
    }
#endif

    [controller.lowFreqMotor setMotorAmplitude:lowFreqMotor];
    [controller.highFreqMotor setMotorAmplitude:highFreqMotor];
}

-(void) rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor
{
    VoidController* voidController = [_voidControllers objectForKey:[NSNumber numberWithInteger:controllerNumber]];
    
    HapticEnginePreference preference = tempSettings.hapticEngine.intValue;
        
    if (voidController == nil && controllerNumber == 0 && _oscEnabled) {
        // no physical controller connected:
        if(preference != HapticEnginePreferenceRumbleOff){
            [_oscController.lowFreqMotor setMotorAmplitude:lowFreqMotor];
            [_oscController.highFreqMotor setMotorAmplitude:highFreqMotor];
        }
    }
    
    if (voidController == nil) {
        // No connected controller for this player
        return;
    }

    VLLogRateLimited(LOG_T, "input.haptics", @"haptics.rumble.request", @"haptics.rumble", 0.5,
                     @"Rumble request: controller=%hu low=%hu high=%hu preference=%ld",
                     controllerNumber,
                     lowFreqMotor,
                     highFreqMotor,
                     (long)preference);
    
    // physical controller connected:
    switch (preference) {
        case HapticEnginePreferenceAuto:
            // if controller has no haptic profile, it already falled bakc to device engine
            [self applyPhysicalControllerRumble:voidController lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
            break;
        case HapticEnginePreferenceRumbleDevice:
            [self applyPhysicalControllerRumble:voidController lowFreqMotor:0 highFreqMotor:0];
            [_oscController.lowFreqMotor setMotorAmplitude:lowFreqMotor];
            [_oscController.highFreqMotor setMotorAmplitude:highFreqMotor];
            break;
        case HapticEnginePreferenceLeftRightSwapped:
            [self applyPhysicalControllerRumble:voidController lowFreqMotor:highFreqMotor highFreqMotor:lowFreqMotor];
            break;
        case HapticEnginePreferenceRumbleOff:
            [self applyPhysicalControllerRumble:voidController lowFreqMotor:0 highFreqMotor:0];
            break;
        default:
            break;
    }
}

-(void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger
{
    VoidController* controller = [_voidControllers objectForKey:[NSNumber numberWithInteger:controllerNumber]];
    if (controller == nil && controllerNumber == 0 && _oscEnabled) {
        // TODO: Trigger rumble emulation for OSC
    }
    if (controller == nil) {
        // No connected controller for this player
        return;
    }
    [controller.leftTriggerMotor setMotorAmplitude:leftTrigger];
    [controller.rightTriggerMotor setMotorAmplitude:rightTrigger];
}

- (bool)isLandscapeNow {
    return CGRectGetWidth([[PublicUtils currentScreen]bounds]) > CGRectGetHeight([[PublicUtils currentScreen]bounds]);
}

#if !TARGET_OS_TV
- (UIView *)builtInMotionReferenceView
{
    // Use the same root streaming view as MotionHandler. Do not load a view
    // while the controller support is being created or torn down.
    if ([_delegate isKindOfClass:UIViewController.class]) {
        return ((UIViewController *)_delegate).viewIfLoaded;
    }
    return nil;
}

- (void)configureDeviceMotionForController:(VoidController *)controller
{
    if (!controller.motionManager) {
        controller.motionManager = [[CMMotionManager alloc] init];
    }
#if VL_HAS_DEVICE_MOTION_BODY
    if (@available(iOS 27.0, *)) {
        UIView *view = [self builtInMotionReferenceView];
        BOOL useViewMotion = _isFoldable && !PublicUtils.isRunningOnMacAsiPadApp && view.window != nil;
        UIView *body = useViewMotion ? view : nil;
        if (_usesViewDeviceMotion != useViewMotion || controller.motionManager.deviceMotionBody != body) {
            // A timer may have started before the streaming view entered its window.
            // Restart on a source change and wait for a fresh sample in that frame.
            _deviceMotionPreviousTimestamp = controller.motionManager.deviceMotion.timestamp;
            [controller.motionManager stopDeviceMotionUpdates];
            controller.motionManager.deviceMotionBody = body;
            _usesViewDeviceMotion = useViewMotion;
            controller.lastDeviceAccelSample = (CMAcceleration){};
            controller.lastDeviceGyroSample = (CMRotationRate){};
        }
    }
#endif
    controller.motionManager.deviceMotionUpdateInterval = 1.0 / controller.reportRateHz;
    if (controller.motionManager.isDeviceMotionAvailable && !controller.motionManager.isDeviceMotionActive) {
        [controller.motionManager startDeviceMotionUpdates];
    }
}

- (CMDeviceMotion *)deviceMotionSampleForController:(VoidController *)controller
{
    [self configureDeviceMotionForController:controller];
    CMDeviceMotion *sample = controller.motionManager.deviceMotion;
    // Ignore nil and the cached sample from before a coordinate-source change.
    return sample != nil && sample.timestamp > _deviceMotionPreviousTimestamp ? sample : nil;
}

- (UIInterfaceOrientation)currentInterfaceOrientation
{
    if (@available(iOS 13.0, *)) {
        UIWindowScene *streamScene = [self builtInMotionReferenceView].window.windowScene;
        if (streamScene.interfaceOrientation != UIInterfaceOrientationUnknown) {
            return streamScene.interfaceOrientation;
        }
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) {
                continue;
            }

            UIWindowScene *windowScene = (UIWindowScene *)scene;
            if (windowScene.activationState != UISceneActivationStateForegroundActive) {
                continue;
            }

            if (windowScene.interfaceOrientation != UIInterfaceOrientationUnknown) {
                return windowScene.interfaceOrientation;
            }
        }

        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) {
                continue;
            }

            UIWindowScene *windowScene = (UIWindowScene *)scene;
            if (windowScene.activationState == UISceneActivationStateUnattached) {
                continue;
            }

            if (windowScene.interfaceOrientation != UIInterfaceOrientationUnknown) {
                return windowScene.interfaceOrientation;
            }
        }
    }

    return UIApplication.sharedApplication.statusBarOrientation;
}
#endif

-(void)updateTimerStateForController:(VoidController* )voidController{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateTimerStateForController:voidController];
        });
        return;
    }

    if (voidController == nil || voidController.reportRateHz == 0) {
        [self stopTimerForController:voidController];
        return;
    }

    // if (@available(iOS 14.0, tvOS 14.0, *)) {
    if(_gyroMode == GyroModeOff){
        [self stopTimerForController:voidController];
        return;
    }
    if([ControllerUtil hasControllerAccelerometer:voidController.gamepad]) {
        [voidController.motionTypes addObject:@(LI_MOTION_TYPE_ACCEL)];
    }
    if (@available(iOS 14.0, tvOS 14.0, *)) if(voidController.gamepad.motion.hasRotationRate){
        [voidController.motionTypes addObject:@(LI_MOTION_TYPE_GYRO)];
    }

    for(NSNumber* motionTypeObj in voidController.motionTypes){
        uint8_t motionType = motionTypeObj.intValue;

#if !TARGET_OS_TV //tvOS has no device motion
        if(voidController == _oscController){
            //Player has no controller *or* no motion for controller 1 *or* wants to override controller 1 motion with device motion
            [self configureDeviceMotionForController:voidController];
            
            switch (motionType) {
                case LI_MOTION_TYPE_ACCEL: {
                    [voidController.accelTimer invalidate];
                    voidController.accelTimer = nil;
                    // Reset the last motion sample
                    CMAcceleration emptyDeviceAccelSample = {};
                    voidController.lastDeviceAccelSample = emptyDeviceAccelSample;
                    {VLLog(LOG_D, "input.gamepad", @"gamepad.motion.accel_timer", @"Setup device built-in accelTimer");
                        voidController.hasAccelerometer = YES;
                        voidController.accelTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / voidController.reportRateHz repeats:YES block:^(NSTimer *timer) {
                            CMDeviceMotion *motion = [self deviceMotionSampleForController:voidController];
                            if (motion == nil) { return; }
                            CMAcceleration deviceAccelSample = motion.userAcceleration;
                            // Total acceleration, using one sample in one coordinate frame.
                            deviceAccelSample.x += motion.gravity.x;
                            deviceAccelSample.y += motion.gravity.y;
                            deviceAccelSample.z += motion.gravity.z;
                            // NSLog(@"sending device accel %f", CACurrentMediaTime());

                            // View-relative data already uses upright axes. Do not rotate it again.
                            UIInterfaceOrientation interfaceOrientation = self->_usesViewDeviceMotion
                                ? UIInterfaceOrientationPortrait : [self currentInterfaceOrientation];
                            CMAcceleration mappedDeviceAccelSample = {};
                            switch (interfaceOrientation) {
                                case UIInterfaceOrientationLandscapeLeft:
                                    mappedDeviceAccelSample.x = deviceAccelSample.y * -9.80665f;
                                    mappedDeviceAccelSample.y = deviceAccelSample.z * -9.80665f;
                                    mappedDeviceAccelSample.z = deviceAccelSample.x * -9.80665f;
                                    break;
                                case UIInterfaceOrientationLandscapeRight:
                                    mappedDeviceAccelSample.x = deviceAccelSample.y * 9.80665f;
                                    mappedDeviceAccelSample.y = deviceAccelSample.z * -9.80665f;
                                    mappedDeviceAccelSample.z = deviceAccelSample.x * 9.80665f;
                                    break;
                                case UIInterfaceOrientationPortrait:
                                    mappedDeviceAccelSample.x = deviceAccelSample.x * -9.80665f;
                                    mappedDeviceAccelSample.y = deviceAccelSample.z * -9.80665f;
                                    mappedDeviceAccelSample.z = deviceAccelSample.y * 9.80665f;
                                    break;
                                case UIInterfaceOrientationPortraitUpsideDown:
                                    mappedDeviceAccelSample.x = deviceAccelSample.x * 9.80665f;
                                    mappedDeviceAccelSample.y = deviceAccelSample.z * -9.80665f;
                                    mappedDeviceAccelSample.z = deviceAccelSample.y * -9.80665f;
                                    break;
                                default:
                                    mappedDeviceAccelSample.x = deviceAccelSample.y * -9.80665f;
                                    mappedDeviceAccelSample.y = deviceAccelSample.z * -9.80665f;
                                    mappedDeviceAccelSample.z = deviceAccelSample.x * -9.80665f;
                                    break;
                            }

                            // Don't send duplicate samples after orientation remapping.
                            CMAcceleration lastDeviceAccelSample = voidController.lastDeviceAccelSample;
                            if (memcmp(&mappedDeviceAccelSample, &lastDeviceAccelSample, sizeof(mappedDeviceAccelSample)) == 0) {
                                return;
                            }
                            voidController.lastDeviceAccelSample = mappedDeviceAccelSample;
                            
                            // Convert g to m/s^2
                            LiSendControllerMotionEvent((uint8_t)voidController.controllerNumber,
                                                        LI_MOTION_TYPE_ACCEL,
                                                        mappedDeviceAccelSample.x,
                                                        mappedDeviceAccelSample.y,
                                                        mappedDeviceAccelSample.z);
                        }];}
                    break;
                }
                case LI_MOTION_TYPE_GYRO: {
                    [voidController.gyroTimer invalidate];
                    voidController.gyroTimer = nil;
                    
                    // Reset the last motion sample
                    CMRotationRate emptyDeviceGyroSample = {};
                    voidController.lastDeviceGyroSample = emptyDeviceGyroSample;
                    VLLog(LOG_D, "input.gamepad", @"gamepad.motion.gyro_timer", @"Setup device built-in gyroTimer");
                    voidController.hasGyroscope = YES;
                    voidController.gyroTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / voidController.reportRateHz repeats:YES block:^(NSTimer *timer) {
                        
                        CMDeviceMotion *motion = [self deviceMotionSampleForController:voidController];
                        if (motion == nil) { return; }
                        CMRotationRate deviceGyroSample = motion.rotationRate;
                        UIInterfaceOrientation interfaceOrientation = self->_usesViewDeviceMotion
                            ? UIInterfaceOrientationPortrait : [self currentInterfaceOrientation];
                        CMRotationRate mappedDeviceGyroSample = {};
                        switch (interfaceOrientation) {
                            case UIInterfaceOrientationLandscapeRight:
                                mappedDeviceGyroSample = (CMRotationRate){-deviceGyroSample.y, deviceGyroSample.z, -deviceGyroSample.x};
                                break;
                            case UIInterfaceOrientationPortrait:
                                mappedDeviceGyroSample = (CMRotationRate){deviceGyroSample.x, deviceGyroSample.z, -deviceGyroSample.y};
                                break;
                            case UIInterfaceOrientationPortraitUpsideDown:
                                mappedDeviceGyroSample = (CMRotationRate){-deviceGyroSample.x, deviceGyroSample.z, deviceGyroSample.y};
                                break;
                            case UIInterfaceOrientationLandscapeLeft:
                            default:
                                mappedDeviceGyroSample = (CMRotationRate){deviceGyroSample.y, deviceGyroSample.z, deviceGyroSample.x};
                                break;
                        }
                        // Convert rad/s to deg/s and include the enable state before deduplication.
                        double scale = self->_gyroEnabledFlag ? 57.2957795f * self->_gyroSensitivity : 0;
                        mappedDeviceGyroSample.x *= scale;
                        mappedDeviceGyroSample.y *= scale;
                        mappedDeviceGyroSample.z *= scale;
                        CMRotationRate lastDeviceGyroSample = voidController.lastDeviceGyroSample;
                        if (memcmp(&mappedDeviceGyroSample, &lastDeviceGyroSample, sizeof(mappedDeviceGyroSample)) == 0) {
                            return;
                        }
                        voidController.lastDeviceGyroSample = mappedDeviceGyroSample;
                        LiSendControllerMotionEvent((uint8_t)voidController.controllerNumber,
                                                    LI_MOTION_TYPE_GYRO,
                                                    mappedDeviceGyroSample.x,
                                                    mappedDeviceGyroSample.y,
                                                    mappedDeviceGyroSample.z);
                    }];
                    break;
                }
            }
        }
        else
#endif
        {
            // NSLog(@"controller obj timer update: controller timer ");
            if (@available(iOS 14.0, tvOS 14.0, *)) {
                switch (motionType) {
                    case LI_MOTION_TYPE_ACCEL:
                        [voidController.accelTimer invalidate];
                        voidController.accelTimer = nil;
                        
                        // if (voidController.reportRateHz && voidController.gamepad.motion.hasGravityAndUserAcceleration) {
                        if (voidController.reportRateHz) {
                            // Reset the last motion sample
                            GCAcceleration emptyAccelSample = {};
                            voidController.lastAccelSample = emptyAccelSample;
                            void (^setupAccelTimer)(void) = ^{
                                voidController.hasAccelerometer = YES;
                                voidController.accelTimer =
                                [NSTimer scheduledTimerWithTimeInterval:1.0 / voidController.reportRateHz
                                                                repeats:YES
                                                                  block:^(NSTimer *timer) {
                                    GCAcceleration lastAccelSample = voidController.lastAccelSample;
                                    GCAcceleration accelSample = voidController.gamepad.motion.acceleration;
                                    if (memcmp(&accelSample, &lastAccelSample, sizeof(accelSample)) == 0) {
                                        return;
                                    }
                                    // NSLog(@"sending controller accel %f", CACurrentMediaTime());
                                    
                                    voidController.lastAccelSample = accelSample;
                                    
                                    LiSendControllerMotionEvent((uint8_t)voidController.controllerNumber,
                                                                LI_MOTION_TYPE_ACCEL,
                                                                accelSample.x * -9.80665f,
                                                                accelSample.y * -9.80665f,
                                                                accelSample.z * -9.80665f);
                                }];
                            };
                            if ([NSThread isMainThread]) {
                                setupAccelTimer();
                            } else {
                                dispatch_async(dispatch_get_main_queue(), setupAccelTimer);
                            }
                        }
                        break;
                        
                    case LI_MOTION_TYPE_GYRO:
                        [voidController.gyroTimer invalidate];
                        voidController.gyroTimer = nil;
                        
                        if (voidController.reportRateHz && voidController.gamepad.motion.hasRotationRate) {
                            // Reset the last motion sample
                            GCRotationRate emptyGyroSample = {};
                            voidController.lastGyroSample = emptyGyroSample;
                            //dispatch_sync(dispatch_get_main_queue(), ^{
                            void (^setupGyroTimer)(void) = ^{
                                voidController.hasGyroscope = YES;
                                voidController.gyroTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / voidController.reportRateHz repeats:YES block:^(NSTimer *timer) {
                                    // Don't send duplicate samples
                                    GCRotationRate lastGyroSample = voidController.lastGyroSample;
                                    GCRotationRate gyroSample = voidController.gamepad.motion.rotationRate;
                                    if (memcmp(&gyroSample, &lastGyroSample, sizeof(gyroSample)) == 0) {
                                        return;
                                    }
                                    voidController.lastGyroSample = gyroSample;
                                    
                                    // Convert rad/s to deg/s
                                    // NSLog(@"sending controller gyro data, gyroSample data 00: %f, playerIndex: %ld, obj: %@",gyroSample.x, (long)voidController.gamepad.playerIndex, voidController);
                                    LiSendControllerMotionEvent((uint8_t)voidController.controllerNumber,
                                                                LI_MOTION_TYPE_GYRO,
                                                                self->_gyroEnabledFlag ? gyroSample.x * 57.2957795f * self->_gyroSensitivity : 0,
                                                                self->_gyroEnabledFlag ? gyroSample.z * 57.2957795f * self->_gyroSensitivity : 0,
                                                                self->_gyroEnabledFlag ? gyroSample.y * -57.2957795f * self->_gyroSensitivity : 0);
                                }];
                            };
                            if ([NSThread isMainThread]) setupGyroTimer();
                            else dispatch_async(dispatch_get_main_queue(), setupGyroTimer);
                        }
                        break;
                }
            }
        }
    }
    
    VLLog(LOG_D, "input.gamepad", @"gamepad.motion.controller_timer", @"Controller motion timer configured: motionTypes=%lu", (unsigned long)voidController.motionTypes.count);

    // Set the motion sensor state if they require manual activation
    [self updateSensorSateForController:voidController];
    // NSLog(@"sensor active: %d", voidController.gamepad.motion.sensorsActive);
}

- (void)updateSensorSateForController:(VoidController* )voidController{
    if (@available(iOS 14.0, *)) {
        if (voidController.gamepad.motion.sensorsRequireManualActivation) {
            if ((voidController.hasGyroscope || voidController.hasAccelerometer) && _gyroMode != GyroModeOff) {
                voidController.gamepad.motion.sensorsActive = YES;
            }
            else {
                voidController.gamepad.motion.sensorsActive = NO;
            }
        }
    }
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
        });
        return;
    }

    //if (@available(iOS 14.0, tvOS 14.0, *)) {
        VLLog(LOG_D, "input.gamepad", @"gamepad.motion.gyro_mode", @"Controller gyroMode=%ld", (long)_gyroMode);
        
        VoidController* voidController = [_voidControllers objectForKey:[NSNumber numberWithInteger:controllerNumber]];
        //using device motion
        if (voidController == nil || _gyroMode == GyroModeAlwaysDevice) {
            // No connected controller for this player, use the _oscController instead
            voidController = _oscController;
            if(!voidController.motionTypes){
                voidController.motionTypes = [[NSMutableSet alloc] init];
            }
            if (reportRateHz == 0) {
                [voidController.motionTypes removeObject:@(motionType)];
            }
            else {
                [voidController.motionTypes addObject:@(motionType)];
            }
            
            voidController.hasGyroscope = NO;
            voidController.hasAccelerometer = NO;
        }
        
        voidController.reportRateHz = reportRateHz;
        voidController.controllerNumber = controllerNumber;

        if (reportRateHz == 0) {
            [self stopTimerForController:voidController];
        }
        else if(voidController == _oscController) {
            [self updateTimerStateForController:voidController];
        }
    //}
}

-(void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    if (@available(iOS 14.0, tvOS 14.0, *)) {
        VoidController* controller = [_voidControllers objectForKey:[NSNumber numberWithInteger:controllerNumber]];
        if (controller == nil) {
            // No connected controller for this player
            return;
        }
        
        if (controller.gamepad.light == nil) {
            // No LED control supported for this controller
            return;
        }

        controller.gamepad.light.color = [[GCColor alloc] initWithRed:(r / 255.0f) green:(g / 255.0f) blue:(b / 255.0f)];
    }
}

-(void) setAdaptiveTriggers:(uint16_t)controllerNumber eventFlags:(uint8_t)eventFlags
                    typeLeft:(uint8_t)typeLeft typeRight:(uint8_t)typeRight
                        left:(const uint8_t*)left right:(const uint8_t*)right {
    // Only the flagged triggers are being programmed; the other side is stale.
    bool applyLeft = (eventFlags & DS_EFFECT_LEFT_TRIGGER) != 0;
    bool applyRight = (eventFlags & DS_EFFECT_RIGHT_TRIGGER) != 0;
    if (!applyLeft && !applyRight) {
        return;
    }

    // The callback-owned buffers are only valid for this call. Copy them before
    // dispatching to the main queue; decoding in the async block would read stale
    // data, especially for the right trigger.
    NSData *leftPayload = applyLeft ? [NSData dataWithBytes:left length:DS_EFFECT_PAYLOAD_SIZE] : nil;
    NSData *rightPayload = applyRight ? [NSData dataWithBytes:right length:DS_EFFECT_PAYLOAD_SIZE] : nil;

    dispatch_async(dispatch_get_main_queue(), ^{
        if (@available(iOS 14.5, tvOS 14.5, *)) {
            VoidController* controller = [self->_voidControllers objectForKey:@(controllerNumber)];
            if (controller == nil) {
                Log(LOG_W, @"Ignoring adaptive trigger effect for missing gamepad %u", controllerNumber);
                return;
            }

            if (![controller.gamepad.extendedGamepad isKindOfClass:[GCDualSenseGamepad class]]) {
                Log(LOG_W, @"Ignoring adaptive trigger effect for non-DualSense gamepad %u", controllerNumber);
                return;
            }

            GCDualSenseGamepad* dualSense = (GCDualSenseGamepad*)controller.gamepad.extendedGamepad;
            if (applyLeft) {
                [ControllerUtil applyAdaptiveTrigger:dualSense.leftTrigger
                                                type:typeLeft
                                             payload:leftPayload];
            }
            if (applyRight) {
                [ControllerUtil applyAdaptiveTrigger:dualSense.rightTrigger
                                                type:typeRight
                                             payload:rightPayload];
            }
        }
    });
}

-(void) renderDualSenseHaptics:(uint16_t)controllerNumber
                 leftAmplitude:(float)leftAmplitude
                 leftSharpness:(float)leftSharpness
                 leftTransient:(float)leftTransient
                rightAmplitude:(float)rightAmplitude
                rightSharpness:(float)rightSharpness
                rightTransient:(float)rightTransient
                   delaySeconds:(double)delaySeconds {
    __block uint64_t generation;
    @synchronized(self) {
        generation = _authoredHapticsGeneration;
    }
    dispatch_block_t renderBlock = ^{
        @synchronized(self) {
            if (generation != self->_authoredHapticsGeneration) {
                return;
            }
        }
        if (@available(iOS 14.5, tvOS 14.5, *)) {
            VoidController* controller = [self->_voidControllers objectForKey:@(controllerNumber)];
            if (controller == nil ||
                ![controller.gamepad.extendedGamepad isKindOfClass:[GCDualSenseGamepad class]]) {
                return;
            }

            [controller.lowFreqMotor setAuthoredAmplitude:leftAmplitude
                                                sharpness:leftSharpness
                                        transientStrength:leftTransient];
            [controller.highFreqMotor setAuthoredAmplitude:rightAmplitude
                                                 sharpness:rightSharpness
                                         transientStrength:rightTransient];
        }
    };

    if (delaySeconds > 0.0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySeconds * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), renderBlock);
    }
    else {
        dispatch_async(dispatch_get_main_queue(), renderBlock);
    }
}

-(BOOL) hasDualSenseController:(uint16_t)controllerNumber {
    __block BOOL result = NO;
    dispatch_block_t checkBlock = ^{
        if (@available(iOS 14.5, tvOS 14.5, *)) {
            VoidController* controller = [self->_voidControllers objectForKey:@(controllerNumber)];
            result = controller != nil &&
                [controller.gamepad.extendedGamepad isKindOfClass:[GCDualSenseGamepad class]];
        }
    };

    if ([NSThread isMainThread]) {
        checkBlock();
    }
    else {
        dispatch_sync(dispatch_get_main_queue(), checkBlock);
    }
    return result;
}

-(void) renderDeviceDualSenseHaptics:(uint16_t)controllerNumber
                        leftAmplitude:(float)leftAmplitude
                        leftSharpness:(float)leftSharpness
                        leftTransient:(float)leftTransient
                       rightAmplitude:(float)rightAmplitude
                       rightSharpness:(float)rightSharpness
                       rightTransient:(float)rightTransient
                          delaySeconds:(double)delaySeconds {
    __block uint64_t generation;
    @synchronized(self) {
        generation = _authoredHapticsGeneration;
    }
    dispatch_block_t renderBlock = ^{
        @synchronized(self) {
            if (generation != self->_authoredHapticsGeneration) {
                return;
            }
        }
        if (@available(iOS 14.0, tvOS 14.0, *)) {
            [self->_oscController.lowFreqMotor setAuthoredAmplitude:leftAmplitude
                                                          sharpness:leftSharpness
                                                  transientStrength:leftTransient];
            [self->_oscController.highFreqMotor setAuthoredAmplitude:rightAmplitude
                                                           sharpness:rightSharpness
                                                   transientStrength:rightTransient];
        }
    };

    if (delaySeconds > 0.0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySeconds * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), renderBlock);
    }
    else {
        dispatch_async(dispatch_get_main_queue(), renderBlock);
    }
}

-(void) cancelScheduledDualSenseHaptics {
    @synchronized(self) {
        _authoredHapticsGeneration++;
    }
}

-(void) updateLeftStick:(VoidController*)controller x:(short)x y:(short)y
{
    @synchronized(controller) {
        controller.lastLeftStickX = x;
        controller.lastLeftStickY = y;
    }
}

-(void) updateRightStick:(VoidController*)controller x:(short)x y:(short)y
{
    @synchronized(controller) {
        controller.lastRightStickX = x;
        controller.lastRightStickY = y;
    }
}

-(void) updateLeftTrigger:(VoidController*)controller left:(unsigned char)left
{
    @synchronized(controller) {
        controller.lastLeftTrigger = left;
    }
}

-(void) updateRightTrigger:(VoidController*)controller right:(unsigned char)right
{
    @synchronized(controller) {
        controller.lastRightTrigger = right;
    }
}

-(void) updateTriggers:(VoidController*) controller left:(unsigned char)left right:(unsigned char)right
{
    @synchronized(controller) {
        controller.lastLeftTrigger = left;
        controller.lastRightTrigger = right;
    }
}

-(void) handleSpecialCombosReleased:(VoidController*)controller releasedButtons:(int)releasedButtons
{
    if ((controller.emulatingButtonFlags & EMULATING_SELECT) && (releasedButtons & (LB_FLAG | PLAY_FLAG))) {
        controller.lastButtonFlags &= ~BACK_FLAG;
        controller.emulatingButtonFlags &= ~EMULATING_SELECT;
    }
    
    if (controller.emulatingButtonFlags & EMULATING_SPECIAL) {
        // If Select is emulated, we use RB+Start to emulate special, otherwise we use Start+Select
        if (controller.supportedEmulationFlags & EMULATING_SELECT) {
            if (releasedButtons & (RB_FLAG | PLAY_FLAG)) {
                controller.lastButtonFlags &= ~SPECIAL_FLAG;
                controller.emulatingButtonFlags &= ~EMULATING_SPECIAL;
            }
        }
        else {
            if (releasedButtons & (BACK_FLAG | PLAY_FLAG)) {
                controller.lastButtonFlags &= ~SPECIAL_FLAG;
                controller.emulatingButtonFlags &= ~EMULATING_SPECIAL;
            }
        }
    }
}

-(void) handleSpecialCombosPressed:(VoidController*)controller pressedButtons:(int)pressedButtons
{
    // Special button combos for select and special
    if (controller.lastButtonFlags & PLAY_FLAG) {
        // If LB and start are down, trigger select
        if (controller.lastButtonFlags & LB_FLAG) {
            if (controller.supportedEmulationFlags & EMULATING_SELECT) {
                controller.lastButtonFlags |= BACK_FLAG;
                controller.lastButtonFlags &= ~(pressedButtons & (PLAY_FLAG | LB_FLAG));
                controller.emulatingButtonFlags |= EMULATING_SELECT;
            }
        }
        else if (controller.supportedEmulationFlags & EMULATING_SPECIAL) {
            // If Select is emulated too, use RB+Start to emulate special
            if (controller.supportedEmulationFlags & EMULATING_SELECT) {
                if (controller.lastButtonFlags & RB_FLAG) {
                    controller.lastButtonFlags |= SPECIAL_FLAG;
                    controller.lastButtonFlags &= ~(pressedButtons & (PLAY_FLAG | RB_FLAG));
                    controller.emulatingButtonFlags |= EMULATING_SPECIAL;
                }
            }
            else {
                // If Select is physical, use Start+Select to emulate special
                if (controller.lastButtonFlags & BACK_FLAG) {
                    controller.lastButtonFlags |= SPECIAL_FLAG;
                    controller.lastButtonFlags &= ~(pressedButtons & (PLAY_FLAG | BACK_FLAG));
                    controller.emulatingButtonFlags |= EMULATING_SPECIAL;
                }
            }
        }
    }
}

-(void) updateButtonFlags:(VoidController*)controller flags:(int)flags
{
    @synchronized(controller) {
        controller.lastButtonFlags = flags;
        
        // This must be called before handleSpecialCombosPressed
        // because we clear the original button flags there
        int releasedButtons = (controller.lastButtonFlags ^ flags) & ~flags;
        int pressedButtons = (controller.lastButtonFlags ^ flags) & flags;
        
        [self handleSpecialCombosReleased:controller releasedButtons:releasedButtons];
        
        [self handleSpecialCombosPressed:controller pressedButtons:pressedButtons];
    }
}

-(void) setButtonFlag:(VoidController*)controller flags:(int)flags
{
    @synchronized(controller) {
        controller.lastButtonFlags |= flags;
        [self handleSpecialCombosPressed:controller pressedButtons:flags];
    }
}

-(void) clearButtonFlag:(VoidController*)controller flags:(int)flags
{
    @synchronized(controller) {
        controller.lastButtonFlags &= ~flags;
        [self handleSpecialCombosReleased:controller releasedButtons:flags];
    }
}

-(BOOL) oscEnabled
{
    return _oscEnabled ? YES : NO;
}

-(BOOL) connectionEstablishedFlag
{
    return _connectionEstablished;
}

-(VLGamepadLaunchConfiguration *) lastResolvedLaunchConfig
{
    return _lastResolvedLaunchConfig;
}

-(uint16_t) getActiveGamepadMask
{
    return (_multiController ? _controllerNumbers : 1) | (_oscEnabled ? 1 : 0);
}

-(void) updateFinished:(VoidController*)controller
{
    if (!controller) {
        VLLogRateLimited(LOG_W, "input.gamepad", @"gamepad.update.nil_controller", @"gamepad.nil_ctrl", 1.0,
                         @"Dropped gamepad update because VoidController is nil (cs=%llu)",
                         (unsigned long long)_instanceId);
        return;
    }

    BOOL exitRequested = NO;
    BOOL isVirtual = (controller == _oscController);
    
    [_controllerStreamLock lock];
    @synchronized(controller) {
        if (isVirtual && !_oscEnabled) {
            _oscEnabled = true;
            VLLog(LOG_D, "input.gamepad", @"gamepad.osc.auto_enabled",
                  @"Auto-enabled virtual OSC mask on active virtual input (cs=%llu vc=%llu multi=%d)",
                  (unsigned long long)_instanceId,
                  (unsigned long long)controller.instanceId,
                  _multiController ? 1 : 0);
        }

        // Handle Start+Select+L1+R1 gamepad quit combo
        if (controller.lastButtonFlags == (PLAY_FLAG | BACK_FLAG | LB_FLAG | RB_FLAG)) {
            controller.lastButtonFlags = 0;
            exitRequested = YES;
        }
        
        // Only send controller events if we successfully reported controller arrival
        if ([self reportControllerArrival:controller]) {
            uint32_t buttonFlags = controller.lastButtonFlags;
            uint8_t leftTrigger = controller.lastLeftTrigger;
            uint8_t rightTrigger = controller.lastRightTrigger;
            int16_t leftStickX = controller.lastLeftStickX;
            int16_t leftStickY = controller.lastLeftStickY;
            int16_t rightStickX = controller.lastRightStickX;
            int16_t rightStickY = controller.lastRightStickY;
            
            // If this is merged with another controller, combine the inputs
            if (controller.mergedWithController) {
                buttonFlags |= controller.mergedWithController.lastButtonFlags;
                leftTrigger = MAX(leftTrigger, controller.mergedWithController.lastLeftTrigger);
                rightTrigger = MAX(rightTrigger, controller.mergedWithController.lastRightTrigger);
                leftStickX = MAX_MAGNITUDE(leftStickX, controller.mergedWithController.lastLeftStickX);
                leftStickY = MAX_MAGNITUDE(leftStickY, controller.mergedWithController.lastLeftStickY);
                rightStickX = MAX_MAGNITUDE(rightStickX, controller.mergedWithController.lastRightStickX);
                rightStickY = MAX_MAGNITUDE(rightStickY, controller.mergedWithController.lastRightStickY);
            }
            
            short targetPlayerIndex = _multiController ? (short)controller.playerIndex : 0;
            uint16_t activeMask = [self getActiveGamepadMask];
            int sendResult = 0;
            BOOL didSend = NO;

            // Player 0 is always present for OSC
#if TARGET_OS_TV
            if(!PublicUtils.tvOSSoftkeyboardIsWorking) {
                sendResult = LiSendMultiControllerEvent(targetPlayerIndex, activeMask,
                                           buttonFlags, leftTrigger, rightTrigger,
                                           leftStickX, leftStickY, rightStickX, rightStickY);
                didSend = YES;
            }
#else
            sendResult = LiSendMultiControllerEvent(targetPlayerIndex, activeMask,
                                       buttonFlags, leftTrigger, rightTrigger,
                                       leftStickX, leftStickY, rightStickX, rightStickY);
            didSend = YES;
#endif
            if (didSend) {
                _lastSendResult = sendResult;
                _lastSentActiveGamepadMask = activeMask;
                _lastSentPlayerIndex = targetPlayerIndex;
                if (sendResult != 0) {
                    VLLogRateLimited(LOG_W, "input.gamepad", @"gamepad.event.send_failed", @"gamepad.send_err", 1.0,
                                     @"LiSendMultiControllerEvent failed: result=%d cs=%llu vc=%llu virtual=%d player=%d mask=0x%x buttons=0x%x lt=%u rt=%u ls=(%d,%d) rs=(%d,%d)",
                                     sendResult,
                                     (unsigned long long)_instanceId,
                                     (unsigned long long)controller.instanceId,
                                     isVirtual ? 1 : 0,
                                     (int)targetPlayerIndex,
                                     (unsigned int)activeMask,
                                     (unsigned int)buttonFlags,
                                     (unsigned int)leftTrigger,
                                     (unsigned int)rightTrigger,
                                     (int)leftStickX,
                                     (int)leftStickY,
                                     (int)rightStickX,
                                     (int)rightStickY);
                } else {
                    VLLogRateLimited(LOG_T, "input.gamepad", @"gamepad.event.sent",
                                     isVirtual ? @"gamepad.sent.virtual" : @"gamepad.sent.physical", 0.25,
                                     @"Gamepad event sent: cs=%llu vc=%llu virtual=%d player=%d mask=0x%x buttons=0x%x lt=%u rt=%u ls=(%d,%d) rs=(%d,%d) result=%d",
                                     (unsigned long long)_instanceId,
                                     (unsigned long long)controller.instanceId,
                                     isVirtual ? 1 : 0,
                                     (int)targetPlayerIndex,
                                     (unsigned int)activeMask,
                                     (unsigned int)buttonFlags,
                                     (unsigned int)leftTrigger,
                                     (unsigned int)rightTrigger,
                                     (int)leftStickX,
                                     (int)leftStickY,
                                     (int)rightStickX,
                                     (int)rightStickY,
                                     sendResult);
                }
            }
        } else {
            VLLogRateLimited(LOG_W, "input.gamepad", @"gamepad.event.arrival_blocked", @"gamepad.arrival_blk", 1.0,
                             @"Skipped gamepad event because controller arrival was not reported: cs=%llu vc=%llu virtual=%d player=%d mask=0x%x arrivalResult=%d",
                             (unsigned long long)_instanceId,
                             (unsigned long long)controller.instanceId,
                             isVirtual ? 1 : 0,
                             controller.playerIndex,
                             (unsigned int)[self getActiveGamepadMask],
                             _lastArrivalResult);
        }
    }
    [_controllerStreamLock unlock];
    
    if (exitRequested) {
        // Invoke the delegate callback on the main thread
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_delegate streamExitRequested];
        });
    }
}


- (NSString *)binaryRepresentationOfInteger:(int)number {
    NSMutableString *binaryString = [NSMutableString string];
    int numBits = sizeof(number) * 8;

    for (int i = numBits - 1; i >= 0; i--) {
        [binaryString appendString:((number >> i) & 1) ? @"1" : @"0"];
    }

    return binaryString;
}


+(BOOL) hasKeyboardOrMouse {
    if (@available(iOS 14.0, tvOS 14.0, *)) {
        return GCMouse.mice.count > 0 || GCKeyboard.coalescedKeyboard != nil;
    }
    else {
        return NO;
    }
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

-(void) unregisterControllerCallbacks:(GCController*) controller
{
    if (controller != NULL) {
        controller.controllerPausedHandler = NULL;
        
        if (controller.extendedGamepad != NULL) {
            // Re-enable system gestures on the gamepad buttons now
            if (@available(iOS 14.0, tvOS 14.0, *)) {
                for (GCControllerElement* element in controller.physicalInputProfile.allElements) {
                    element.preferredSystemGestureState = GCSystemGestureStateEnabled;
                }
            }
            
            controller.extendedGamepad.valueChangedHandler = NULL;
        }
    }
}

-(void) initializeControllerHaptics:(VoidController*) controller
{
    controller.lowFreqMotor = [HapticContext createContextForLowFreqMotor:controller.gamepad];
    controller.highFreqMotor = [HapticContext createContextForHighFreqMotor:controller.gamepad];
    controller.leftTriggerMotor = [HapticContext createContextForLeftTrigger:controller.gamepad];
    controller.rightTriggerMotor = [HapticContext createContextForRightTrigger:controller.gamepad];
}

-(void) cleanupControllerHaptics:(VoidController*) controller
{
    if (@available(iOS 14.5, tvOS 14.5, *)) {
        if ([controller.gamepad.extendedGamepad isKindOfClass:[GCDualSenseGamepad class]]) {
            GCDualSenseGamepad* dualSense = (GCDualSenseGamepad*)controller.gamepad.extendedGamepad;
            [dualSense.leftTrigger setModeOff];
            [dualSense.rightTrigger setModeOff];
        }
    }

    [controller.lowFreqMotor cleanup];
    [controller.highFreqMotor cleanup];
    [controller.leftTriggerMotor cleanup];
    [controller.rightTriggerMotor cleanup];
}

-(void) cleanupControllerMotion:(VoidController*) controller
{
    if (@available(iOS 14.0, tvOS 14.0, *)) {
        // Stop sensor sampling timers
        [controller.gyroTimer invalidate];
        [controller.accelTimer invalidate];
        
        // Disable motion sensors if they require manual activation
        if (controller.gamepad && controller.gamepad.motion && controller.gamepad.motion.sensorsRequireManualActivation) {
            controller.gamepad.motion.sensorsActive = NO;
        }
    }
}

-(void) initializeControllerBattery:(VoidController*) controller
{
    if (@available(iOS 14.0, tvOS 14.0, *)) {
        if (controller.gamepad.battery) {
            // Poll for updated battery status every 30 seconds
            controller.batteryTimer = [NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *timer) {
                if ((GCDeviceBatteryState)controller.lastBatteryState != controller.gamepad.battery.batteryState ||
                    controller.lastBatteryLevel != controller.gamepad.battery.batteryLevel) {
                    uint8_t batteryState;
                    
                    switch (controller.gamepad.battery.batteryState) {
                        case GCDeviceBatteryStateFull:
                            batteryState = LI_BATTERY_STATE_FULL;
                            break;
                        case GCDeviceBatteryStateCharging:
                            batteryState = LI_BATTERY_STATE_CHARGING;
                            break;
                        case GCDeviceBatteryStateDischarging:
                            batteryState = LI_BATTERY_STATE_DISCHARGING;
                            break;
                        case GCDeviceBatteryStateUnknown:
                        default:
                            batteryState = LI_BATTERY_STATE_UNKNOWN;
                            break;
                    }
                    
                    LiSendControllerBatteryEvent(controller.playerIndex, batteryState, (uint8_t)(controller.gamepad.battery.batteryLevel * 100));
                    
                    controller.lastBatteryState = (ControllerDeviceBatteryState)controller.gamepad.battery.batteryState;
                    controller.lastBatteryLevel = controller.gamepad.battery.batteryLevel;
                }
            }];
            
            // Fire the timer immediately to send the initial battery state
            [controller.batteryTimer fire];
        }
    }
}

-(void) cleanupControllerBattery:(VoidController*) controller
{
    if (@available(iOS 14.0, tvOS 14.0, *)) {
        [controller.batteryTimer invalidate];
    }
}

-(BOOL) reportControllerArrival:(VoidController*) voidController
{
    // Only report arrival once
    if (voidController.reportedArrival) {
        return YES;
    }
    
    /*
    for(OnScreenWidgetView* widget in OnScreenWidgetView.mapping.allValues) {
        if(widget.isFolder && widget.parentSequence<0 && widget.autoDockIdleDuration>0) {
            [widget restartAutoDockCountdown];
        }
    }
     */
    
    uint8_t type = LI_CTYPE_UNKNOWN;
    uint16_t capabilities = 0;
    uint32_t supportedButtonFlags = 0;
    
    GCController *controller = voidController.gamepad;
    if (controller) {
        // This is a physical controller with a corresponding GCController object
        
        [_delegate controllerArrivalWithPlayerIndex:voidController.playerIndex];
        
        // Start is always present
        supportedButtonFlags |= PLAY_FLAG;
        
        // Detect buttons present in the GCExtendedGamepad profile
        if (controller.extendedGamepad.dpad) {
            supportedButtonFlags |= UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG;
        }
        if (controller.extendedGamepad.leftShoulder) {
            supportedButtonFlags |= LB_FLAG;
        }
        if (controller.extendedGamepad.rightShoulder) {
            supportedButtonFlags |= RB_FLAG;
        }
        if (@available(iOS 13.0, tvOS 13.0, *)) {
            if (controller.extendedGamepad.buttonOptions) {
                supportedButtonFlags |= BACK_FLAG;
            }
        }
        if (@available(iOS 14.0, tvOS 14.0, *)) {
            if (controller.extendedGamepad.buttonHome) {
                supportedButtonFlags |= SPECIAL_FLAG;
            }
        }
        if (controller.extendedGamepad.buttonA) {
            supportedButtonFlags |= A_FLAG;
        }
        if (controller.extendedGamepad.buttonB) {
            supportedButtonFlags |= B_FLAG;
        }
        if (controller.extendedGamepad.buttonX) {
            supportedButtonFlags |= X_FLAG;
        }
        if (controller.extendedGamepad.buttonY) {
            supportedButtonFlags |= Y_FLAG;
        }
        if (@available(iOS 12.1, tvOS 12.1, *)) {
            if (controller.extendedGamepad.leftThumbstickButton) {
                supportedButtonFlags |= LS_CLK_FLAG;
            }
            if (controller.extendedGamepad.rightThumbstickButton) {
                supportedButtonFlags |= RS_CLK_FLAG;
            }
        }
        
        if (@available(iOS 14.0, tvOS 14.0, *)) {
            // Xbox One/Series controller
            if (controller.physicalInputProfile.buttons[GCInputXboxPaddleOne]) {
                supportedButtonFlags |= PADDLE1_FLAG;
            }
            if (controller.physicalInputProfile.buttons[GCInputXboxPaddleTwo]) {
                supportedButtonFlags |= PADDLE2_FLAG;
            }
            if (controller.physicalInputProfile.buttons[GCInputXboxPaddleThree]) {
                supportedButtonFlags |= PADDLE3_FLAG;
            }
            if (controller.physicalInputProfile.buttons[GCInputXboxPaddleFour]) {
                supportedButtonFlags |= PADDLE4_FLAG;
            }
            if (@available(iOS 15.0, tvOS 15.0, *)) {
                if (controller.physicalInputProfile.buttons[GCInputButtonShare]) {
                    supportedButtonFlags |= MISC_FLAG;
                }
            }
            
            // DualShock/DualSense controller
            if (controller.physicalInputProfile.buttons[GCInputDualShockTouchpadButton]) {
                supportedButtonFlags |= TOUCHPAD_FLAG;
            }
            if (controller.physicalInputProfile.dpads[GCInputDualShockTouchpadOne]) {
                capabilities |= LI_CCAP_TOUCHPAD;
            }
            
            // LI_CTYPE_UNKNOWN for option "Both"
            if(voidController.playerIndex == 0){
                type = _streamConfig.emulatedControllerType == ControllerEmulationXboxAndPs ? LI_CTYPE_PS : _streamConfig.emulatedControllerType;
                if(type == ControllerEmulationPsEnhancedHaptic) type = ControllerEmulationPs;
            }
            
            if(voidController.playerIndex == 1 && _streamConfig.emulatedControllerType == LI_CTYPE_UNKNOWN){
                type = LI_CTYPE_XBOX;
            }
            
            if(voidController.playerIndex >= 1 && _streamConfig.emulatedControllerType != LI_CTYPE_UNKNOWN){
                if ([controller.extendedGamepad isKindOfClass:[GCXboxGamepad class]]) {
                    type = LI_CTYPE_XBOX;
                }
                if ([controller.extendedGamepad isKindOfClass:[GCDualShockGamepad class]]) {
                    type = LI_CTYPE_PS;
                }
                
                if (@available(iOS 14.5, tvOS 14.5, *)) {
                    if ([controller.extendedGamepad isKindOfClass:[GCDualSenseGamepad class]]) {
                        type = LI_CTYPE_PS;
                        capabilities |= LI_CCAP_DS5_HAPTICS_PCM;
                    }
                }
            }
                        
#if !TARGET_OS_TV
            if (voidController.hardware == ControllerHardwareRazerKishi) {
                capabilities |= LI_CCAP_RUMBLE;
            }
#endif
            // Detect supported haptics localities
            if (controller.haptics) {
                if ([controller.haptics.supportedLocalities containsObject:GCHapticsLocalityHandles]) {
                    capabilities |= LI_CCAP_RUMBLE;
                }
                if ([controller.haptics.supportedLocalities containsObject:GCHapticsLocalityTriggers]) {
                    capabilities |= LI_CCAP_TRIGGER_RUMBLE;
                }
            }
            
            // Detect supported motion sensors
            if (controller.motion) {
                if (controller.motion.hasGravityAndUserAcceleration) {
                    capabilities |= LI_CCAP_ACCEL;
                }
                if (controller.motion.hasRotationRate) {
                    capabilities |= LI_CCAP_GYRO;
                }
            }

            
            
            // Detect RGB LED support
            if (controller.light) {
                capabilities |= LI_CCAP_RGB_LED;
            }
            
            // Detect battery support
            if (controller.battery) {
                capabilities |= LI_CCAP_BATTERY_STATE;
            }
            
            bool controllerLacksGyro = (capabilities & LI_CCAP_GYRO) == 0;
            if((_streamConfig.emulatedControllerType == ControllerEmulationPs || _streamConfig.emulatedControllerType == ControllerEmulationPsEnhancedHaptic)
               && (_gyroMode == GyroModeAlwaysDevice || (_gyroMode == GyroModeAuto && controllerLacksGyro)))
            {
                type = LI_CTYPE_PS;
                capabilities |= LI_CCAP_GYRO | LI_CCAP_ACCEL;
            }
        }
    }
    else {
        // This is a virtual controller corresponding to our OSC
        // set osc to PS to utilize built-in gyro when "both" is selected
        type = _streamConfig.emulatedControllerType == LI_CTYPE_UNKNOWN ? LI_CTYPE_PS : _streamConfig.emulatedControllerType;
        if(type == ControllerEmulationPsEnhancedHaptic) type = LI_CTYPE_PS;
        /*
        if (_streamConfig.gyroMode != GyroModeOff) {
            type = LI_CTYPE_PS;
            capabilities = LI_CCAP_GYRO | LI_CCAP_ACCEL;
        }
        else {
            type = LI_CTYPE_XBOX;
            capabilities = 0;
        }
         */


        // Set the standard supported buttons for the virtual controller.
        supportedButtonFlags =
            PLAY_FLAG | BACK_FLAG | UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG |
            LB_FLAG | RB_FLAG | LS_CLK_FLAG | RS_CLK_FLAG | A_FLAG | B_FLAG | X_FLAG | Y_FLAG;
    }

    if (voidController == _oscController && !_oscEnabled) {
        _oscEnabled = true;
    }

    uint8_t playerIndex = (uint8_t)(_multiController ? (controller ? controller.playerIndex : voidController.playerIndex) : 0);
    uint16_t activeMask = [self getActiveGamepadMask];

    // Report the new controller to the host
    // NB: This will fail if the connection hasn't been fully established yet
    // and we will try again later.
    int arrivalResult = LiSendControllerArrivalEvent(playerIndex,
                                                     activeMask,
                                                     type,
                                                     supportedButtonFlags,
                                                     capabilities);
    _lastArrivalResult = arrivalResult;
    if (arrivalResult != 0) {
        VLLogRateLimited(LOG_W, "input.gamepad", @"gamepad.arrival.failed", @"gamepad.arrival_err", 1.0,
                         @"LiSendControllerArrivalEvent failed: result=%d cs=%llu vc=%llu virtual=%d player=%u mask=0x%x type=%u caps=0x%x",
                         arrivalResult,
                         (unsigned long long)_instanceId,
                         (unsigned long long)voidController.instanceId,
                         controller == nil ? 1 : 0,
                         (unsigned int)playerIndex,
                         (unsigned int)activeMask,
                         (unsigned int)type,
                         (unsigned int)capabilities);
        return NO;
    }
    
    // Begin polling for battery status
    [self initializeControllerBattery:voidController];
    
    // Remember that we've reported arrival already
    voidController.reportedArrival = YES;
    VLLog(LOG_I, "input.gamepad", @"gamepad.arrival.reported",
          @"Reported controller arrival: cs=%llu vc=%llu virtual=%d player=%u mask=0x%x type=%u caps=0x%x buttons=0x%x",
          (unsigned long long)_instanceId,
          (unsigned long long)voidController.instanceId,
          controller == nil ? 1 : 0,
          (unsigned int)playerIndex,
          (unsigned int)activeMask,
          (unsigned int)type,
          (unsigned int)capabilities,
          (unsigned int)supportedButtonFlags);
    return YES;
}

-(void) handleControllerTouchpad:(VoidController*)controller touch:(GCControllerDirectionPad*)touch index:(int)index
{
    controller_touch_context_t context = index == 0 ? controller.primaryTouch : controller.secondaryTouch;
    
    // This magic is courtesy of SDL
    float normalizedX = (1.0f + touch.xAxis.value) * 0.5f;
    float normalizedY = 1.0f - (1.0f + touch.yAxis.value) * 0.5f;
    
    // If we went from a touch to no touch, generate a touch up event
    if ((context.lastX || context.lastY) && (!touch.xAxis.value && !touch.yAxis.value)) {
        LiSendControllerTouchEvent(controller.playerIndex, LI_TOUCH_EVENT_UP, index, normalizedX, normalizedY, 1.0f);
    }
    else if (touch.xAxis.value || touch.yAxis.value) {
        // If we went from no touch to a touch, generate a touch down event
        if (!context.lastX && !context.lastY) {
            LiSendControllerTouchEvent(controller.playerIndex, LI_TOUCH_EVENT_DOWN, index, normalizedX, normalizedY, 1.0f);
        }
        else if (context.lastX != touch.xAxis.value || context.lastY != touch.yAxis.value) {
            // Otherwise it's just a move
            LiSendControllerTouchEvent(controller.playerIndex, LI_TOUCH_EVENT_MOVE, index, normalizedX, normalizedY, 1.0f);
        }
    }
    
    // We have to assign the whole struct because this is a property rather than a standard
    // field that we could modify through a pointer.
    if (index == 0) {
        controller.primaryTouch = (controller_touch_context_t) {
            touch.xAxis.value,
            touch.yAxis.value
        };
    }
    else {
        controller.secondaryTouch = (controller_touch_context_t) {
            touch.xAxis.value,
            touch.yAxis.value
        };
    }
}

double rc_expo(double x, double expo) {
    if (x == 0.0) return 0.0;

    double ax = fabs(x);
    double y = pow(ax, expo);

    return x > 0 ? y : -y;
}


- (bool)useMotionHandler{
    return tempSettings.gyroMode.intValue == GyroModeOff
    || tempSettings.gyroMode.intValue == GyroModeAlwaysDevice;
}

- (void)switchMotionControlOnOffByControllerButton{
    self->_gyroEnabledFlag = self->_gyroEnabledFlag && self->_controllerGyroSwitchEnabled;
    if([self useMotionHandler]){
        if(self->_gyroEnabledFlag) [self->motionHandler startMotionControlByControllerButton];
        else [self->motionHandler stopMotionUpdateWithInterruptNoneGyroInput:false];
    }
    self->_gyroEnabledFlag = self->_gyroEnabledFlag || !self->_controllerGyroSwitchEnabled;
}

- (void)sendNavigationButtonPress {
    if(!ControllerUtil.primaryGCController) return;
    if(@available(iOS 13.0, *)) if(ControllerNavigator.controllerMouseEnabled) return;
    VoidController* voidController = [self->_voidControllers objectForKey:@(ControllerUtil.primaryGCController.playerIndex)];
    int radialMenuButton = ControllerElementNull;
    if (@available(iOS 13.0, *)) radialMenuButton = ControllerNavigator.radialMenuButton;
    [self setButtonFlag:voidController flags:(int)radialMenuButton];
    [self updateFinished:voidController];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.09*NSEC_PER_SEC), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [self clearButtonFlag:voidController flags:radialMenuButton];
        [self updateFinished:voidController];
    });
}


- (void) listenToGCController:(GCController*) controller {
    /*
    if(self->_swapABXYButtons){
        switch (self->_controllerMouseLeftButton) {
            case ControllerElementA:
                self->_controllerMouseLeftButton = ControllerElementB;
                break;
            case ControllerElementB:
                self->_controllerMouseLeftButton = ControllerElementA;
                break;
            case ControllerElementX:
                self->_controllerMouseLeftButton = ControllerElementY;
                break;
            case ControllerElementY:
                self->_controllerMouseLeftButton = ControllerElementX;
                break;
            default:
                break;
        }
        switch (self->_controllerMouseRightButton) {
            case ControllerElementA:
                self->_controllerMouseRightButton = ControllerElementB;
                break;
            case ControllerElementB:
                self->_controllerMouseRightButton = ControllerElementA;
                break;
            case ControllerElementX:
                self->_controllerMouseRightButton = ControllerElementY;
                break;
            case ControllerElementY:
                self->_controllerMouseRightButton = ControllerElementX;
                break;
            default:
                break;
        }
    }
     */
    
    __block ControllerElement radialMenuButton = ControllerElementNull;
    __block bool controllerNavigatorEnabled = false;
    
    [ControllerUtil listenWithController:controller swapABXY:self->_swapABXYButtons handler:^(NSDictionary * elementDict, GCExtendedGamepad * gamepad, GCControllerElement * element) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
            VoidController* voidController = [self->_voidControllers objectForKey:[NSNumber numberWithInteger:gamepad.controller.playerIndex]];
            short leftStickX, leftStickY;
            short rightStickX, rightStickY;
            unsigned char leftTrigger, rightTrigger;
            
            if (@available(iOS 13.0, *)){
                radialMenuButton = ControllerNavigator.radialMenuButton;
#if TARGET_OS_TV
                controllerNavigatorEnabled = true;
#else
                controllerNavigatorEnabled = ControllerNavigator.enabled && ControllerNavigator.enableStreamingControllerNavigation;
#endif
            }
            
            for(NSNumber* elementFlagId in elementDict){
                GCControllerElement * element = (GCControllerElement *)elementDict[elementFlagId];
                if ([element isKindOfClass:[GCControllerButtonInput class]]) {
                    GCControllerButtonInput* button = (GCControllerButtonInput *)element;
                    if(controllerNavigatorEnabled && voidController.playerIndex==0 && elementFlagId.intValue == radialMenuButton){
                        if(!button.pressed){
                            // [self sendNavigationButtonPress:voidController];
                        }
                    }

                    // controller switch buttons
                    if(true){
                        if(button.pressed){
                            if (elementFlagId.intValue == self->_controllerGyroSwitchToggle
                                && !self->_controllerGyroSwitchTogglePressed) {
                                self->_controllerGyroSwitchTogglePressed = true;
                                
                                self->_gyroEnabledFlag = !self->_gyroEnabledFlag;
                                [self switchMotionControlOnOffByControllerButton];
                            }
                            if (elementFlagId.intValue == self->_controllerGyroSwitchHold
                                && !self->_controllerGyroSwitchHoldPressed) {
                                self->_controllerGyroSwitchHoldPressed = true;
                                
                                self->_gyroEnabledFlag = !self->_reverseHoldButton;
                                [self switchMotionControlOnOffByControllerButton];
                            }
                        }
                        else{
                            if (elementFlagId.intValue == self->_controllerGyroSwitchToggle
                                && self->_controllerGyroSwitchTogglePressed) {
                                self->_controllerGyroSwitchTogglePressed = false;
                            }
                            if (elementFlagId.intValue == self->_controllerGyroSwitchHold
                                && self->_controllerGyroSwitchHoldPressed) {
                                self->_controllerGyroSwitchHoldPressed = false;
                                
                                self->_gyroEnabledFlag = self->_reverseHoldButton;
                                [self switchMotionControlOnOffByControllerButton];
                            }
                        }
                    }
                    
                    if(controller != ControllerUtil.primaryGCController || elementFlagId.intValue!=radialMenuButton || !controllerNavigatorEnabled) UPDATE_BUTTON_FLAG(voidController, elementFlagId.intValue, button.pressed);
                }
            }
            
            CGFloat leftStickXRaw = gamepad.leftThumbstick.xAxis.value * self->stickMaxOffset;
            CGFloat leftStickYRaw = gamepad.leftThumbstick.yAxis.value * self->stickMaxOffset;
            
            CGFloat rightStickXRaw = gamepad.rightThumbstick.xAxis.value * self->stickMaxOffset;
            CGFloat rightStickYRaw = gamepad.rightThumbstick.yAxis.value * self->stickMaxOffset;
            
            CGVector leftStickOffset = [ControllerUtil compensatedWithOffsetVector:CGVectorMake(leftStickXRaw, leftStickYRaw) minOffset:self->_leftStickMinOffset circulate:false];
            
            CGVector rightStickOffset = [ControllerUtil compensatedWithOffsetVector:CGVectorMake(rightStickXRaw, rightStickYRaw) minOffset:self->_rightStickMinOffset circulate:false];
            
            leftStickX = leftStickOffset.dx;
            leftStickY = leftStickOffset.dy;
            
            rightStickX = rightStickOffset.dx;
            rightStickY = rightStickOffset.dy;

            /*
             if(self->oscProfile.mapGyroTo!=mapGyroToControllerStick
             ||!self->oscProfile.rollToLeftStick) [self updateLeftStick:voidController x:leftStickX y:leftStickY];
             */
            
            if([self useMotionHandler]
               && self->motionHandler.motionControlStarted
               && self->oscProfile.mapGyroTo==mapGyroToControllerStick
               && self->oscProfile.yawPitchToRightStick
               && self->_gyroEnabledFlag
               ) {
                [self->motionHandler mixPhysicalRightStickAndGyroInputWithX:rightStickX y:rightStickY];
            }
            else [self updateRightStick: voidController.playerIndex==0?self->_oscController:voidController x:rightStickX y:rightStickY];
            
            if([self useMotionHandler]
               && self->motionHandler.motionControlStarted
               && self->oscProfile.mapGyroTo==mapGyroToControllerStick
               && self->oscProfile.rollToLeftStick
               && self->_gyroEnabledFlag
               ) [self->motionHandler mixPhysicalLeftStickAndGyroInputWithX:leftStickX y:leftStickY];
            else [self updateLeftStick: voidController.playerIndex==0?self->_oscController:voidController x:leftStickX y:leftStickY];
            
            leftTrigger = gamepad.leftTrigger.value * 0xFF;
            rightTrigger = gamepad.rightTrigger.value * 0xFF;
            [self updateTriggers:voidController left:leftTrigger right:rightTrigger];
            
            [self updateFinished:voidController];
            
            if (@available(iOS 14.0, *)) {
                if (gamepad.controller.physicalInputProfile.dpads[GCInputDualShockTouchpadOne]) {
                    [self handleControllerTouchpad:voidController
                                             touch:gamepad.controller.physicalInputProfile.dpads[GCInputDualShockTouchpadOne]
                                             index:0];
                }
                if (gamepad.controller.physicalInputProfile.dpads[GCInputDualShockTouchpadTwo]) {
                    [self handleControllerTouchpad:voidController
                                             touch:gamepad.controller.physicalInputProfile.dpads[GCInputDualShockTouchpadTwo]
                                             index:1];
                }
            }
        });
    }];
}

-(void) reinitiatePrimaryController {
    if(@available(iOS 13.0, *)){
        if(ControllerNavigator.controllerMouseEnabled){
            [ControllerNavigator startControllerMouse];
            return;
        }
        if(ControllerNavigator.radialMenuView) return;
    }
    if(![StreamFrameViewController sharedInstance]) return;
    MainFrameViewController* mainFrameVC =(MainFrameViewController* )ControllerUtil.delegate;
    if(mainFrameVC.settingsExpandedInStreamView) return;
    [ControllerUtil stopListeningPrimaryControllerWithStopListenToRadialMenuButton:true];
    if (@available(iOS 13.0, *)) [ControllerNavigator listenToRadialMenuButton];
    [self listenToGCController: ControllerUtil.primaryGCController];
    if (@available(iOS 13.0, *)){
        VLLog(LOG_D, "ui.focus", @"gamepad.ui_nav.delegate_set", @"ControllerUtil setUINavigationDelegate");
        [ControllerNavigator setStreamFrameVCAsUINavigationDelegate];
    }
}

-(void) registerControllerCallbacks:(GCController*) controller
{
    if (controller != NULL) {
        // iOS 13 allows the Start button to behave like a normal button, however
        // older MFi controllers can send an instant down+up event for the start button
        // which means the button will not be down long enough to register on the PC.
        // To work around this issue, use the old controllerPausedHandler if the controller
        // doesn't have a Select button (which indicates it probably doesn't have a proper
        // Start button either).
        BOOL useLegacyPausedHandler = YES;
        if (@available(iOS 13.0, tvOS 13.0, *)) {
            if (controller.extendedGamepad != nil &&
                controller.extendedGamepad.buttonOptions != nil) {
                useLegacyPausedHandler = NO;
            }
        }
        
        if (useLegacyPausedHandler) {
            controller.controllerPausedHandler = ^(GCController *controller) {
                VoidController* voidController = [self->_voidControllers objectForKey:[NSNumber numberWithInteger:controller.playerIndex]];
                
                // Get off the main thread
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                    [self setButtonFlag:voidController flags:PLAY_FLAG];
                    [self updateFinished:voidController];
                    
                    // Pause for 100 ms
                    usleep(100 * 1000);
                    
                    [self clearButtonFlag:voidController flags:PLAY_FLAG];
                    [self updateFinished:voidController];
                });
            };
        }
        
        if (controller.extendedGamepad != NULL) {
            // Disable system gestures on the gamepad to avoid interfering
            // with in-game controller actions
            
            if (@available(iOS 14.0, tvOS 14.0, *)) {
                for (GCControllerElement* element in controller.physicalInputProfile.allElements) {
                    element.preferredSystemGestureState = GCSystemGestureStateDisabled;
                }
            }
            
            if(controller == ControllerUtil.primaryGCController){
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1*NSEC_PER_SEC), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    [self reinitiatePrimaryController];
                });
            }
            else [self listenToGCController:controller];
        }
    } else {
        Log(LOG_W, @"Tried to register controller callbacks on NULL controller");
    }
}

-(void) unregisterMouseCallbacks:(GCMouse*)mouse API_AVAILABLE(ios(14.0)) {
    mouse.mouseInput.mouseMovedHandler = nil;
    
    mouse.mouseInput.leftButton.pressedChangedHandler = nil;
    mouse.mouseInput.middleButton.pressedChangedHandler = nil;
    mouse.mouseInput.rightButton.pressedChangedHandler = nil;
    
    for (GCControllerButtonInput* auxButton in mouse.mouseInput.auxiliaryButtons) {
        auxButton.pressedChangedHandler = nil;
    }
    
#if TARGET_OS_TV
    mouse.mouseInput.scroll.xAxis.valueChangedHandler = nil;
    mouse.mouseInput.scroll.yAxis.valueChangedHandler = nil;
#endif
}

-(void) registerMouseCallbacks:(GCMouse*) mouse API_AVAILABLE(ios(14.0)) {
    if (_captureMouse){
        mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput * _Nonnull mouse, float deltaX, float deltaY) {
#if !TARGET_OS_TV
            dispatch_async(dispatch_get_main_queue(), ^{
                BOOL locked = StreamFrameViewController.sharedInstance.streamView.window.windowScene.pointerLockState.locked;
                if(!locked) [StreamFrameViewController.sharedInstance setNeedsUpdateOfPrefersPointerLocked];
            });
#endif
            self->accumulatedDeltaX += deltaX / MOUSE_SPEED_DIVISOR;
            self->accumulatedDeltaY += -deltaY / MOUSE_SPEED_DIVISOR;
            
            short truncatedDeltaX = (short)self->accumulatedDeltaX;
            short truncatedDeltaY = (short)self->accumulatedDeltaY;
            
            if (truncatedDeltaX != 0 || truncatedDeltaY != 0) {
                LiSendMouseMoveEvent(truncatedDeltaX, truncatedDeltaY);
                
                self->accumulatedDeltaX -= truncatedDeltaX;
                self->accumulatedDeltaY -= truncatedDeltaY;
            }
        };
    } else {
        mouse.mouseInput.mouseMovedHandler = nil;
    }

    
    mouse.mouseInput.leftButton.pressedChangedHandler = ^(GCControllerButtonInput * _Nonnull button, float value, BOOL pressed) {
        LiSendMouseButtonEvent(pressed ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    };
    mouse.mouseInput.middleButton.pressedChangedHandler = ^(GCControllerButtonInput * _Nonnull button, float value, BOOL pressed) {
        LiSendMouseButtonEvent(pressed ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, BUTTON_MIDDLE);
    };
    mouse.mouseInput.rightButton.pressedChangedHandler = ^(GCControllerButtonInput * _Nonnull button, float value, BOOL pressed) {
        LiSendMouseButtonEvent(pressed ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
    };
    
    if (mouse.mouseInput.auxiliaryButtons != nil) {
        if (mouse.mouseInput.auxiliaryButtons.count >= 1) {
            mouse.mouseInput.auxiliaryButtons[0].pressedChangedHandler = ^(GCControllerButtonInput * _Nonnull button, float value, BOOL pressed) {
                LiSendMouseButtonEvent(pressed ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, BUTTON_X1);
            };
        }
        if (mouse.mouseInput.auxiliaryButtons.count >= 2) {
            mouse.mouseInput.auxiliaryButtons[1].pressedChangedHandler = ^(GCControllerButtonInput * _Nonnull button, float value, BOOL pressed) {
                LiSendMouseButtonEvent(pressed ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, BUTTON_X2);
            };
        }
    }
    
    // We use UIPanGestureRecognizer on iPadOS because it allows us to distinguish
    // between discrete and continuous scroll events and also works around a bug
    // in iPadOS 15 where discrete scroll events are dropped. tvOS only supports
    // GCMouse for mice, so we will have to just use it and hope for the best.
#if TARGET_OS_TV
    mouse.mouseInput.scroll.xAxis.valueChangedHandler = ^(GCControllerAxisInput * _Nonnull axis, float value) {
        self->accumulatedScrollX += value;
        
        short truncatedScrollX = (short)self->accumulatedScrollX;
        
        if (truncatedScrollX != 0) {
            // Direction is reversed from vertical scrolling
            LiSendHighResHScrollEvent(-truncatedScrollX * 20);
            
            self->accumulatedScrollX -= truncatedScrollX;
        }
    };
    mouse.mouseInput.scroll.yAxis.valueChangedHandler = ^(GCControllerAxisInput * _Nonnull axis, float value) {
        self->accumulatedScrollY += value;
        
        short truncatedScrollY = (short)self->accumulatedScrollY;
        
        if (truncatedScrollY != 0) {
            LiSendHighResScrollEvent(truncatedScrollY * 20);
            
            self->accumulatedScrollY -= truncatedScrollY;
        }
    };
#endif
}

-(void) updateAutoOnScreenControlMode
{
    // Auto on-screen control support may not be enabled
    if (_osc == NULL) {
        return;
    }
    
    OnScreenControlsLevel level = OnScreenControlsLevelFull;
    
    // We currently stop after the first controller we find.
    // Maybe we'll want to change that logic later.
    for (int i = 0; i < [[GCController controllers] count]; i++) {
        GCController *controller = [GCController controllers][i];
        
        if (controller != NULL) {
            if (controller.extendedGamepad != NULL) {
                level = OnScreenControlsLevelAutoGCExtendedGamepad;
                if (@available(iOS 12.1, tvOS 12.1, *)) {
                    if (controller.extendedGamepad.leftThumbstickButton != nil &&
                        controller.extendedGamepad.rightThumbstickButton != nil) {
                        level = OnScreenControlsLevelAutoGCExtendedGamepadWithStickButtons;
                        if (@available(iOS 13.0, tvOS 13.0, *)) {
                            if (controller.extendedGamepad.buttonOptions != nil) {
                                // Has L3/R3 and Select, so we can show nothing :)
                                level = OnScreenControlsLevelOff;
                            }
                        }
                    }
                }
                break;
            }
        }
    }
    
    // If we didn't find a gamepad present and we have a keyboard or mouse, turn
    // the on-screen controls off to get the overlays out of the way.
    if (level == OnScreenControlsLevelFull && [ControllerSupport hasKeyboardOrMouse]) {
        level = OnScreenControlsLevelOff;
        
        // Ensure the virtual gamepad disappears to avoid confusing some games.
        // If the mouse and keyboard disconnect later, it will reappear when the
        // first OSC input is received.
        LiSendMultiControllerEvent(0, 0, 0, 0, 0, 0, 0, 0, 0);
    }
    
    [_osc setLevel:level];
}

-(void) initAutoOnScreenControlMode:(OnScreenControls*)osc
{
    _osc = osc;
    
    [self updateAutoOnScreenControlMode];
}

-(VoidController* )controllerHasBeenAssignedDeprecated:(GCController*)controller{
    if(controller.playerIndex == 0) return nil;
    if(controller.playerIndex > 0){
            for(VoidController* voidController in _voidControllers){
                if(voidController.gamepad == controller) return voidController;
            }
    }
    return nil;
}


- (void)updateVoidController:(VoidController* )voidController withGCController:(GCController* )controller{
    //voidController.playerIndex = controller.playerIndex == -1 ? 0 : (uint8_t) controller.playerIndex;
    voidController.motionTypes = [[NSMutableSet alloc] init];
    voidController.supportedEmulationFlags = EMULATING_SPECIAL | EMULATING_SELECT;
    voidController.gamepad = controller;
#if !TARGET_OS_TV
    if ([GameSirG8MFiRumbler isTargetController:controller]) {
        voidController.hardware = ControllerHardwareG8PlusMFi;
    } else if ([_kishiRumbler isTargetController:controller]) {
        voidController.hardware = ControllerHardwareRazerKishi;
    } else {
        voidController.hardware = ControllerHardwareGeneric;
    }
#else
    voidController.hardware = ControllerHardwareGeneric;
#endif
    voidController.hasAccelerometer = NO;
    voidController.hasGyroscope = NO;

    
    if([ControllerUtil hasControllerAccelerometer:voidController.gamepad]){
        [voidController.motionTypes addObject:@(LI_MOTION_TYPE_ACCEL)];
        voidController.hasAccelerometer = YES;
        voidController.reportRateHz = 120;
    }
    if (@available(iOS 14.0, *)) {
        if(voidController.gamepad.motion.hasRotationRate) {
            [voidController.motionTypes addObject:@(LI_MOTION_TYPE_GYRO)];
            voidController.hasGyroscope = YES;
            voidController.reportRateHz = 120;
        }
    }

    // Only player 0 shares state with the OSC.
    if (voidController.playerIndex == 0) {
        voidController.mergedWithController = _oscController;
        _oscController.mergedWithController = voidController;
    }
    else {
        voidController.mergedWithController = nil;
        if (_oscController.mergedWithController == voidController) {
            _oscController.mergedWithController = nil;
        }
    }
    
    if (@available(iOS 13.0, tvOS 13.0, *)) {
        if (controller.extendedGamepad != nil &&
            controller.extendedGamepad.buttonOptions != nil) {
            // Disable select button emulation since we have a physical select button
            voidController.supportedEmulationFlags &= ~EMULATING_SELECT;
        }
    }
    
    if (@available(iOS 14.0, tvOS 14.0, *)) {
        if (controller.extendedGamepad != nil &&
            controller.extendedGamepad.buttonHome != nil) {
            // Disable special button emulation since we have a physical special button
            voidController.supportedEmulationFlags &= ~EMULATING_SPECIAL;
        }
    }
    
    // Prepare controller haptics for use
    [self initializeControllerHaptics:voidController];
}

-(VoidController* )assignController:(GCController*)controller {
    VLLog(LOG_D, "input.gamepad", @"gamepad.assign.started", @"Running assignController");

    bool newGCControllerArrival = ![ControllerUtil.activeStreamingGCControllers containsObject:controller];
    
    if(!newGCControllerArrival){
        VoidController* voidController = [_voidControllers objectForKey:@(controller.playerIndex)];
        if(!voidController) {
            voidController = [[VoidController alloc] init];
        }
        [self updateVoidController:voidController withGCController:controller];
        [_voidControllers setObject:voidController forKey:[NSNumber numberWithInteger:voidController.playerIndex]];
        return voidController;
    }
    
    // extenal controller start from playerIndex 1 for option "Both"
    int startPlayIndex = _streamConfig.emulatedControllerType == LI_CTYPE_UNKNOWN ? 1 : 0;
    
    for (int i = startPlayIndex; i < 4; i++) {
        if (!(_controllerNumbers & (1 << i))) {
            _controllerNumbers |= (1 << i);
            
            VoidController* voidController = [[VoidController alloc] init];


            [ControllerUtil.activeStreamingGCControllers addObject:controller];
            controller.playerIndex = i;
            voidController.playerIndex = i;
            [self updateVoidController:voidController withGCController:controller];
            
            [_voidControllers setObject:voidController forKey:[NSNumber numberWithInteger:controller.playerIndex]];
            
            Log(LOG_I, @"Assigning controller index: %d", i);
            
            return voidController;
            
        }
    }
    
    return nil;
}

-(VoidController*) getOscController {
    return _oscController;
}

+(bool) isSupportedGamepad:(GCController*) controller {
    return controller.extendedGamepad != nil;
}

#pragma clang diagnostic pop

+(int) getGamepadCount {
    int count = 0;
    
    for (GCController* controller in [GCController controllers]) {
        if ([ControllerSupport isSupportedGamepad:controller]) {
            count++;
        }
    }
    
    return count;
}

+ (NSString *)currentDeviceIdiomName {
#if TARGET_OS_TV
    return @"tvOS";
#else
    switch ([UIDevice currentDevice].userInterfaceIdiom) {
        case UIUserInterfaceIdiomPad: return @"iPad";
        case UIUserInterfaceIdiomPhone: return @"iPhone";
        case UIUserInterfaceIdiomMac: return @"Mac";
        default: return @"unknown";
    }
#endif
}

+ (void)inspectProfile:(nullable OSCProfile *)profile
    effectiveTouchMode:(int)effectiveTouchMode
    hasCustomGamepadWidgets:(BOOL *)outCustomGamepad
       hasLegacyInCustom:(BOOL *)outLegacyInCustom {
    if (!profile || profile.buttonStatesEncoded.count == 0) {
        return;
    }
    OSCProfilesManager *manager = [OSCProfilesManager sharedManager:CGRectZero];
    BOOL legacyAllowed = (effectiveTouchMode == TouchModeRelative || effectiveTouchMode == TouchModeNative);
    for (NSData *encoded in profile.buttonStatesEncoded) {
        OnScreenButtonState *state = [manager unarchiveButtonStateEncoded:encoded];
        if (!state) continue;
        if (state.widgetType == CustomOnScreenWidget) {
            if ([CommandManager commandStringTargetsVirtualGamepad:state.name]) {
                if (outCustomGamepad) *outCustomGamepad = YES;
            }
        } else if (state.widgetType == LegacyOnScreenControls) {
            if (legacyAllowed && !state.isHidden) {
                if (outLegacyInCustom) *outLegacyInCustom = YES;
            }
        }
        if ((outCustomGamepad && *outCustomGamepad) && (outLegacyInCustom && *outLegacyInCustom)) {
            break;
        }
    }
}

+ (VLGamepadLaunchConfiguration *)resolveGamepadConfigurationWithMultiController:(BOOL)multiController
                                                          emulatedControllerType:(int)emulatedControllerType
                                                                        gyroMode:(int)gyroMode
                                                                        oscLevel:(NSInteger)oscLevel
                                                               settingsTouchMode:(int)settingsTouchMode
                                                                         profile:(nullable OSCProfile *)profile
                                                                  defaultProfile:(nullable OSCProfile *)defaultProfile
                                                            physicalGamepadCount:(int)physicalGamepadCount
                                                              hasKeyboardOrMouse:(BOOL)hasKeyboardOrMouse
                                                                          isTVOS:(BOOL)isTVOS
                                                                     deviceIdiom:(NSString *)deviceIdiom {
    OnScreenControlsLevel level = (OnScreenControlsLevel)oscLevel;
    int effectiveTouchMode = profile ? profile.touchMode : settingsTouchMode;
    int clampedPhysicalCount = MAX(0, physicalGamepadCount);

    NSMutableArray<NSString *> *reasons = [NSMutableArray array];

    BOOL hasFloatingJoystick = (!isTVOS && profile != nil && profile.floatingJoystickEnabled &&
                                (profile.floatingLeftJoystickEnabled || profile.floatingRightJoystickEnabled));
    if (hasFloatingJoystick) {
        [reasons addObject:@"floating_joystick"];
    }

    BOOL hasGestureGamepad = (!isTVOS && [GestureMappingController profileHasVirtualGamepadGestureBinding:profile]);
    if (hasGestureGamepad) {
        [reasons addObject:@"gesture_gamepad"];
    }

    BOOL touchModeSupportsLegacyOSC = (effectiveTouchMode == TouchModeRelative || effectiveTouchMode == TouchModeNative);
    BOOL hasBuiltInOSC = (!isTVOS &&
                          (level == OnScreenControlsLevelSimple ||
                           level == OnScreenControlsLevelFull ||
                           level == OnScreenControlsLevelAuto) &&
                          touchModeSupportsLegacyOSC);
    if (hasBuiltInOSC) {
        [reasons addObject:@"builtin_osc"];
    }

    BOOL hasCustomGamepadWidgets = NO;
    BOOL hasLegacyInCustom = NO;
    if (!isTVOS && level == OnScreenControlsLevelCustom) {
        [self inspectProfile:profile
          effectiveTouchMode:effectiveTouchMode
     hasCustomGamepadWidgets:&hasCustomGamepadWidgets
           hasLegacyInCustom:&hasLegacyInCustom];
        if (!hasCustomGamepadWidgets && !hasLegacyInCustom && profile.embedWithDefaultLayout) {
            [self inspectProfile:defaultProfile
              effectiveTouchMode:effectiveTouchMode
         hasCustomGamepadWidgets:&hasCustomGamepadWidgets
               hasLegacyInCustom:&hasLegacyInCustom];
        }
        if (hasCustomGamepadWidgets) {
            [reasons addObject:@"custom_widgets"];
        }
        if (hasLegacyInCustom) {
            [reasons addObject:@"legacy_in_custom"];
        }
    }

    BOOL hasControllerGyro = (gyroMode != GyroModeOff) ||
                             (profile != nil && profile.useBuiltinGyro && profile.mapGyroTo == mapGyroToControllerStick);
    if (hasControllerGyro) {
        [reasons addObject:@"gyro"];
    }

    BOOL virtualGamepadEnabled = (hasFloatingJoystick || hasGestureGamepad || hasBuiltInOSC ||
                                  hasCustomGamepadWidgets || hasLegacyInCustom || hasControllerGyro);

    uint16_t physicalMask = 0;
    if (multiController) {
        // Matches assignController: — when emulatedControllerType == LI_CTYPE_UNKNOWN ("Both"),
        // slot 0 is reserved for virtual controller and physical controllers start at playerIndex 1.
        int startIndex = (emulatedControllerType == LI_CTYPE_UNKNOWN) ? 1 : 0;
        int assigned = 0;
        for (int i = startIndex; i < 4 && assigned < clampedPhysicalCount; i++) {
            physicalMask |= (uint16_t)(1 << i);
            assigned++;
        }
    } else {
        // Non-multi-controller persistence mode reports player 0 consistently (gcpersist=1).
        physicalMask = 0x1;
    }

    int finalMask = (int)physicalMask | (virtualGamepadEnabled ? 0x1 : 0x0);

    VLGamepadLaunchConfiguration *cfg = [[VLGamepadLaunchConfiguration alloc] init];
    cfg.gamepadMask = finalMask;
    cfg.physicalGamepadMask = physicalMask;
    cfg.virtualGamepadEnabled = virtualGamepadEnabled;
    cfg.virtualPlayerIndex = 0;
    cfg.physicalGamepadCount = clampedPhysicalCount;
    cfg.multiController = multiController;
    cfg.oscLevel = oscLevel;
    cfg.effectiveTouchMode = effectiveTouchMode;
    cfg.hasKeyboardOrMouse = hasKeyboardOrMouse;
    cfg.profileName = profile.name ?: @"none";
    cfg.deviceIdiom = deviceIdiom ?: [self currentDeviceIdiomName];
    cfg.virtualEnableReasons = reasons.count > 0 ? [reasons componentsJoinedByString:@","] : @"none";
    return cfg;
}

+ (VLGamepadLaunchConfiguration *)resolveCurrentGamepadConfigurationForStreamConfig:(StreamConfiguration *)streamConfig {
    DataManager *dataMan = [[DataManager alloc] init];
    TemporarySettings *settings = [dataMan getSettings];
    OSCProfilesManager *profilesManager = [OSCProfilesManager sharedManager:CGRectZero];
    OSCProfile *selectedProfile = [profilesManager getSelectedProfile];
    OSCProfile *defaultProfile = nil;
    if (selectedProfile.embedWithDefaultLayout) {
        for (OSCProfile *candidate in [profilesManager getAllProfiles]) {
            if ([candidate.name isEqualToString:@"Default"]) {
                defaultProfile = candidate;
                break;
            }
        }
    }

#if TARGET_OS_TV
    BOOL isTVOS = YES;
#else
    BOOL isTVOS = NO;
#endif
    int physicalCount = [self getGamepadCount];
    BOOL hasKbMouse = [self hasKeyboardOrMouse];

    return [self resolveGamepadConfigurationWithMultiController:streamConfig.multiController
                                         emulatedControllerType:streamConfig.emulatedControllerType
                                                       gyroMode:streamConfig.gyroMode
                                                       oscLevel:[settings.onscreenControls integerValue]
                                              settingsTouchMode:settings.touchMode.intValue
                                                        profile:selectedProfile
                                                 defaultProfile:defaultProfile
                                           physicalGamepadCount:physicalCount
                                             hasKeyboardOrMouse:hasKbMouse
                                                         isTVOS:isTVOS
                                                    deviceIdiom:[self currentDeviceIdiomName]];
}

+(int) getConnectedGamepadMask:(StreamConfiguration*)streamConfig {
    VLGamepadLaunchConfiguration *cfg = [self resolveCurrentGamepadConfigurationForStreamConfig:streamConfig];
    VLLog(LOG_I, "input.gamepad", @"gamepad.mask.resolved",
          @"Resolved launch gamepadMask=0x%x: device=%@ profile=%@ touchMode=%d multi=%d oscLevel=%ld oscEnabled=%d reasons=%@ physicalCount=%d physicalMask=0x%x hasKbMouse=%d",
          cfg.gamepadMask,
          cfg.deviceIdiom,
          cfg.profileName,
          cfg.effectiveTouchMode,
          cfg.multiController ? 1 : 0,
          (long)cfg.oscLevel,
          cfg.virtualGamepadEnabled ? 1 : 0,
          cfg.virtualEnableReasons,
          cfg.physicalGamepadCount,
          (unsigned int)cfg.physicalGamepadMask,
          cfg.hasKeyboardOrMouse ? 1 : 0);
    return cfg.gamepadMask;
}

-(NSUInteger) getConnectedGamepadCount
{
    return _voidControllers.count;
}

- (void)assignControllers{
    for (GCController* controller in [GCController controllers]) {
        VLLog(LOG_T, "input.gamepad", @"gamepad.count.iterating", @"Iterating connected controllers");
        
        if ([ControllerSupport isSupportedGamepad:controller]) {
            VLLog(LOG_D, "input.gamepad", @"gamepad.count.supported", @"Controller supported: inActiveSet=%d", [ControllerUtil.activeStreamingGCControllers containsObject:controller]);
                VLLog(LOG_T, "input.gamepad", @"gamepad.count.added", @"Controller added to dictionary");
                [self assignController:controller];
                VLLog(LOG_D, "input.gamepad", @"gamepad.count.total", @"Active voidControllers count=%lu", (unsigned long)_voidControllers.allValues.count);
                [self registerControllerCallbacks:controller];
            // Note: We cannot report controller arrival to the host here,
            // because the connection has not been established yet.play
        }
    }
    VLLog(LOG_D, "input.gamepad", @"gamepad.gyro_mode.updated", @"Updated gyroMode=%d controllerCount=%lu", _gyroMode, (unsigned long)_voidControllers.count);
}

- (void)updateCommonConfig:(StreamConfiguration* )streamConfig{
    _streamConfig = streamConfig;
    _multiController = streamConfig.multiController;
    _swapABXYButtons = streamConfig.swapABXYButtons;

    _oscController.playerIndex = 0;

    oscProfile = [oscProfileMan getSelectedProfile];
    motionHandler = [MotionHandler sharedWithProfile:oscProfile];
    DataManager* dataMan = [[DataManager alloc] init];
    tempSettings = [dataMan getSettings];

    VLGamepadLaunchConfiguration *resolved = [ControllerSupport resolveCurrentGamepadConfigurationForStreamConfig:streamConfig];
    _lastResolvedLaunchConfig = resolved;
    _oscEnabled = resolved.virtualGamepadEnabled ? true : false;
    VLLog(LOG_I, "input.gamepad", @"gamepad.config.resolved",
          @"ControllerSupport unified config: cs=%llu device=%@ profile=%@ touchMode=%d multi=%d oscLevel=%ld oscEnabled=%d reasons=%@ physicalCount=%d activeMask=0x%x launchMask=0x%x connected=%d",
          (unsigned long long)_instanceId,
          resolved.deviceIdiom,
          resolved.profileName,
          resolved.effectiveTouchMode,
          _multiController ? 1 : 0,
          (long)resolved.oscLevel,
          _oscEnabled ? 1 : 0,
          resolved.virtualEnableReasons,
          resolved.physicalGamepadCount,
          (unsigned int)[self getActiveGamepadMask],
          streamConfig.gamepadMask,
          _connectionEstablished ? 1 : 0);
    if (_connectionEstablished && _oscEnabled && !_oscController.reportedArrival) {
        [_controllerStreamLock lock];
        @synchronized(_oscController) {
            [self reportControllerArrival:_oscController];
        }
        [_controllerStreamLock unlock];
    }
    _gyroSensitivity = tempSettings.gyroSensitivity.floatValue;
    
    if (@available(iOS 13.0, *)) {
        _controllerNavigationEnabled = ControllerNavigator.enabled;
        [ControllerNavigator configureControllerMouseWith:tempSettings];
    }
    
    _controllerGyroSwitchEnabled = oscProfile.controllerGyroSwitchMode != ControllerGyroSwitchModeDisabled;
    _gyroSwitchMode = oscProfile.controllerGyroSwitchMode;
    // _gyroSwitchMode = ControllerGyroSwitchHoldDownToActivate;
    _controllerGyroSwitchToggle = oscProfile.controllerGyroSwitchToggle;
    _controllerGyroSwitchHold = oscProfile.controllerGyroSwitchHold;
    _reverseHoldButton = oscProfile.reverseGyroHoldButton;
    _controllerGyroSwitchTogglePressed = false;
    _controllerGyroSwitchHoldPressed = false;
    
    stickMaxOffset = 0x7FFE;
    _leftStickMinOffset = oscProfile.physicalLeftStickMinOffset;
    _rightStickMinOffset = oscProfile.physicalRightStickMinOffset;

    // if(oscProfile.controllerGyroSwitchMode == ControllerGyroSwitchModeDisabled && ![self useMotionHandler]) _gyroEnabledFlag = false;
    _gyroEnabledFlag = false;
    
    // if(![self useMotionHandler]) [self->motionHandler stopMotionUpdateWithInterruptNoneGyroInput:false];
    [self->motionHandler stopMotionUpdateWithInterruptNoneGyroInput:false];
}

- (void)resetGyroInputForController:(VoidController* )voidController{
    if(voidController.hasAccelerometer) LiSendControllerMotionEvent((uint8_t)voidController.controllerNumber,LI_MOTION_TYPE_ACCEL,0,0,0);
    if(voidController.hasGyroscope) LiSendControllerMotionEvent((uint8_t)voidController.controllerNumber,LI_MOTION_TYPE_GYRO,0,0,0);
    if (@available(iOS 14.0, *)) {
        voidController.gamepad.motion.sensorsActive = false;
    }
}

- (void)stopTimerForAllControllers{
    [self stopTimerForController:_oscController];
    for(VoidController* controller in _voidControllers.allValues){
        [self stopTimerForController:controller];
    }
}

- (void)updateControllerSupport:(StreamConfiguration*)streamConfig delegate:(id<ControllerSupportDelegate>)delegate {
    VLLog(LOG_D, "input.gamepad", @"gamepad.config.updated", @"ControllerSupport updateConfig called");
    
    _gyroMode = streamConfig.gyroMode;

    [self updateCommonConfig:streamConfig];
    
    Log(LOG_I, @"Number of supported controllers connected: %d", [ControllerSupport getGamepadCount]);
    Log(LOG_I, @"Multi-controller: %d", _multiController);
    
    [self applyGyroModeSetting];
    
    [self assignControllers];
    
    VLLog(LOG_D, "input.gamepad", @"gamepad.numbers.snapshot", @"Active controllerNumbers mask=%d", _controllerNumbers);

    for(VoidController* controller in _voidControllers.allValues){
        VLLog(LOG_T, "input.gamepad", @"gamepad.dict.entry", @"Controller entry registered");
    }
    
    if([self psGyroEnabledInSetting]) [self updateFinished:_oscController];
}

-(id)initWithConfig:(StreamConfiguration*)streamConfig delegate:(id<ControllerSupportDelegate>)delegate
{
    self = [super init];
    if (self) {
        _instanceId = atomic_fetch_add_explicit(&sNextControllerSupportInstanceId, 1, memory_order_relaxed);
        VLSharedControllerSupport = self;
    }
    
#if !TARGET_OS_TV
    _isFoldable = PublicUtils.isFoldableIPhone;
#endif
    VLLog(LOG_D, "input.gamepad", @"gamepad.support.init", @"ControllerSupport initialized");
        
    _delegate = delegate;
    _controllerStreamLock = [[NSLock alloc] init];
    _voidControllers = [[NSMutableDictionary alloc] init];
    [ControllerUtil.activeStreamingGCControllers removeAllObjects];
    _controllerNumbers = 0;
    _oscEnabled = false;
#if !TARGET_OS_TV
    _gameSirG8MFiRumbler = [[GameSirG8MFiRumbler alloc] init];
    _kishiRumbler = [[KishiV3ProXLRumbler alloc] init];
#endif
    
    _captureMouse = (streamConfig.localMousePointerMode == 0);
    if (@available(iOS 14.0, tvOS 14.0, *)) {
            for (GCMouse* mouse in [GCMouse mice]) {
                [self registerMouseCallbacks:mouse];
            }
        }
    
    _controllerConnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCControllerDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
    Log(LOG_I, @"Controller connected!");
    
    GCController* controller = note.object;
    
    if (![ControllerSupport isSupportedGamepad:controller]) {
        // Ignore micro gamepads and motion controllers
        return;
    }
    
    //[self->_activeGCControllers addObject:controller];
    VoidController* voidController = [self assignController:controller];
        if (voidController) {
            // Register callbacks on the new controller
            [self registerControllerCallbacks:controller];
            
            // Report the controller arrival to the host if we're connected
            [self reportControllerArrival:voidController];
            
            // Re-evaluate the on-screen control mode
            //[self updateAutoOnScreenControlMode];
            if((self->_gyroMode == GyroModeAuto && [self externalControllersHaveGyro]) || self->_gyroMode == GyroModeAlwaysController){
                [self stopTimerForController:self->_oscController];
                [self updateTimerStateForController:voidController];
            }
            
            // Notify the delegate
            [self->_delegate gamepadPresenceChanged];
        }
}];
    
    _controllerDisconnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCControllerDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        Log(LOG_I, @"Controller disconnected!");
        
        GCController* controller = note.object;
        
        if (![ControllerSupport isSupportedGamepad:controller]) {
            // Ignore micro gamepads and motion controllers
            return;
        }
        
        [self unregisterControllerCallbacks:controller];
        
        if([ControllerUtil.activeStreamingGCControllers containsObject:controller]){
            [ControllerUtil.activeStreamingGCControllers removeObject:controller];
            self->_controllerNumbers &= ~(1 << controller.playerIndex);
        }
        Log(LOG_I, @"Unassigning controller index: %ld", (long)controller.playerIndex);
        
        VoidController* voidController = [self->_voidControllers objectForKey:[NSNumber numberWithInteger:controller.playerIndex]];
        if (voidController) {
#if !TARGET_OS_TV
            if ([self->_kishiRumbler isTargetController:controller]) {
                [self->_kishiRumbler stopAndClose];
            }
            if ([GameSirG8MFiRumbler isTargetController:controller]) {
                [self->_gameSirG8MFiRumbler stopAndClose];
            }
#endif
            [self stopTimerForController:voidController];
            
            // Stop haptics on this controller
            [self cleanupControllerHaptics:voidController];
            
            // Stop motion reports on this controller
            [self cleanupControllerMotion:voidController];
            
            // Stop battery reports on this controller
            [self cleanupControllerBattery:voidController];
            
            // Disassociate this controller from any controllers merged with it
            if (voidController.mergedWithController) {
                if(voidController.mergedWithController.mergedWithController == voidController) voidController.mergedWithController.mergedWithController = nil;
            }
            
            // Inform the server of the updated active gamepads before removing this controller
            [self updateFinished:voidController];
            
            // Re-evaluate the on-screen control mode
            //[self updateAutoOnScreenControlMode];
            
            [self->_voidControllers removeObjectForKey:@(controller.playerIndex)];
            
            if((self->_voidControllers.allValues.count == 0 || ![self externalControllersHaveGyro]) && self->_gyroMode == GyroModeAuto) [self updateTimerStateForController:self->_oscController];
            
            // Notify the delegate
            [self->_delegate gamepadPresenceChanged];
        }
    }];
    
    if (@available(iOS 14.0, tvOS 14.0, *)) {
        
        _mouseConnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCMouseDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            Log(LOG_I, @"Mouse connected!");
            
            GCMouse* mouse = note.object;
            
            // Register for mouse events
            [self registerMouseCallbacks: mouse];
            
            // Re-evaluate the on-screen control mode
            [self updateAutoOnScreenControlMode];
            
            // Notify the delegate
            [self->_delegate mousePresenceChanged];
            [self->_delegate mouseConnected];
        }];
        _mouseDisconnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCMouseDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            Log(LOG_I, @"Mouse disconnected!");
            
            GCMouse* mouse = note.object;
            
            // Unregister for mouse events
            [self unregisterMouseCallbacks: mouse];
            
            // Re-evaluate the on-screen control mode
            [self updateAutoOnScreenControlMode];
            
            // Notify the delegate
            [self->_delegate mousePresenceChanged];
        }];
        _keyboardConnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCKeyboardDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            Log(LOG_I, @"Keyboard connected!");
            
            [self->_delegate keyboardConnected];
            
            // Re-evaluate the on-screen control mode
            [self updateAutoOnScreenControlMode];
        }];
        _keyboardDisconnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCKeyboardDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            Log(LOG_I, @"Keyboard disconnected!");
            
            // Re-evaluate the on-screen control mode
            [self updateAutoOnScreenControlMode];
        }];
        //for(Controller* controller in _controllers) [self updateTimerStateForController:controller];
    }
    

    
    _oscController = [[VoidController alloc] init];
    [self initializeControllerHaptics:_oscController];
    _gyroMode = GyroModeAlwaysDevice;

    // _controllerMouseEnabledFlag = false;
    
    _gyroEnabledFlag = false;
    oscProfileMan = [OSCProfilesManager sharedManager:CGRectZero];

    [self updateCommonConfig:streamConfig];
    
    for(VoidController* voidController in _voidControllers.allValues){
        VLLog(LOG_D, "input.gamepad", @"gamepad.motion.stop_timer", @"Stopped external controller motion timer");
        [self stopTimerForController:voidController];
    }
    [self updateTimerStateForController:_oscController];

    [self assignControllers];
    
    _shallDisableGyroHotSwitch = streamConfig.gyroMode == GyroModeOff && _voidControllers.allValues.count == 0;
    VLLog(LOG_D, "input.gamepad", @"gamepad.gyro.hot_switch", @"shallDisableGyroHotSwitch=%d", _shallDisableGyroHotSwitch);
    
    
    return self;
}

-(bool)externalControllersHaveGyro{
    for(VoidController* voidController in _voidControllers.allValues){
        if(voidController.hasGyroscope || voidController.hasAccelerometer) return true;
    }
    return false;
}

-(bool)psGyroEnabledInSetting {
    uint8_t emulation = tempSettings.emulatedControllerType.intValue;
    return (emulation == ControllerEmulationPs
            || emulation == ControllerEmulationPsEnhancedHaptic
            || emulation == ControllerEmulationXboxAndPs)
            && tempSettings.gyroMode.intValue != GyroModeOff;
}

-(void)connectionEstablished {
    _connectionEstablished = YES;

    BOOL oscArrivalAttempted = NO;
    BOOL oscArrivalSucceeded = NO;
    int physicalReported = 0;

    [_controllerStreamLock lock];
    // Proactively register all connected physical controllers (including playerIndex 0)
    // using neutral LiSendControllerArrivalEvent without faking any button presses.
    for (VoidController* voidController in _voidControllers.allValues) {
        @synchronized(voidController) {
            if ([self reportControllerArrival:voidController]) {
                physicalReported++;
            }
        }
    }

    // Proactively register virtual gamepad 0 at stream startup whenever the unified
    // launch/runtime configuration indicates virtual gamepad input is enabled.
    // LiSendControllerArrivalEvent sends Sunshine arrival + a neutral zero-input MC packet,
    // so no synthetic A-button press is needed.
    if (_oscEnabled) {
        oscArrivalAttempted = YES;
        @synchronized(_oscController) {
            oscArrivalSucceeded = [self reportControllerArrival:_oscController];
        }
    }
    [_controllerStreamLock unlock];

    VLLog(LOG_I, "input.gamepad", @"gamepad.startup.arrival_complete",
          @"Startup controller arrival complete: cs=%llu device=%@ profile=%@ touchMode=%d multi=%d oscEnabled=%d reasons=%@ oscAttempted=%d oscReported=%d oscResult=%d physicalCount=%lu physicalReported=%d activeMask=0x%x launchMask=0x%x",
          (unsigned long long)_instanceId,
          _lastResolvedLaunchConfig.deviceIdiom ?: [ControllerSupport currentDeviceIdiomName],
          _lastResolvedLaunchConfig.profileName ?: @"unknown",
          _lastResolvedLaunchConfig ? _lastResolvedLaunchConfig.effectiveTouchMode : -1,
          _multiController ? 1 : 0,
          _oscEnabled ? 1 : 0,
          _lastResolvedLaunchConfig.virtualEnableReasons ?: @"unknown",
          oscArrivalAttempted ? 1 : 0,
          oscArrivalSucceeded ? 1 : 0,
          _lastArrivalResult,
          (unsigned long)_voidControllers.count,
          physicalReported,
          (unsigned int)[self getActiveGamepadMask],
          _streamConfig.gamepadMask);
    
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        self->_gyroMode = self->_streamConfig.gyroMode;
        
        [self applyGyroModeSetting];
    });
}

-(void)stopTimerForController:(VoidController* )voidController{
    [self resetGyroInputForController:voidController];
    if (@available(iOS 14.0, *)) {
        //NSLog(@"stop controller obj: %@, hasAcc %d, hasGyro %d", voidController, voidController.hasAccelerometer, voidController.hasGyroscope);
        // if(voidController.hasAccelerometer){
            [voidController.accelTimer invalidate];
            voidController.accelTimer = nil;
        // }
        // if(voidController.hasGyroscope){
            [voidController.gyroTimer invalidate];
            voidController.gyroTimer = nil;
        // }
    }
#if !TARGET_OS_TV
    if (voidController == _oscController) {
        [voidController.motionManager stopDeviceMotionUpdates];
#if VL_HAS_DEVICE_MOTION_BODY
        if (@available(iOS 27.0, *)) {
            voidController.motionManager.deviceMotionBody = nil;
        }
#endif
        _usesViewDeviceMotion = NO;
        _deviceMotionPreviousTimestamp = 0;
    }
#endif
}

- (void)applyGyroModeSetting {
    // Stop all timers to ensure a clean slate before applying the new setting.
    [self stopTimerForAllControllers];

    _gyroEnabledFlag = [self psGyroEnabledInSetting];
    switch(_gyroMode) {
        case GyroModeAlwaysController:
            // Activate timers only for physical controllers.
            for (VoidController* voidController in _voidControllers.allValues) {
                if(voidController == _oscController) break;
                [self updateTimerStateForController:voidController];
            }
            break;

        case GyroModeAuto:
            // Prefer physical controller gyros if they exist.
            if ([self externalControllersHaveGyro]) {
                for (VoidController* voidController in _voidControllers.allValues) {
                    [self updateTimerStateForController:voidController];
                }
            } else {
                // Otherwise, fall back to the device gyro.
                [self updateTimerStateForController:self->_oscController];
            }
            break;

        case GyroModeAlwaysDevice:
            // Always start the device gyro in this mode.
            [self updateTimerStateForController:self->_oscController];
            break;
            
        case GyroModeOff:
            // Do nothing, all timers are already stopped.
            break;
    }
}

- (void)updateTimerStateForOsc{
    [self updateTimerStateForController:self->_oscController];
}

-(void) cleanup
{
    [ControllerUtil stopAllDualSenseHaptics];
#if !TARGET_OS_TV
    [_gameSirG8MFiRumbler invalidate];
    [_kishiRumbler invalidate];
#endif

    if (VLSharedControllerSupport == self) {
        VLSharedControllerSupport = nil;
    }

    [[NSNotificationCenter defaultCenter] removeObserver:_controllerConnectObserver];
    [[NSNotificationCenter defaultCenter] removeObserver:_controllerDisconnectObserver];
    [[NSNotificationCenter defaultCenter] removeObserver:_mouseConnectObserver];
    [[NSNotificationCenter defaultCenter] removeObserver:_mouseDisconnectObserver];
    [[NSNotificationCenter defaultCenter] removeObserver:_keyboardConnectObserver];
    [[NSNotificationCenter defaultCenter] removeObserver:_keyboardDisconnectObserver];
    
    _controllerConnectObserver = nil;
    _controllerDisconnectObserver = nil;
    _mouseConnectObserver = nil;
    _mouseDisconnectObserver = nil;
    _keyboardConnectObserver = nil;
    _keyboardDisconnectObserver = nil;
    
    _controllerNumbers = 0;
    _oscEnabled = false;
    _connectionEstablished = NO;
    _oscController.reportedArrival = NO;
    VLLog(LOG_D, "input.gamepad", @"gamepad.support.cleanup",
          @"Cleaned up ControllerSupport (cs=%llu oscVc=%llu)",
          (unsigned long long)_instanceId,
          (unsigned long long)_oscController.instanceId);
    
    [self stopTimerForController:_oscController];
    for (VoidController* controller in [_voidControllers allValues]) {
        [self stopTimerForController:controller];
        [self cleanupControllerHaptics:controller];
        [self cleanupControllerMotion:controller];
        [self cleanupControllerBattery:controller];
    }
    [_voidControllers removeAllObjects];
    
    #if !TARGET_OS_TV
        [self cleanupControllerMotion:_oscController];
        [_oscController.motionManager stopDeviceMotionUpdates];
    #endif
    
    for (GCController* controller in [GCController controllers]) {
        if ([ControllerSupport isSupportedGamepad:controller]) {
            [self unregisterControllerCallbacks:controller];
        }
    }
    
    if (@available(iOS 14.0, tvOS 14.0, *)) {
        for (GCMouse* mouse in [GCMouse mice]) {
            [self unregisterMouseCallbacks:mouse];
        }
    }
}


- (void) dealloc
{
    if (VLSharedControllerSupport == self) {
        VLSharedControllerSupport = nil;
    }
}

@end
