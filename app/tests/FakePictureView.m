/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

/* MacBook test stand-in for PictureView (replaces Tiger QuickTime/NSQuickDrawView).
 * Compiled with -DG4_FAKE_PICTURE_VIEW by app/tests/run.sh.
 */

#import "PictureView.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

@implementation PictureView

+ (void)initializeQuickTime {
    /* No-op on modern macOS test host. */
}

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _pic = NULL;
        _picW = 0;
        _picH = 0;
        _picSize = 0;
        _enlargeToFit = NO;
        _doubleClickTarget = nil;
        _doubleClickAction = NULL;
        _statFrames = 0;
        _statDrawSeconds = 0.0;
        _renderCount = 0;
        _drawRectFrameCount = 0;
        _endCount = 0;
    }
    return self;
}

- (BOOL)mouseDownCanMoveWindow {
    return NO;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)theEvent {
    (void)theEvent;
    return YES;
}

- (void)setDoubleClickTarget:(id)target action:(SEL)action {
    _doubleClickTarget = target;
    _doubleClickAction = action;
}

- (void)mouseDown:(NSEvent *)theEvent {
    if (theEvent != nil && [theEvent clickCount] == 2) {
        if (_doubleClickTarget != nil && _doubleClickAction != NULL
            && [_doubleClickTarget respondsToSelector:_doubleClickAction]) {
            [_doubleClickTarget performSelector:_doubleClickAction withObject:self];
            return;
        }
    }
    [super mouseDown:theEvent];
}

- (void)setBuffer:(unsigned char *)buf
            width:(int)width
           height:(int)height
             size:(size_t)size {
    [self endSequence];
    _pic = buf;
    _picW = width;
    _picH = height;
    _picSize = size;
    [self setNeedsDisplay:YES];
}

- (void)setEnlargeToFit:(BOOL)enlarge {
    if (_enlargeToFit != enlarge) {
        [self endSequence];
        _enlargeToFit = enlarge;
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)enlargeToFit { return _enlargeToFit; }

- (void)endSequence {
    _endCount += 1;
}

- (void)showFrame {
    double t0;
    double t1;

    if (_pic == NULL || _picW <= 0 || _picH <= 0) {
        return;
    }
    t0 = CFAbsoluteTimeGetCurrent();
    _renderCount += 1;
    [self setNeedsDisplay:YES];
    t1 = CFAbsoluteTimeGetCurrent();
    if (t1 >= t0) {
        _statDrawSeconds += (t1 - t0);
    }
    _statFrames += 1;
}

- (void)takeDrawStatsFrames:(NSInteger *)outFrames meanMs:(double *)outMeanMs {
    NSInteger frames = _statFrames;
    double sum = _statDrawSeconds;

    _statFrames = 0;
    _statDrawSeconds = 0.0;
    if (outFrames != NULL) {
        *outFrames = frames;
    }
    if (outMeanMs != NULL) {
        *outMeanMs = (frames > 0) ? ((sum * 1000.0) / (double)frames) : 0.0;
    }
}

- (NSRect)fittedPictureRect {
    NSRect b;
    CGFloat sx;
    CGFloat sy;
    CGFloat s;
    CGFloat w;
    CGFloat h;

    b = [self bounds];
    if (_picW <= 0 || _picH <= 0 || NSWidth(b) <= 0.0 || NSHeight(b) <= 0.0) {
        return NSZeroRect;
    }
    sx = NSWidth(b) / (CGFloat)_picW;
    sy = NSHeight(b) / (CGFloat)_picH;
    s = (sx < sy) ? sx : sy;
    if (!_enlargeToFit && s > 1.0) {
        s = 1.0;
    }
    w = floor((CGFloat)_picW * s);
    h = floor((CGFloat)_picH * s);
    if (w < 1.0) {
        w = 1.0;
    }
    if (h < 1.0) {
        h = 1.0;
    }
    return NSMakeRect(floor((NSWidth(b) - w) * 0.5),
                      floor((NSHeight(b) - h) * 0.5),
                      w,
                      h);
}

- (void)drawRect:(NSRect)rect {
    NSRect r;

    [[NSColor blackColor] set];
    NSRectFill(NSIntersectionRect(rect, [self bounds]));

    if (_pic != NULL && _picW > 0 && _picH > 0) {
        r = [self fittedPictureRect];
        if (NSWidth(r) > 0.0 && NSHeight(r) > 0.0) {
            _drawRectFrameCount += 1;
            [[NSColor colorWithCalibratedRed:0.16 green:0.32 blue:0.52 alpha:1.0] set];
            NSRectFill(r);
            [[NSColor colorWithCalibratedRed:0.85 green:0.72 blue:0.25 alpha:1.0] set];
            NSFrameRect(NSInsetRect(r, 8.0, 8.0));
        }
    }
}

- (int)picWidth { return _picW; }
- (int)picHeight { return _picH; }
- (NSInteger)renderCount { return _renderCount; }
- (NSInteger)drawRectFrameCount { return _drawRectFrameCount; }
- (NSInteger)endCount { return _endCount; }

- (void)resetStats {
    _renderCount = 0;
    _drawRectFrameCount = 0;
    _endCount = 0;
    _statFrames = 0;
    _statDrawSeconds = 0.0;
}

@end
