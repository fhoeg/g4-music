/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "VideoControls.h"
#import "Api.h"
#include <math.h>

NSString *G4VideoFormatSeconds(double seconds) {
    int total;
    int hours;
    int mins;
    int secs;

    if (seconds < 0.0) {
        seconds = 0.0;
    }
    total = (int)floor(seconds + 0.5);
    hours = total / 3600;
    mins = (total % 3600) / 60;
    secs = total % 60;
    if (hours > 0) {
        return [NSString stringWithFormat:@"%d:%02d:%02d", hours, mins, secs];
    }
    return [NSString stringWithFormat:@"%d:%02d", mins, secs];
}

NSString *G4VideoFormatRemaining(double position, double duration) {
    double rem;

    if (duration <= 0.0) {
        return @"-0:00";
    }
    rem = duration - position;
    if (rem < 0.0) {
        rem = 0.0;
    }
    return [NSString stringWithFormat:@"-%@", G4VideoFormatSeconds(rem)];
}

NSString *G4VideoFormatCount(double value, NSString *singular, NSString *plural) {
    if (value < 0.0) {
        return @"";
    }
    if (value >= 1000000000.0) {
        return [NSString stringWithFormat:@"%.1fB %@", value / 1000000000.0, plural];
    }
    if (value >= 10000000.0) {
        return [NSString stringWithFormat:@"%.0fM %@", floor(value / 1000000.0 + 0.5), plural];
    }
    if (value >= 1000000.0) {
        return [NSString stringWithFormat:@"%.1fM %@", value / 1000000.0, plural];
    }
    if (value >= 10000.0) {
        return [NSString stringWithFormat:@"%.0fK %@", floor(value / 1000.0 + 0.5), plural];
    }
    if (value >= 1000.0) {
        return [NSString stringWithFormat:@"%.1fK %@", value / 1000.0, plural];
    }
    if ((int)floor(value + 0.5) == 1) {
        return [NSString stringWithFormat:@"1 %@", singular];
    }
    return [NSString stringWithFormat:@"%d %@", (int)floor(value + 0.5), plural];
}

@implementation G4VideoSymbolButton

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _symbol = G4VideoSymbolPlay;
        _darkStyle = NO;
        [self setTitle:@""];
        [self setButtonType:NSMomentaryPushInButton];
        [self setBezelStyle:NSTexturedRoundedBezelStyle];
        [self setImagePosition:NSNoImage];
        [self setRefusesFirstResponder:YES];
    }
    return self;
}

- (G4VideoButtonSymbol)symbol {
    return _symbol;
}

