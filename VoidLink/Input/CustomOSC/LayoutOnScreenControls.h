//
//  LayoutOnScreenControls.h
//  Moonlight
//
//  Created by Long Le on 9/26/22.
//  Copyright © 2022 Moonlight Game Streaming Project. All rights reserved.
//
//  Modified by True砖家 since 2024.6.24
//  Copyright © 2024 True砖家 @ Bilibili. All rights reserved.
//

#import <UIKit/UIKit.h>
#import "OnScreenControls.h"

@class OnScreenWidgetView;
NS_ASSUME_NONNULL_BEGIN

/**
 This object is a subclass of 'OnScreenControls' and adds additional properties and functions which allow the user to drag and drop each of the 19 on screen controller buttons in order to change their positions on screen. The object is used in the 'LayoutOnScreenControlsViewController' thus allowing the user to drag, drop, hide, unhide, on screen controller buttons.
 Note that this is in contrast to the game stream view which displays an 'OnScreenControls' object on screen that allows the app to register taps on each button as controller input. It does not (and naturally should not) allow the user to move the buttons around the screen.
 */
@interface LayoutOnScreenControls : OnScreenControls

@property UIView* _view;
@property NSMutableArray *layoutChanges;
@property (nullable) CALayer *layerBeingDragged;
@property (nonatomic, weak) UIViewController *layoutToolVC;
@property (nonatomic, assign) CGRect canvasBounds;
@property (nonatomic, readonly) BOOL legacyLayerDidMove;

- (void)cancelDrag;

- (id) initWithView:(UIView*)view controllerSup:(nullable ControllerSupport*)controllerSupport
       streamConfig:(nullable StreamConfiguration*)streamConfig oscLevel:(int)oscLevel;

- (nullable CALayer*) controllerLayerFromName:(NSString*)name;
- (BOOL) isLayer:(CALayer*)layer hoveringOverButton:(UIButton*)button;

- (void) touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event;
- (void) touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event;
- (void) touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event;
- (void) touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event;
- (void)updateGuidelinesForOnScreenWidget:(OnScreenWidgetView* )widget;
- (NSArray<NSValue *> *)snapPeerRectsExcludingWidget:(nullable OnScreenWidgetView *)excludedWidget
                                       excludingLayer:(nullable CALayer *)excludedLayer
    NS_SWIFT_NAME(snapPeerRects(excludingWidget:excludingLayer:));
- (void)showGuidelinesAtCenter:(CGPoint)center
                verticalGuideX:(CGFloat)verticalGuideX
              horizontalGuideY:(CGFloat)horizontalGuideY
               verticalIsSmart:(BOOL)verticalIsSmart
             horizontalIsSmart:(BOOL)horizontalIsSmart;
- (void)hideGuidelines;

@end

NS_ASSUME_NONNULL_END
