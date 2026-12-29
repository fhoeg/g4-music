/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * QuickTime drawing view for MPlayer shared-memory YUY2 frames on Mac OS X 10.4.
 * The QuickTime sequence setup in _beginSequence is modelled on MPlayer's
 * libvo/vo_quartz.c (copyright MPlayer authors, GPL-2.0-or-later).
 */

#import "PictureView.h"
#import "Api.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

@interface PictureView (Private)
- (void)_beginSequence;
- (void)_drawFrameLocked;
@end

@implementation PictureView

+ (void)initializeQuickTime {
    EnterMovies();
}

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _seq = 0;
        _on = NO;
        _pic = NULL;
        _copy = NULL;
        _picW = 0;
        _picH = 0;
        _picSize = 0;
        _enlargeToFit = NO;
        _doubleClickTarget = nil;
        _doubleClickAction = NULL;
        _statFrames = 0;
        _statDrawSeconds = 0.0;
    }
    return self;
}

- (void)dealloc {
    [self endSequence];
    free(_copy);
    [super dealloc];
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
    free(_copy);
    _copy = NULL;
    /* QuickTime's AltiVec code on the G4 reads past the last pixel. When the
     * frame ends on (or just before) a page boundary, e.g. 256x144 = 18 pages,
     * that read leaves the shared memory and crashes: draw from a padded copy. */
    if (_pic != NULL) {
        size_t page = 4096;   /* PowerPC page size */
        size_t slack = (page - (size % page)) % page;
        if (slack < 64) {
            _copy = (unsigned char *)calloc(1, size + page);
        }
    }
    if (_pic == NULL) {
        [self setNeedsDisplay:YES];
    }
}

- (void)setEnlargeToFit:(BOOL)enlarge {
    if (_enlargeToFit != enlarge) {
        [self endSequence];
        _enlargeToFit = enlarge;
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)enlargeToFit {
    return _enlargeToFit;
}

- (void)setFrame:(NSRect)frameRect {
    [self endSequence];
    [super setFrame:frameRect];
    [self setNeedsDisplay:YES];
}

- (void)setFrameSize:(NSSize)newSize {
    [self endSequence];
    [super setFrameSize:newSize];
    [self setNeedsDisplay:YES];
}

- (void)setBoundsSize:(NSSize)newSize {
    [self endSequence];
    [super setBoundsSize:newSize];
    [self setNeedsDisplay:YES];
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

- (void)endSequence {
    if (_on) {
        CDSequenceEnd(_seq);
        _on = NO;
    }
}

- (void)_beginSequence {
    ImageDescriptionHandle h;
    MatrixRecord m;
    NSRect r;
    OSErr e;

    if (_pic == NULL || _picW <= 0 || _picH <= 0) {
        return;
    }
    r = [self fittedPictureRect];
    if (NSWidth(r) <= 0.0 || NSHeight(r) <= 0.0) {
        return;
    }
    h = (ImageDescriptionHandle)NewHandleClear(sizeof(ImageDescription));
    if (h == NULL) {
        return;
    }
    (*h)->idSize = sizeof(ImageDescription);
    (*h)->cType = kComponentVideoUnsigned;
    (*h)->version = 2;
    (*h)->vendor = 'mpla';
    (*h)->width = _picW;
    (*h)->height = _picH;
    (*h)->hRes = Long2Fix(72);
    (*h)->vRes = Long2Fix(72);
    (*h)->spatialQuality = codecLosslessQuality;
    (*h)->frameCount = 1;
    (*h)->depth = 24;
    (*h)->clutID = -1;

    SetIdentityMatrix(&m);
    ScaleMatrix(&m,
                FloatToFixed((float)(NSWidth(r) / (CGFloat)_picW)),
                FloatToFixed((float)(NSHeight(r) / (CGFloat)_picH)),
                0,
                0);
    TranslateMatrix(&m,
                    FloatToFixed((float)NSMinX(r)),
                    FloatToFixed((float)NSMinY(r)));
    e = DecompressSequenceBeginS(&_seq,
                                 h,
                                 (Ptr)(_copy != NULL ? _copy : _pic),
                                 _picSize,
                                 [self qdPort],
                                 NULL,
                                 NULL,
                                 &m,
                                 srcCopy,
                                 NULL,
                                 0,
                                 codecLosslessQuality,
                                 bestSpeedCodec);
    DisposeHandle((Handle)h);
    if (e != noErr) {
        G4LogWrite(@"qt: begin error %d", (int)e);
    }
    _on = (e == noErr);
}

- (void)_drawFrameLocked {
    CodecFlags f = 0;
    OSErr e;

    if (_pic == NULL || _picW <= 0 || _picH <= 0) {
        return;
    }
    if ([self qdPort] == NULL) {
        return;
    }
    SetPort([self qdPort]);
    if (!_on) {
        [self _beginSequence];
    }
    if (_on) {
        if (_copy != NULL) {
            memcpy(_copy, _pic, _picSize);
        }
        e = DecompressSequenceFrameWhen(_seq, (Ptr)(_copy != NULL ? _copy : _pic),
                                        _picSize, 0, &f, NULL, NULL);
        if (e != noErr) {
            G4LogWrite(@"qt: frame error %d", (int)e);
        }
        QDFlushPortBuffer([self qdPort], NULL);
    }
}

- (void)showFrame {
    double t0;
    double t1;

    if (_pic == NULL || _picW <= 0 || _picH <= 0 || ![self lockFocusIfCanDraw]) {
        return;
    }
    t0 = CFAbsoluteTimeGetCurrent();
    if (!_on) {
        [[NSColor blackColor] set];
        NSRectFill([self bounds]);
        [[NSGraphicsContext currentContext] flushGraphics];
    }
    [self _drawFrameLocked];
    [self unlockFocus];
    t1 = CFAbsoluteTimeGetCurrent();
    if (t1 >= t0) {
        _statDrawSeconds += (t1 - t0);
    }
    _statFrames += 1;
}

- (void)drawRect:(NSRect)rect {
    static BOOL sLoggedDrawError = NO;

    NS_DURING
        [[NSColor blackColor] set];
        NSRectFill(NSIntersectionRect(rect, [self bounds]));
        if (_pic != NULL && _picW > 0 && _picH > 0) {
            [[NSGraphicsContext currentContext] flushGraphics];
            [self _drawFrameLocked];
        }
    NS_HANDLER
        if (!sLoggedDrawError) {
            sLoggedDrawError = YES;
            G4LogWrite(@"PictureView drawRect exception: %@", [localException name]);
        }
    NS_ENDHANDLER
}

@end