- (void)setSymbol:(G4VideoButtonSymbol)symbol {
    if (_symbol != symbol) {
        _symbol = symbol;
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)showingPause {
    return (_symbol == G4VideoSymbolPause);
}

- (void)setShowingPause:(BOOL)showingPause {
    [self setSymbol:(showingPause ? G4VideoSymbolPause : G4VideoSymbolPlay)];
}

- (BOOL)darkStyle {
    return _darkStyle;
}

- (void)setDarkStyle:(BOOL)darkStyle {
    if (_darkStyle != darkStyle) {
        _darkStyle = darkStyle;
        [self setBordered:!darkStyle];
        [self setNeedsDisplay:YES];
    }
}

- (void)_drawUnsafeRect:(NSRect)rect {
    NSRect b;
    CGFloat cx;
    CGFloat cy;
    NSBezierPath *path;
    NSColor *glyphColor;
    id btnCell;
    BOOL highlighted;

    highlighted = NO;
    btnCell = [self cell];
    if (btnCell != nil && [btnCell respondsToSelector:@selector(isHighlighted)]) {
        highlighted = [btnCell isHighlighted];
    }

    b = [self bounds];
    if (NSWidth(b) <= 0.0 || NSHeight(b) <= 0.0) {
        return;
    }

    if (_darkStyle) {
        NSRect inset = NSInsetRect(b, 1.0, 1.0);
        if (highlighted) {
            [[NSColor colorWithCalibratedWhite:0.36 alpha:1.0] set];
        } else {
            [[NSColor colorWithCalibratedWhite:0.20 alpha:1.0] set];
        }
        NSRectFill(inset);
        [[NSColor colorWithCalibratedWhite:0.42 alpha:1.0] set];
        NSFrameRect(inset);
    } else {
        [super drawRect:rect];
    }

    cx = NSMidX(b);
    cy = NSMidY(b);

    if (_darkStyle) {
        if (![self isEnabled]) {
            glyphColor = [NSColor colorWithCalibratedWhite:0.45 alpha:1.0];
        } else if (highlighted) {
            glyphColor = [NSColor whiteColor];
        } else {
            glyphColor = [NSColor colorWithCalibratedWhite:0.92 alpha:1.0];
        }
    } else {
        if (![self isEnabled]) {
            glyphColor = [NSColor disabledControlTextColor];
        } else if (highlighted) {
            glyphColor = [NSColor blackColor];
        } else {
            glyphColor = [NSColor colorWithCalibratedWhite:0.18 alpha:1.0];
        }
    }
    [glyphColor set];

    if (_symbol == G4VideoSymbolPlay) {
        path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(cx - 4.0, cy - 6.0)];
        [path lineToPoint:NSMakePoint(cx - 4.0, cy + 6.0)];
        [path lineToPoint:NSMakePoint(cx + 6.0, cy)];
        [path closePath];
        [path fill];
    } else if (_symbol == G4VideoSymbolPause) {
        NSRectFill(NSMakeRect(cx - 5.0, cy - 5.5, 3.5, 11.0));
        NSRectFill(NSMakeRect(cx + 1.5, cy - 5.5, 3.5, 11.0));
    } else if (_symbol == G4VideoSymbolBack10) {
        path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(cx - 1.0, cy - 4.5)];
        [path lineToPoint:NSMakePoint(cx - 1.0, cy + 4.5)];
        [path lineToPoint:NSMakePoint(cx - 7.5, cy)];
        [path closePath];
        [path fill];

        path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(cx + 6.5, cy - 4.5)];
        [path lineToPoint:NSMakePoint(cx + 6.5, cy + 4.5)];
        [path lineToPoint:NSMakePoint(cx + 0.0, cy)];
        [path closePath];
        [path fill];
    } else if (_symbol == G4VideoSymbolFwd10) {
        path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(cx - 6.5, cy - 4.5)];
        [path lineToPoint:NSMakePoint(cx - 6.5, cy + 4.5)];
        [path lineToPoint:NSMakePoint(cx + 0.0, cy)];
        [path closePath];
        [path fill];

        path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(cx + 1.0, cy - 4.5)];
        [path lineToPoint:NSMakePoint(cx + 1.0, cy + 4.5)];
        [path lineToPoint:NSMakePoint(cx + 7.5, cy)];
        [path closePath];
        [path fill];
    } else if (_symbol == G4VideoSymbolFullScreen) {
        /* Four outward corner brackets */
        NSRectFill(NSMakeRect(cx - 6.5, cy + 4.0, 5.0, 1.5));
        NSRectFill(NSMakeRect(cx - 6.5, cy + 1.0, 1.5, 4.5));

        NSRectFill(NSMakeRect(cx + 1.5, cy + 4.0, 5.0, 1.5));
        NSRectFill(NSMakeRect(cx + 5.0, cy + 1.0, 1.5, 4.5));

        NSRectFill(NSMakeRect(cx - 6.5, cy - 5.5, 5.0, 1.5));
        NSRectFill(NSMakeRect(cx - 6.5, cy - 5.5, 1.5, 4.5));

        NSRectFill(NSMakeRect(cx + 1.5, cy - 5.5, 5.0, 1.5));
        NSRectFill(NSMakeRect(cx + 5.0, cy - 5.5, 1.5, 4.5));
    } else if (_symbol == G4VideoSymbolExitFullScreen) {
        /* Four inward corner brackets */
        NSRectFill(NSMakeRect(cx - 6.5, cy + 1.0, 5.0, 1.5));
        NSRectFill(NSMakeRect(cx - 3.0, cy + 1.0, 1.5, 4.5));

        NSRectFill(NSMakeRect(cx + 1.5, cy + 1.0, 5.0, 1.5));
        NSRectFill(NSMakeRect(cx + 1.5, cy + 1.0, 1.5, 4.5));

        NSRectFill(NSMakeRect(cx - 6.5, cy - 2.5, 5.0, 1.5));
        NSRectFill(NSMakeRect(cx - 3.0, cy - 5.5, 1.5, 4.5));

        NSRectFill(NSMakeRect(cx + 1.5, cy - 2.5, 5.0, 1.5));
        NSRectFill(NSMakeRect(cx + 1.5, cy - 5.5, 1.5, 4.5));
    }
}

- (void)drawRect:(NSRect)rect {
    static BOOL sLoggedBtnError = NO;

    NS_DURING
        [self _drawUnsafeRect:rect];
    NS_HANDLER
        if (!sLoggedBtnError) {
            sLoggedBtnError = YES;
            G4LogWrite(@"G4VideoSymbolButton drawRect exception: %@", [localException name]);
        }
    NS_ENDHANDLER
}

