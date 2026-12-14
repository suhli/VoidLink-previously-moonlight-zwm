//
//  LayoutOnScreenControls.m
//  Moonlight
//
//  Created by Long Le on 9/26/22.
//  Copyright © 2022 Moonlight Game Streaming Project. All rights reserved.
//
//  Modified by True砖家 since 2024.6.24
//  Copyright © 2024 True砖家 @ Bilibili. All rights reserved.
//

#import "LayoutOnScreenControls.h"
#import "OnScreenButtonState.h"
#import "VoidLink-Swift.h"


@interface LayoutOnScreenControls ()
@end

@implementation LayoutOnScreenControls {
    
    UIButton *trashCanButton;
    UIView *horizontalGuideline;
    UIView *verticalGuideline;
    CGPoint legacyDragTouchOffset;
    BOOL legacyLayerDidMove;
}

@synthesize layerBeingDragged;
@synthesize _view;
@synthesize layoutChanges;




- (id) initWithView:(UIView*)view controllerSup:(ControllerSupport*)controllerSupport streamConfig:(StreamConfiguration*)streamConfig oscLevel:(int)oscLevel {
    
    _view = view;
#if !TARGET_OS_TV
    _view.multipleTouchEnabled = false;
#endif
    
  
    self = [super initWithView:view controllerSup:controllerSupport streamConfig:streamConfig];
    self.isLayingOut = true; // make sure the super class have a flag to tell it's currently laying out the OSCs, intead play mode.
    self._level = oscLevel;

    layoutChanges = [[NSMutableArray alloc] init];  // will contain OSC button layout changes the user has made for this profile
            
    // [self drawButtons];
    [self drawGuidelines];  // add the blue guidelines that appear when button is being tapped and dragged
    
    return self;
}

#pragma mark - Drawing

/**
 * This method overrides the superclass's drawButtons method. The purpose of this method is to create a dPad parent layer, and add the four dPad buttons to it so that the user can drag the entire dPad around, directional buttons and all, as one unit as is the expected behavior. Note that we do not want the four dPad buttons to be child layers of a CALayer parent layer on the game stream view since the touch logic implemented for the four dPad buttons on the game stream view is written assuming the dPad buttons are not children of another parent CALayer
 */
- (void) drawButtons:(OSCProfile* )profile {
    // [super regenLayerPool];
    [super setDPadCenter:profile];    // Set custom position for D-Pad here
    [super setAnalogStickPositions:profile]; // Set custom position for analog sticks here
    [super drawBumpers];
    [super drawButtons:profile];
    
    /*
     UIImage* downButtonImage = [UIImage imageNamed:@"DownButton"];
     UIImage* rightButtonImage = [UIImage imageNamed:@"RightButton"];
     UIImage* upButtonImage = [UIImage imageNamed:@"UpButton"];
     UIImage* leftButtonImage = [UIImage imageNamed:@"LeftButton"];
     */
    
    
    //  create dPad background layer
    if([self.OSCButtonLayerPool containsObject:self._upButton]){
        [self.OSCButtonLayerPool addObject:self._dPadBackground];
        self._dPadBackground.name = @"dPad";
        self._dPadBackground.frame = CGRectMake(self.D_PAD_CENTER_X,
                                                self.D_PAD_CENTER_Y,
                                                self._leftButton.frame.size.width * 2 + BUTTON_DIST,
                                                self._leftButton.frame.size.width * 2 + BUTTON_DIST);
        self._dPadBackground.position = CGPointMake(self.D_PAD_CENTER_X, self.D_PAD_CENTER_Y);    // since dPadBackground's dimensions have change after settings its width and height you need to reset its position again here
        [self.OSCButtonLayerPool addObject:self._dPadBackground];
        [_view.layer addSublayer:self._dPadBackground];
        
        // add dPad buttons to parent layer
        [self._dPadBackground addSublayer:self._downButton];
        [self._dPadBackground addSublayer:self._rightButton];
        [self._dPadBackground addSublayer:self._upButton];
        [self._dPadBackground addSublayer:self._leftButton];
    }
    
    for(CALayer* buttonLayer in self.OSCButtonLayerPool){
        // NSLog(@"layer name %@", buttonLayer.name);
    }
    
    [self resizeControllerLayerWith:self._dPadBackground and:_dPadSizeFactor];
    
    /*
    // reposition each dPad button within their parent dPadBackground layer
    self._downButton.frame = CGRectMake(self._dPadBackground.frame.size.width/3, self._dPadBackground.frame.size.height/2 + D_PAD_DIST, downButtonImage.size.width, downButtonImage.size.height);
    self._rightButton.frame = CGRectMake(self._dPadBackground.frame.size.width/2 + D_PAD_DIST, self._dPadBackground.frame.size.height/3, rightButtonImage.size.width, rightButtonImage.size.height);
    self._upButton.frame = CGRectMake(self._dPadBackground.frame.size.width/3, 0, upButtonImage.size.width, upButtonImage.size.height);
    self._leftButton.frame = CGRectMake(0, self._dPadBackground.frame.size.height/3, leftButtonImage.size.width, leftButtonImage.size.height);*/
}

