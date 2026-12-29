/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef G4_PICTURE_VIEW_H
#define G4_PICTURE_VIEW_H

#import "Compat.h"
#include <stddef.h>

#ifdef G4_FAKE_PICTURE_VIEW
@interface PictureView : NSView {
    unsigned char *_pic;
    int _picW;
    int _picH;
    size_t _picSize;
    BOOL _enlargeToFit;
    id _doubleClickTarget;
    SEL _doubleClickAction;
    NSInteger _statFrames;
    double _statDrawSeconds;
    NSInteger _renderCount;
    NSInteger _drawRectFrameCount;
    NSInteger _endCount;
}
#else
#import <QuickTime/QuickTime.h>
@interface PictureView : NSQuickDrawView {
    ImageSequence _seq;
    BOOL _on;
    unsigned char *_pic;
    unsigned char *_copy;  /* padded copy of _pic, only when needed */
    int _picW;
    int _picH;
    size_t _picSize;
    BOOL _enlargeToFit;
    id _doubleClickTarget;
    SEL _doubleClickAction;
    NSInteger _statFrames;
    double _statDrawSeconds;
}
#endif

+ (void)initializeQuickTime;

- (void)setBuffer:(unsigned char *)buf
            width:(int)width
           height:(int)height
             size:(size_t)size;
- (void)setEnlargeToFit:(BOOL)enlarge;
- (BOOL)enlargeToFit;
- (void)setDoubleClickTarget:(id)target action:(SEL)action;
- (void)endSequence;
- (void)showFrame;
- (NSRect)fittedPictureRect;
- (void)takeDrawStatsFrames:(NSInteger *)outFrames meanMs:(double *)outMeanMs;

#ifdef G4_FAKE_PICTURE_VIEW
- (int)picWidth;
- (int)picHeight;
- (NSInteger)renderCount;
- (NSInteger)drawRectFrameCount;
- (NSInteger)endCount;
- (void)resetStats;
#endif

@end

#endif