@end

@implementation G4VideoSeekSlider

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _isTracking = NO;
        _releaseTarget = nil;
        _releaseAction = NULL;
    }
    return self;
}

- (BOOL)isTracking {
    return _isTracking;
}

- (void)setTrackingForTest:(BOOL)tracking {
    _isTracking = tracking;
}

- (void)setReleaseTarget:(id)target action:(SEL)action {
    _releaseTarget = target;
    _releaseAction = action;
}

- (void)mouseDown:(NSEvent *)theEvent {
    if (![self isEnabled]) {
        return;
    }
    _isTracking = YES;
    [super mouseDown:theEvent];
    _isTracking = NO;
    if (_releaseTarget != nil && _releaseAction != NULL
        && [_releaseTarget respondsToSelector:_releaseAction]) {
        [_releaseTarget performSelector:_releaseAction withObject:self];
    }
}

@end

static NSInteger gCellDrawCount = 0;
static BOOL gCellExceptionLogged = NO;
static NSInteger gCellExceptionLogCount = 0;

static NSParagraphStyle *G4TruncatingLeftStyle(void) {
    static NSMutableParagraphStyle *sLeft = nil;
    if (sLeft == nil) {
        sLeft = [[NSMutableParagraphStyle alloc] init];
        [sLeft setAlignment:NSLeftTextAlignment];
        [sLeft setLineBreakMode:NSLineBreakByTruncatingTail];
    }
    return sLeft;
}

static NSParagraphStyle *G4TruncatingRightStyle(void) {
    static NSMutableParagraphStyle *sRight = nil;
    if (sRight == nil) {
        sRight = [[NSMutableParagraphStyle alloc] init];
        [sRight setAlignment:NSRightTextAlignment];
        [sRight setLineBreakMode:NSLineBreakByClipping];
    }
    return sRight;
}

static NSParagraphStyle *G4CenteredStyle(void) {
    static NSMutableParagraphStyle *sCenter = nil;
    if (sCenter == nil) {
        sCenter = [[NSMutableParagraphStyle alloc] init];
        [sCenter setAlignment:NSCenterTextAlignment];
        [sCenter setLineBreakMode:NSLineBreakByTruncatingTail];
    }
    return sCenter;
}

@interface G4VideoItemCell (Private)
- (void)_drawInteriorUnsafeWithFrame:(NSRect)cellFrame inView:(NSView *)controlView;
@end

@implementation G4VideoItemCell

+ (NSInteger)drawCount {
    return gCellDrawCount;
}

+ (void)resetDrawCount {
    gCellDrawCount = 0;
}

+ (NSInteger)exceptionLogCount {
    return gCellExceptionLogCount;
}

+ (void)resetExceptionLogState {
    gCellExceptionLogged = NO;
    gCellExceptionLogCount = 0;
}