/**
 * draws a horizontal and vertical line that is made visible and positioned over whichever button the user is dragging around the screen
 */
- (void) drawGuidelines {
    horizontalGuideline = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self._view.frame.size.width * 20, 2)];
    horizontalGuideline.backgroundColor = [UIColor blueColor];
    horizontalGuideline.hidden = YES;
    horizontalGuideline.userInteractionEnabled = NO;
    horizontalGuideline.layer.shadowColor = [UIColor blackColor].CGColor;
    horizontalGuideline.layer.shadowOffset = CGSizeMake(0, 0);
    horizontalGuideline.layer.shadowOpacity = 0.5;
    horizontalGuideline.layer.shadowRadius = 2;
    [self._view addSubview: horizontalGuideline];
    
    verticalGuideline = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 2, self._view.frame.size.height * 20)];
    verticalGuideline.backgroundColor = [UIColor blueColor];
    verticalGuideline.hidden = YES;
    verticalGuideline.userInteractionEnabled = NO;
    verticalGuideline.layer.shadowColor = [UIColor blackColor].CGColor;
    verticalGuideline.layer.shadowOffset = CGSizeMake(0, 0);
    verticalGuideline.layer.shadowOpacity = 0.5;
    verticalGuideline.layer.shadowRadius = 2;
    [self._view addSubview: verticalGuideline];
}

- (CGRect)effectiveCanvasBounds {
    if (self.canvasBounds.size.width > 0 && self.canvasBounds.size.height > 0) {
        return self.canvasBounds;
    }
    return self._view.bounds;
}

- (NSArray<NSValue *> *)snapPeerRectsExcludingWidget:(nullable OnScreenWidgetView *)excludedWidget
                                       excludingLayer:(nullable CALayer *)excludedLayer {
    NSMutableArray<NSValue *> *peers = [NSMutableArray array];
    for (CALayer *button in self.OSCButtonLayerPool) {
        if (button == excludedLayer || button.isHidden || button.superlayer != self._view.layer) {
            continue;
        }
        [peers addObject:[NSValue valueWithCGRect:button.frame]];
    }
    for (UIView *subview in self.layoutToolVC.view.subviews) {
        if (![subview isKindOfClass:[OnScreenWidgetView class]] || subview == excludedWidget) {
            continue;
        }
        OnScreenWidgetView *otherWidget = (OnScreenWidgetView *)subview;
        if (otherWidget.isHidden) {
            continue;
        }
        if (excludedWidget && excludedWidget.isFolder && excludedWidget.bulkMoveEnabled &&
            [excludedWidget.sequenceSet containsObject:@(otherWidget.sequence)]) {
            continue;
        }
        [peers addObject:[NSValue valueWithCGRect:otherWidget.frame]];
    }
    return peers;
}

- (void)showGuidelinesAtCenter:(CGPoint)center
                verticalGuideX:(CGFloat)verticalGuideX
              horizontalGuideY:(CGFloat)horizontalGuideY
               verticalIsSmart:(BOOL)verticalIsSmart
             horizontalIsSmart:(BOOL)horizontalIsSmart {
    CGRect canvas = [self effectiveCanvasBounds];
    BOOL showSmart = GridSnapPreferences.shared.smartGuidelinesEnabled;
    BOOL showGridSnap = GridSnapPreferences.shared.snapToGridEnabled;

    if (!isnan(horizontalGuideY) && ((horizontalIsSmart && showSmart) || (!horizontalIsSmart && showGridSnap))) {
        horizontalGuideline.frame = CGRectMake(canvas.origin.x, horizontalGuideY - 1.0, canvas.size.width, 2.0);
        horizontalGuideline.backgroundColor = horizontalIsSmart ? [UIColor systemYellowColor] : [UIColor systemTealColor];
        horizontalGuideline.hidden = NO;
    } else if (showSmart) {
        horizontalGuideline.frame = CGRectMake(canvas.origin.x, center.y - 1.0, canvas.size.width, 2.0);
        horizontalGuideline.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.55];
        horizontalGuideline.hidden = NO;
    } else {
        horizontalGuideline.hidden = YES;
    }

    if (!isnan(verticalGuideX) && ((verticalIsSmart && showSmart) || (!verticalIsSmart && showGridSnap))) {
        verticalGuideline.frame = CGRectMake(verticalGuideX - 1.0, canvas.origin.y, 2.0, canvas.size.height);
        verticalGuideline.backgroundColor = verticalIsSmart ? [UIColor systemYellowColor] : [UIColor systemTealColor];
        verticalGuideline.hidden = NO;
    } else if (showSmart) {
        verticalGuideline.frame = CGRectMake(center.x - 1.0, canvas.origin.y, 2.0, canvas.size.height);
        verticalGuideline.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.55];
        verticalGuideline.hidden = NO;
    } else {
        verticalGuideline.hidden = YES;
    }
}

