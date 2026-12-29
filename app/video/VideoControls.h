/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef G4_VIDEO_CONTROLS_H
#define G4_VIDEO_CONTROLS_H

#import "Compat.h"

typedef enum {
    G4VideoSymbolPlay           = 0,
    G4VideoSymbolPause          = 1,
    G4VideoSymbolBack10         = 2,
    G4VideoSymbolFwd10          = 3,
    G4VideoSymbolFullScreen     = 4,
    G4VideoSymbolExitFullScreen = 5
} G4VideoButtonSymbol;

NSString *G4VideoFormatSeconds(double seconds);
NSString *G4VideoFormatRemaining(double position, double duration);
NSString *G4VideoFormatCount(double value, NSString *singular, NSString *plural);

@interface G4VideoSymbolButton : NSButton {
    G4VideoButtonSymbol _symbol;
    BOOL _darkStyle;
}

- (G4VideoButtonSymbol)symbol;
- (void)setSymbol:(G4VideoButtonSymbol)symbol;
- (BOOL)showingPause;
- (void)setShowingPause:(BOOL)showingPause;
- (BOOL)darkStyle;
- (void)setDarkStyle:(BOOL)darkStyle;

@end

@interface G4VideoSeekSlider : NSSlider {
    BOOL _isTracking;
    id _releaseTarget;
    SEL _releaseAction;
}

- (BOOL)isTracking;
- (void)setTrackingForTest:(BOOL)tracking;
- (void)setReleaseTarget:(id)target action:(SEL)action;

@end

@interface G4VideoItemCell : NSCell {
    BOOL _raiseForTest;
}

- (BOOL)raiseForTest;
- (void)setRaiseForTest:(BOOL)flag;

+ (NSInteger)drawCount;
+ (void)resetDrawCount;
+ (NSInteger)exceptionLogCount;
+ (void)resetExceptionLogState;

@end

@interface G4FullScreenBarView : NSView
@end

@interface G4FullScreenWindow : NSWindow
@end

@interface NSObject (G4FullScreenWindowDelegate)
- (void)fullScreenWindowDidDetectMouseActivity:(NSWindow *)window;
@end

#endif