- (id)init {
    self = [super initTextCell:@""];
    if (self != nil) {
        _raiseForTest = NO;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    G4VideoItemCell *copy = (G4VideoItemCell *)[super copyWithZone:zone];
    if (copy != nil) {
        copy->_raiseForTest = _raiseForTest;
    }
    return copy;
}

- (BOOL)raiseForTest {
    return _raiseForTest;
}

- (void)setRaiseForTest:(BOOL)flag {
    _raiseForTest = flag;
}

- (void)drawInteriorWithFrame:(NSRect)cellFrame inView:(NSView *)controlView {
    gCellDrawCount += 1;
    NS_DURING
        [self _drawInteriorUnsafeWithFrame:cellFrame inView:controlView];
    NS_HANDLER
        if (!gCellExceptionLogged) {
            gCellExceptionLogged = YES;
            gCellExceptionLogCount += 1;
            G4LogWrite(@"G4VideoItemCell draw exception: %@", [localException name]);
        }
    NS_ENDHANDLER
}

- (void)_drawInteriorUnsafeWithFrame:(NSRect)cellFrame inView:(NSView *)controlView {
    id obj;
    NSDictionary *dict;
    NSString *kind;
    BOOL highlighted;
    BOOL activeHighlight;
    NSColor *titleColor;
    NSColor *subColor;
    NSFont *titleFont;
    NSFont *subFont;
    NSDictionary *titleAttrs;
    NSDictionary *subAttrs;
    NSDictionary *durAttrs;
    CGFloat x;
    CGFloat w;
    CGFloat yTop;
    CGFloat yBot;

    if (_raiseForTest) {
        [NSException raise:@"G4VideoTestDrawException"
                    format:@"deliberate test exception in cell drawing"];
    }

    obj = [self objectValue];
    if (obj == nil || ![obj isKindOfClass:[NSDictionary class]]) {
        return;
    }
    dict = (NSDictionary *)obj;
    kind = [dict objectForKey:@"kind"];
    highlighted = [self isHighlighted];
    activeHighlight = NO;
    if (highlighted && controlView != nil) {
        NSWindow *win = [controlView window];
        if (win != nil && [win isKeyWindow] && [win firstResponder] == controlView) {
            activeHighlight = YES;
        }
    }

    if ([kind isEqualToString:@"more"]) {
        NSString *label = [dict objectForKey:@"title"];
        NSDictionary *moreAttrs;
        NSRect textRect;

        if (label == nil || [label length] == 0) {
            label = @"Show More";
        }
        titleColor = activeHighlight
            ? [NSColor whiteColor]
            : [NSColor colorWithCalibratedRed:0.12 green:0.32 blue:0.65 alpha:1.0];
        moreAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSFont boldSystemFontOfSize:12.0], NSFontAttributeName,
            titleColor, NSForegroundColorAttributeName,
            G4CenteredStyle(), NSParagraphStyleAttributeName,
            nil];
        textRect = NSMakeRect(NSMinX(cellFrame) + 8.0,
                              NSMinY(cellFrame) + floor((NSHeight(cellFrame) - 16.0) * 0.5),
                              NSWidth(cellFrame) - 16.0,
                              18.0);
        [label drawInRect:textRect withAttributes:moreAttrs];
        return;
    }

    titleFont = [NSFont boldSystemFontOfSize:12.0];
    subFont = [NSFont systemFontOfSize:10.0];

    {
        NSNumber *playNum = [dict objectForKey:@"playable"];
        BOOL playable = (playNum == nil) ? YES : [playNum boolValue];

        if (activeHighlight) {
            titleColor = [NSColor whiteColor];
            subColor = [NSColor colorWithCalibratedWhite:0.92 alpha:1.0];
        } else if (highlighted) {
            if (!playable) {
                titleColor = [NSColor colorWithCalibratedWhite:0.38 alpha:1.0];
                subColor = [NSColor colorWithCalibratedWhite:0.38 alpha:1.0];
            } else {
                titleColor = [NSColor controlTextColor];
                subColor = [NSColor colorWithCalibratedWhite:0.25 alpha:1.0];
            }
        } else if (!playable) {
            titleColor = [NSColor disabledControlTextColor];
            subColor = [NSColor disabledControlTextColor];
        } else {
            titleColor = [NSColor controlTextColor];
            subColor = [NSColor colorWithCalibratedWhite:0.42 alpha:1.0];
        }
    }

    titleAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        titleFont, NSFontAttributeName,
        titleColor, NSForegroundColorAttributeName,
        G4TruncatingLeftStyle(), NSParagraphStyleAttributeName,
        nil];
    subAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        subFont, NSFontAttributeName,
        subColor, NSForegroundColorAttributeName,
        G4TruncatingLeftStyle(), NSParagraphStyleAttributeName,
        nil];

    /* Left gutter: playing marker (4..14) + thumbnail slot (16..64), text starts at 70. */
    if ([[dict objectForKey:@"isPlaying"] boolValue]) {
        NSBezierPath *tri;
        CGFloat mx = NSMinX(cellFrame) + 4.0;
        CGFloat my = NSMinY(cellFrame) + floor(NSHeight(cellFrame) * 0.5);

        [(activeHighlight ? [NSColor whiteColor] : [NSColor colorWithCalibratedWhite:0.15 alpha:1.0]) set];
        tri = [NSBezierPath bezierPath];
        [tri moveToPoint:NSMakePoint(mx, my - 4.5)];
        [tri lineToPoint:NSMakePoint(mx, my + 4.5)];
        [tri lineToPoint:NSMakePoint(mx + 7.0, my)];
        [tri closePath];
        [tri fill];
    }

    {
        BOOL isChannel = [kind isEqualToString:@"channel"];
        CGFloat thumbW = isChannel ? 36.0 : 48.0;
        CGFloat thumbH = 36.0;
        CGFloat thumbX = NSMinX(cellFrame) + (isChannel ? 22.0 : 16.0);
        CGFloat thumbY = NSMinY(cellFrame) + floor((NSHeight(cellFrame) - thumbH) * 0.5);
        NSRect imgRect = NSMakeRect(thumbX, thumbY, thumbW, thumbH);
        id thumbObj = [dict objectForKey:@"thumbnail"];

        if (thumbObj != nil && [thumbObj isKindOfClass:[NSImage class]]) {
            NSImage *thumb = (NSImage *)thumbObj;
            NSPoint pt = (controlView != nil && [controlView isFlipped])
                ? NSMakePoint(NSMinX(imgRect), NSMaxY(imgRect))
                : NSMakePoint(NSMinX(imgRect), NSMinY(imgRect));
            /* No fromRect: Tiger need not read NSZeroRect as "all of it". */
            [thumb compositeToPoint:pt operation:NSCompositeCopy];
            [(activeHighlight
                ? [NSColor colorWithCalibratedWhite:0.85 alpha:1.0]
                : [NSColor colorWithCalibratedWhite:0.55 alpha:1.0]) set];
            NSFrameRect(imgRect);
        } else {
            [(activeHighlight
                ? [NSColor colorWithCalibratedWhite:0.30 alpha:1.0]
                : [NSColor colorWithCalibratedWhite:0.86 alpha:1.0]) set];
            NSRectFill(imgRect);
            [(activeHighlight
                ? [NSColor colorWithCalibratedWhite:0.65 alpha:1.0]
                : [NSColor colorWithCalibratedWhite:0.72 alpha:1.0]) set];
            NSFrameRect(imgRect);
        }
    }

    x = NSMinX(cellFrame) + 70.0;
    w = NSWidth(cellFrame) - 76.0;
    if (w < 20.0) {
        w = 20.0;
    }
    /* NSTableView is flipped: smaller Y is top of row. */
    yTop = NSMinY(cellFrame) + 5.0;
    yBot = NSMinY(cellFrame) + 23.0;

    {
        NSString *title = [dict objectForKey:@"title"];
        if (title == nil) {
            title = @"";
        }
        [title drawInRect:NSMakeRect(x, yTop, w, 16.0) withAttributes:titleAttrs];
    }

    {
        NSString *subtitle = [dict objectForKey:@"subtitle"];
        NSString *durText = [dict objectForKey:@"durationText"];
        CGFloat durW = 0.0;

        if (subtitle == nil) {
            subtitle = @"";
        }
        if (durText != nil && [durText length] > 0) {
            durAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                subFont, NSFontAttributeName,
                subColor, NSForegroundColorAttributeName,
                G4TruncatingRightStyle(), NSParagraphStyleAttributeName,
                nil];
            durW = [durText sizeWithAttributes:durAttrs].width + 6.0;
            if (durW < 34.0) {
                durW = 34.0;
            }
            if (durW > w * 0.45) {
                durW = floor(w * 0.45);
            }
            [durText drawInRect:NSMakeRect(x + w - durW, yBot, durW, 14.0)
                 withAttributes:durAttrs];
        }
        if ([subtitle length] > 0) {
            CGFloat subW = w - (durW > 0.0 ? (durW + 6.0) : 0.0);
            if (subW > 10.0) {
                [subtitle drawInRect:NSMakeRect(x, yBot, subW, 14.0)
                      withAttributes:subAttrs];
            }
        }
    }
}