- (void)hideGuidelines {
    horizontalGuideline.hidden = YES;
    verticalGuideline.hidden = YES;
    horizontalGuideline.backgroundColor = [UIColor blueColor];
    verticalGuideline.backgroundColor = [UIColor blueColor];
}

- (void)updateGuidelinesForOnScreenWidget:(OnScreenWidgetView* )widget{
    GridSnapRuntimeCoordinator *coordinator = GridSnapRuntimeCoordinator.shared;
    CGFloat vGuide = coordinator.lastVerticalGuideX;
    CGFloat hGuide = coordinator.lastHorizontalGuideY;
    BOOL vSmart = coordinator.lastVerticalIsSmart;
    BOOL hSmart = coordinator.lastHorizontalIsSmart;

    OnScreenWidgetView.isVerticallyAligned = !isnan(vGuide);
    if (!isnan(vGuide)) {
        OnScreenWidgetView.alignedX = widget.center.x;
    }
    OnScreenWidgetView.isHorizontallyAligned = !isnan(hGuide);
    if (!isnan(hGuide)) {
        OnScreenWidgetView.alignedY = widget.center.y;
    }

    [self showGuidelinesAtCenter:widget.center
                  verticalGuideX:vGuide
                horizontalGuideY:hGuide
                 verticalIsSmart:vSmart
               horizontalIsSmart:hSmart];
}

- (void) updateGuidelinesForLegacyOnScreenControls{
    if (!layerBeingDragged) {
        [self hideGuidelines];
        return;
    }
    GridSnapRuntimeCoordinator *coordinator = GridSnapRuntimeCoordinator.shared;
    [self showGuidelinesAtCenter:layerBeingDragged.position
                  verticalGuideX:coordinator.lastVerticalGuideX
                horizontalGuideY:coordinator.lastHorizontalGuideY
                 verticalIsSmart:coordinator.lastVerticalIsSmart
               horizontalIsSmart:coordinator.lastHorizontalIsSmart];
}


#pragma mark - Queries

/* used to determine whether user is dragging an OSC button (of type CALayer) over the trash can with the intent of hiding that button */
- (BOOL) isLayer:(CALayer *)layer hoveringOverButton:(UIButton *)button {
    CGRect buttonConvertedRect = [self._view convertRect:button.imageView.frame fromView:button.superview];
    
    if (CGRectIntersectsRect(layer.frame, buttonConvertedRect)) {
        return YES;
    }
    else {
        return NO;
    }
}

/* returns reference to button layer object given the button's name*/
- (CALayer*)controllerLayerFromName: (NSString*)name {
    for (CALayer *buttonLayer in self.OSCButtonLayerPool) {
        
        if ([buttonLayer.name isEqualToString:name]) {
            return buttonLayer;
        }
    }
    return nil;
}

#pragma mark - Touch 

- (void) touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    /* Reset variables related to on screen controller button drag and drop routine. These variables should be reset in 'touchesCancelled' or 'touchesEnded' but these may not be called in unaccounted-for edge cases such as when the user opens various OS-level control center related views by dragging down from the top of the screen, or dragging up from the bottom of the screen. Since Apple likes to add new control centers and new ways of opening them (i.e. Dynamic Island on iPhone 14 Pro) it's best to reset these variables here when the user is beginning a new on screen controller button drag routine  */
    
    layerBeingDragged = nil;
    horizontalGuideline.backgroundColor = [UIColor blueColor];
    verticalGuideline.backgroundColor = [UIColor blueColor];
    
    for (UITouch* touch in touches) {   // Process touch 
        
        CGPoint touchLocation = [touch locationInView:_view];
        touchLocation = [[touch view] convertPoint:touchLocation toView:nil];
        CALayer *layer = [_view.layer hitTest:touchLocation];
        
        /* Don't let user drag and move anything other than on screen controller buttons, which are CALayer types. The reason is that 'LayoutOnScreenControls' should only be responsible for managing and letting users move on screen controller buttons. Since this class's view is currently set to be set equal to the 'LayoutOnScreenControlsViewController' view it belongs to, we need to make sure touches on the VC's objects don't propagate down to 'LayoutOnScreenControls'. Weird stuff can happen to the UI buttons that belong to that VC (trash can button, undo button, save button, etc), such as them being dragged around the screen with the user's touches */
        for (UIView *subview in self._view.subviews) {
            if (subview.isHidden || !subview.isUserInteractionEnabled) {
                continue;
            }
            if (CGRectContainsPoint(subview.frame, touchLocation)) {
                if (![subview isKindOfClass:[CALayer class]]) {
                    return;
                }
            }
        }
   
        if (layer == self._upButton ||
            layer == self._downButton ||
            layer == self._leftButton ||
            layer == self._rightButton) { // don't let user drag individual dPad buttons
            layerBeingDragged = self._dPadBackground;
        }
        else if (layer == self._rightStick) {  // only let user drag right stick's background, not the inner analog stick itself
            layerBeingDragged = self._rightStickBackground;
        }
        else if (layer == self._leftStick) {  // only let user drag left stick's background, not the inner analog stick itself
            layerBeingDragged = self._leftStickBackground;
        }
        else if(layer == self._aButton ||
                layer == self._bButton ||
                layer == self._xButton ||
                layer == self._yButton ||
                layer == self._l1Button ||
                layer == self._l2Button ||
                layer == self._r1Button ||
                layer == self._r2Button ||
                layer == self._selectButton ||
                layer == self._startButton){    // we must iterates all the controller button layers manually here, to prevent other widgets being dragged accidently
            layerBeingDragged = layer;
        }
        
        if(!layerBeingDragged) return;

        CGPoint viewTouchLocation = [touch locationInView:_view];
        legacyDragTouchOffset = CGPointMake(layerBeingDragged.position.x - viewTouchLocation.x,
                                            layerBeingDragged.position.y - viewTouchLocation.y);
        legacyLayerDidMove = NO;
        [GridSnapRuntimeCoordinator.shared beginDragSession];
        
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LegacyOscCALayerSelectedNotification" object:layerBeingDragged]; // inform that a CALayer of onScreen controller has being selected
        
        /* save the name, position, and visibility of button being touched in array in case user wants to undo the change later */
        OnScreenButtonState *onScreenButtonState = [[OnScreenButtonState alloc] initWithButtonName:layerBeingDragged.name buttonType:LegacyOnScreenControls andPosition:layerBeingDragged.position];
        // add hidden attr here
        onScreenButtonState.isHidden = layerBeingDragged.isHidden;
        
        [layoutChanges addObject:onScreenButtonState];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"OSCLayoutChanged" object:self]; // lets the view controller know whether to fade the undo button in or out depending on whether there are any further OSC layout changes the user is allowed to undo
        
        /* make guide lines visible and position them over the button the user is touching */
        [self updateGuidelinesForLegacyOnScreenControls];
    }
}

- (void) touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    if (!layerBeingDragged) {
        return;
    }
    UITouch *touch = [touches anyObject];
    CGPoint touchLocation = [touch locationInView:_view];
    CGPoint proposedCenter = CGPointMake(touchLocation.x + legacyDragTouchOffset.x,
                                         touchLocation.y + legacyDragTouchOffset.y);
    NSArray<NSValue *> *peers = [self snapPeerRectsExcludingWidget:nil excludingLayer:layerBeingDragged];
    CGPoint snappedCenter = [GridSnapRuntimeCoordinator.shared snapDraggedWidgetWithProposedCenter:proposedCenter
                                                                                         widgetSize:layerBeingDragged.frame.size
                                                                                       canvasBounds:[self effectiveCanvasBounds]
                                                                                          peerRects:peers];
    legacyLayerDidMove = YES;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layerBeingDragged.position = snappedCenter;
    [self updateGuidelinesForLegacyOnScreenControls];
    [CATransaction commit];
}

- (void) touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    layerBeingDragged = nil;
    legacyLayerDidMove = NO;
    [GridSnapRuntimeCoordinator.shared endDragSession];
    [self hideGuidelines];
}

- (void) touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    layerBeingDragged = nil;
    legacyLayerDidMove = NO;
    [GridSnapRuntimeCoordinator.shared endDragSession];
    [self hideGuidelines];
}


@end