@end

@implementation G4FullScreenBarView

- (BOOL)isOpaque {
    return YES;
}

- (BOOL)mouseDownCanMoveWindow {
    return NO;
}

- (void)drawRect:(NSRect)rect {
    static BOOL sLoggedBarError = NO;

    NS_DURING
        NSRect b = [self bounds];
        [[NSColor colorWithCalibratedWhite:0.12 alpha:1.0] set];
        NSRectFill(NSIntersectionRect(rect, b));
        [[NSColor colorWithCalibratedWhite:0.28 alpha:1.0] set];
        NSRectFill(NSMakeRect(NSMinX(b), NSMaxY(b) - 1.0, NSWidth(b), 1.0));
    NS_HANDLER
        if (!sLoggedBarError) {
            sLoggedBarError = YES;
            G4LogWrite(@"G4FullScreenBarView drawRect exception: %@", [localException name]);
        }
    NS_ENDHANDLER
}

@end

@implementation G4FullScreenWindow

- (BOOL)canBecomeKeyWindow {
    return YES;
}

- (BOOL)canBecomeMainWindow {
    return YES;
}

- (void)_notifyMouseActivity {
    id del = [self delegate];
    if (del != nil
        && [del respondsToSelector:@selector(fullScreenWindowDidDetectMouseActivity:)]) {
        [del fullScreenWindowDidDetectMouseActivity:self];
    }
}

- (void)mouseMoved:(NSEvent *)theEvent {
    [self _notifyMouseActivity];
    [super mouseMoved:theEvent];
}

- (void)mouseDown:(NSEvent *)theEvent {
    [self _notifyMouseActivity];
    [super mouseDown:theEvent];
}

@end
