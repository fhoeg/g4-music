/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "ChatBubbleView.h"
#include <math.h>
#include <string.h>

static const CGFloat kBubbleMarbleSize = 28.0;
static const CGFloat kBubbleMarbleGutter = 52.0;   /* room for the tail */

/* A vertical gradient through four colour stops (CGShading; NSGradient is
 * 10.5 and later). */
typedef struct {
    CGFloat pos[4];
    CGFloat rgba[4][4];
} G4AquaStops;

static void G4AquaGradientEval(void *info, const CGFloat *inData, CGFloat *outData) {
    const G4AquaStops *g = (const G4AquaStops *)info;
    CGFloat t = inData[0];
    CGFloat u;
    int i = 0;
    int k;

    while (i < 2 && t > g->pos[i + 1]) {
        i++;
    }
    u = (t - g->pos[i]) / (g->pos[i + 1] - g->pos[i]);
    if (u < 0.0) {
        u = 0.0;
    }
    if (u > 1.0) {
        u = 1.0;
    }
    for (k = 0; k < 4; k++) {
        outData[k] = g->rgba[i][k] + (g->rgba[i + 1][k] - g->rgba[i][k]) * u;
    }
}

static void G4DrawAquaGradient(CGContextRef ctx, NSRect rect, G4AquaStops *stops) {
    CGFunctionCallbacks cb;
    CGFloat domain[2] = { 0.0, 1.0 };
    CGFloat range[8] = { 0.0, 1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 1.0 };
    CGColorSpaceRef cs;
    CGFunctionRef fn;
    CGShadingRef sh;

    if (ctx == NULL || NSWidth(rect) <= 0.0 || NSHeight(rect) <= 0.0) {
        return;
    }
    memset(&cb, 0, sizeof(cb));
    cb.version = 0;
    cb.evaluate = G4AquaGradientEval;
    cs = CGColorSpaceCreateDeviceRGB();
    if (cs == NULL) {
        return;
    }
    fn = CGFunctionCreate(stops, 1, domain, 4, range, &cb);
    if (fn != NULL) {
        sh = CGShadingCreateAxial(cs,
            CGPointMake(NSMinX(rect), NSMinY(rect)),
            CGPointMake(NSMinX(rect), NSMaxY(rect)),
            fn, false, false);
        if (sh != NULL) {
            CGContextDrawShading(ctx, sh);
            CGShadingRelease(sh);
        }
        CGFunctionRelease(fn);
    }
    CGColorSpaceRelease(cs);
}

/* An iChat word balloon: round corners and a small tail flaring from the
 * lower corner towards the speaker (right for you, left for a Mind).  Built
 * with y pointing up, then mirrored into this flipped view. */
static NSBezierPath *G4BalloonPath(NSRect r, BOOL right) {
    CGFloat R = NSHeight(r) / 2.0;
    CGFloat T;
    CGFloat x0 = NSMinX(r), x1 = NSMaxX(r), y0 = NSMinY(r), y1 = NSMaxY(r);
    NSBezierPath *p = [NSBezierPath bezierPath];
    NSAffineTransform *flip = [NSAffineTransform transform];

    if (R > 15.0) {
        R = 15.0;
    }
    T = NSHeight(r) * 0.55;
    if (T > 14.0) {
        T = 14.0;
    }
    [p moveToPoint:NSMakePoint(x0 + R, y1)];
    [p lineToPoint:NSMakePoint(x1 - R, y1)];
    [p appendBezierPathWithArcWithCenter:NSMakePoint(x1 - R, y1 - R) radius:R startAngle:90.0 endAngle:0.0 clockwise:YES];
    if (right) {
        [p lineToPoint:NSMakePoint(x1, y0 + T)];
        [p curveToPoint:NSMakePoint(x1 + 9.0, y0 + 1.5) controlPoint1:NSMakePoint(x1, y0 + 5.0) controlPoint2:NSMakePoint(x1 + 4.0, y0 + 2.0)];
        [p curveToPoint:NSMakePoint(x1 - 10.0, y0) controlPoint1:NSMakePoint(x1 + 3.0, y0 - 1.5) controlPoint2:NSMakePoint(x1 - 4.0, y0)];
        [p lineToPoint:NSMakePoint(x0 + R, y0)];
        [p appendBezierPathWithArcWithCenter:NSMakePoint(x0 + R, y0 + R) radius:R startAngle:270.0 endAngle:180.0 clockwise:YES];
    } else {
        [p lineToPoint:NSMakePoint(x1, y0 + R)];
        [p appendBezierPathWithArcWithCenter:NSMakePoint(x1 - R, y0 + R) radius:R startAngle:0.0 endAngle:-90.0 clockwise:YES];
        [p lineToPoint:NSMakePoint(x0 + 10.0, y0)];
        [p curveToPoint:NSMakePoint(x0 - 9.0, y0 + 1.5) controlPoint1:NSMakePoint(x0 + 4.0, y0) controlPoint2:NSMakePoint(x0 - 3.0, y0 - 1.5)];
        [p curveToPoint:NSMakePoint(x0, y0 + T) controlPoint1:NSMakePoint(x0 - 4.0, y0 + 2.0) controlPoint2:NSMakePoint(x0, y0 + 5.0)];
    }
    [p lineToPoint:NSMakePoint(x0, y1 - R)];
    [p appendBezierPathWithArcWithCenter:NSMakePoint(x0 + R, y1 - R) radius:R startAngle:180.0 endAngle:90.0 clockwise:YES];
    [p closePath];

    /* mirror about the rectangle's middle: y' = minY + maxY - y */
    [flip translateXBy:0.0 yBy:y0 + y1];
    [flip scaleXBy:1.0 yBy:-1.0];
    return [flip transformBezierPath:p];
}

/* Tiger 10.4-safe rounded rectangle path (bezierPathWithRoundedRect: is 10.5+). */
static NSBezierPath *G4RoundedRectPath(NSRect rect, CGFloat radius) {
    NSBezierPath *path;
    CGFloat minX = NSMinX(rect);
    CGFloat midX = NSMidX(rect);
    CGFloat maxX = NSMaxX(rect);
    CGFloat minY = NSMinY(rect);
    CGFloat maxY = NSMaxY(rect);
    CGFloat r = radius;

    if (r > NSWidth(rect) * 0.5) {
        r = NSWidth(rect) * 0.5;
    }
    if (r > NSHeight(rect) * 0.5) {
        r = NSHeight(rect) * 0.5;
    }
    if (r < 1.0) {
        return [NSBezierPath bezierPathWithRect:rect];
    }

    path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(midX, minY)];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(maxX, minY)
                                   toPoint:NSMakePoint(maxX, maxY)
                                    radius:r];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(maxX, maxY)
                                   toPoint:NSMakePoint(minX, maxY)
                                    radius:r];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(minX, maxY)
                                   toPoint:NSMakePoint(minX, minY)
                                    radius:r];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(minX, minY)
                                   toPoint:NSMakePoint(maxX, minY)
                                    radius:r];
    [path closePath];
    return path;
}

static NSSize G4MeasureText(NSString *text, NSFont *font, CGFloat maxWidth) {
    NSTextFieldCell *cell;
    NSSize sz;

    if (text == nil || [text length] == 0) {
        return NSMakeSize(20.0, 16.0);
    }
    if (maxWidth < 40.0) {
        maxWidth = 40.0;
    }
    cell = [[NSTextFieldCell alloc] initTextCell:text];
    [cell setFont:font];
    [cell setWraps:YES];
    sz = [cell cellSizeForBounds:NSMakeRect(0.0, 0.0, maxWidth, 100000.0)];
    [cell release];
    return NSMakeSize(ceil(sz.width), ceil(sz.height));
}

@implementation G4ChatBubbleView

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _messages = [[NSMutableArray alloc] init];
        _bubbleRects = [[NSMutableArray alloc] init];
        _bubbleTexts = [[NSMutableArray alloc] init];
        _marbleID = [@"blue2" copy];
        _streamingText = nil;
        _thinking = NO;
        _searching = NO;
        _thinkingFrame = 0;
        _thinkingMarbleRect = NSZeroRect;
        _contentHeight = NSHeight(frameRect);
        _clickedCopyText = nil;
    }
    return self;
}

- (void)dealloc {
    [_messages release];
    [_bubbleRects release];
    [_bubbleTexts release];
    [_marbleID release];
    [_streamingText release];
    [_clickedCopyText release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSArray *)messages { return _messages; }
- (NSString *)marbleID { return _marbleID; }
- (NSRect)thinkingMarbleRect { return _thinkingMarbleRect; }

- (void)setMarbleID:(NSString *)marbleID {
    NSString *next = [G4MarbleCache isValidMarbleID:marbleID] ? marbleID : @"blue2";
    if (![_marbleID isEqualToString:next]) {
        [_marbleID release];
        _marbleID = [next copy];
        [self setNeedsDisplay:YES];
    }
}

- (void)setMessages:(NSArray *)messages {
    [_messages removeAllObjects];
    if (messages != nil) {
        [_messages addObjectsFromArray:messages];
    }
    [self relayoutForWidth:NSWidth([self frame])];
}

- (void)appendMessageWithRole:(NSString *)role text:(NSString *)text {
    NSDictionary *entry;

    if (role == nil || text == nil) {
        return;
    }
    entry = [NSDictionary dictionaryWithObjectsAndKeys:
        role, @"role",
        text, @"text",
        nil];
    [_messages addObject:entry];
    [self relayoutForWidth:NSWidth([self frame])];
}

- (void)setStreamingText:(NSString *)text {
    [_streamingText release];
    _streamingText = (text != nil && [text length] > 0) ? [text copy] : nil;
    [self relayoutForWidth:NSWidth([self frame])];
}

- (void)setThinking:(BOOL)thinking searching:(BOOL)searching {
    _thinking = thinking;
    _searching = searching;
    if (!thinking) {
        _thinkingFrame = 0;
        _thinkingMarbleRect = NSZeroRect;
    }
    [self relayoutForWidth:NSWidth([self frame])];
}

- (void)setThinkingMarbleFrame:(NSInteger)frameIndex {
    NSInteger norm = frameIndex % G4_MARBLE_FRAME_COUNT;
    if (norm < 0) {
        norm += G4_MARBLE_FRAME_COUNT;
    }
    if (_thinking && norm != _thinkingFrame) {
        _thinkingFrame = norm;
        if (!NSIsEmptyRect(_thinkingMarbleRect)) {
            [self setNeedsDisplayInRect:_thinkingMarbleRect];
        }
    }
}

- (NSString *)_activeThinkingLabel {
    NSString *ellipsis = [NSString stringWithUTF8String:"\xE2\x80\xA6"];
    if (_searching) {
        return [NSString stringWithFormat:@"Searching the web%@", ellipsis];
    }
    return [NSString stringWithFormat:@"Thinking%@", ellipsis];
}

- (void)relayoutForWidth:(CGFloat)width {
    CGFloat w = (width >= 180.0) ? width : 360.0;
    CGFloat maxBubbleTextW = floor((w - kBubbleMarbleGutter) * 0.78) - 24.0;
    CGFloat y = 12.0;
    NSFont *msgFont = [NSFont systemFontOfSize:12.0];
    NSUInteger i;
    NSSize clipSz;
    NSView *sv;

    if (maxBubbleTextW < 100.0) {
        maxBubbleTextW = 100.0;
    }

    [_bubbleRects removeAllObjects];
    [_bubbleTexts removeAllObjects];
    _thinkingMarbleRect = NSZeroRect;

    for (i = 0; i < [_messages count]; i++) {
        NSDictionary *m = [_messages objectAtIndex:i];
        NSString *role = [m objectForKey:@"role"];
        NSString *text = [m objectForKey:@"text"];
        if (![text isKindOfClass:[NSString class]]) {
            continue;
        }
        if ([role isEqualToString:@"system"]) {
            NSRect r = NSMakeRect(14.0, y, w - 28.0, 22.0);
            [_bubbleRects addObject:[NSValue valueWithRect:r]];
            [_bubbleTexts addObject:text];
            y += 30.0;
        } else {
            NSSize ts = G4MeasureText(text, msgFont, maxBubbleTextW);
            CGFloat bw = ts.width + 26.0;
            CGFloat bh = ts.height + 14.0;
            CGFloat bx;
            if (bw < 48.0) {
                bw = 48.0;
            }
            if (bh < 30.0) {
                bh = 30.0;
            }
            if ([role isEqualToString:@"user"]) {
                bx = w - bw - 20.0;
            } else {
                bx = kBubbleMarbleGutter;
            }
            [_bubbleRects addObject:[NSValue valueWithRect:NSMakeRect(bx, y, bw, bh)]];
            [_bubbleTexts addObject:text];
            y += bh + 10.0;
        }
    }

    if (_streamingText != nil && [_streamingText length] > 0) {
        NSSize ts = G4MeasureText(_streamingText, msgFont, maxBubbleTextW);
        CGFloat bw = ts.width + 26.0;
        CGFloat bh = ts.height + 14.0;
        if (bw < 48.0) {
            bw = 48.0;
        }
        if (bh < 30.0) {
            bh = 30.0;
        }
        [_bubbleRects addObject:[NSValue valueWithRect:NSMakeRect(kBubbleMarbleGutter, y, bw, bh)]];
        [_bubbleTexts addObject:_streamingText];
        if (_thinking) {
            _thinkingMarbleRect = NSMakeRect(12.0, y + bh - kBubbleMarbleSize + 1.0, kBubbleMarbleSize, kBubbleMarbleSize);
        }
        y += bh + 10.0;
    } else if (_thinking) {
        NSString *lbl = [self _activeThinkingLabel];
        NSSize ts = G4MeasureText(lbl, msgFont, maxBubbleTextW);
        CGFloat bw = ts.width + 28.0;
        CGFloat bh = ts.height + 14.0;
        if (bw < 98.0) {
            bw = 98.0;
        }
        if (bh < 30.0) {
            bh = 30.0;
        }
        [_bubbleRects addObject:[NSValue valueWithRect:NSMakeRect(kBubbleMarbleGutter, y, bw, bh)]];
        [_bubbleTexts addObject:@""];
        _thinkingMarbleRect = NSMakeRect(12.0, y + bh - kBubbleMarbleSize + 1.0, kBubbleMarbleSize, kBubbleMarbleSize);
        y += bh + 10.0;
    }

    y += 8.0;
    _contentHeight = y;

    sv = [self superview];
    clipSz = (sv != nil) ? [sv bounds].size : NSMakeSize(w, y);
    if (_contentHeight < clipSz.height) {
        _contentHeight = clipSz.height;
    }
    [self setFrameSize:NSMakeSize(w, _contentHeight)];
    [self setNeedsDisplay:YES];
}

- (void)_drawBubbleInRect:(NSRect)rect
                     text:(NSString *)text
                   isUser:(BOOL)isUser
               isThinking:(BOOL)isThinking
                  context:(CGContextRef)ctx {
    NSBezierPath *path;
    NSRect glossRect;
    NSBezierPath *glossPath;
    NSDictionary *attrs;
    NSRect textRect;

    /* iChat-style Aqua: a saturated body that glows towards the bottom, a
     * hard white highlight across the top, a darker rim and a soft shadow.
     * Yours are neutral; a Mind's take the colour of its marble. */
    static const struct { const char *name; CGFloat r, g, b; } kTints[] = {
        { "blue",   0.26, 0.60, 0.98 }, { "amber",  1.00, 0.60, 0.12 },
        { "green",  0.30, 0.76, 0.28 }, { "red",    0.96, 0.32, 0.28 },
        { "violet", 0.66, 0.42, 0.95 }, { "teal",   0.10, 0.72, 0.76 },
        { "gold",   0.94, 0.76, 0.14 }, { "silver", 0.58, 0.67, 0.80 }
    };
    CGFloat base[3] = { 0.80, 0.82, 0.85 };      /* the user: light grey */
    G4AquaStops body = { { 0.0, 0.18, 0.55, 1.0 }, { { 0 } } };
    G4AquaStops gloss = { { 0.0, 0.33, 0.66, 1.0 },
        { { 1.0, 1.0, 1.0, 0.78 }, { 1.0, 1.0, 1.0, 0.54 },
          { 1.0, 1.0, 1.0, 0.30 }, { 1.0, 1.0, 1.0, 0.05 } } };
    CGFloat white[4];
    unsigned t, k;

    if (NSWidth(rect) <= 2.0 || NSHeight(rect) <= 2.0) {
        return;
    }
    if (!isUser) {
        base[0] = kTints[0].r; base[1] = kTints[0].g; base[2] = kTints[0].b;
        for (t = 0; t < sizeof(kTints) / sizeof(kTints[0]); t++) {
            if ([_marbleID hasPrefix:[NSString stringWithUTF8String:kTints[t].name]]) {
                base[0] = kTints[t].r; base[1] = kTints[t].g; base[2] = kTints[t].b;
            }
        }
    }
    /* a deeper rim at the top, the full colour just below it, then a glow
     * towards white at the bottom; a thinking bubble is paler all over */
    white[0] = isThinking ? 0.45 : 0.0;
    white[1] = isThinking ? 0.45 : 0.0;
    white[2] = isThinking ? 0.65 : 0.30;
    white[3] = isThinking ? 0.85 : 0.72;
    for (t = 0; t < 4; t++) {
        for (k = 0; k < 3; k++) {
            body.rgba[t][k] = base[k] + (1.0 - base[k]) * white[t];
            if (t == 0 && !isThinking) {
                body.rgba[t][k] = base[k] * 0.88;
            }
        }
        body.rgba[t][3] = 1.0;
    }

    path = G4BalloonPath(rect, isUser);

    if (ctx != NULL) {
        /* faint shadow underneath */
        CGContextSaveGState(ctx);
        CGContextSetShadow(ctx, CGSizeMake(0.0, -2.0), 2.5);
        [[NSColor colorWithCalibratedRed:body.rgba[2][0] green:body.rgba[2][1]
                                    blue:body.rgba[2][2] alpha:1.0] set];
        [path fill];
        CGContextRestoreGState(ctx);

        CGContextSaveGState(ctx);
        [path addClip];
        G4DrawAquaGradient(ctx, rect, &body);
        glossRect = NSMakeRect(NSMinX(rect) + 7.0, NSMinY(rect) + 2.0,
                               NSWidth(rect) - 14.0, 9.0);
        if (NSWidth(glossRect) > 12.0) {
            glossPath = G4RoundedRectPath(glossRect, 4.5);
            [glossPath addClip];
            G4DrawAquaGradient(ctx, glossRect, &gloss);
        }
        CGContextRestoreGState(ctx);
    } else {
        [[NSColor colorWithCalibratedRed:body.rgba[2][0] green:body.rgba[2][1]
                                    blue:body.rgba[2][2] alpha:1.0] set];
        [path fill];
    }

    /* thin outline in a darker shade of the same colour */
    [[NSColor colorWithCalibratedRed:base[0] * 0.62 green:base[1] * 0.62
                                blue:base[2] * 0.62 alpha:0.65] set];
    [path setLineWidth:0.7];
    [path stroke];

    if (text != nil && [text length] > 0) {
        NSColor *txtColor = isThinking
            ? [NSColor colorWithCalibratedWhite:0.32 alpha:1.0]
            : [NSColor colorWithCalibratedWhite:0.06 alpha:1.0];
        attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSFont systemFontOfSize:12.0], NSFontAttributeName,
            txtColor, NSForegroundColorAttributeName,
            nil];
        textRect = NSMakeRect(NSMinX(rect) + 13.0, NSMinY(rect) + 7.0,
                              NSWidth(rect) - 26.0, NSHeight(rect) - 12.0);
        if (NSWidth(textRect) > 4.0 && NSHeight(textRect) > 4.0) {
            [text drawInRect:textRect withAttributes:attrs];
        }
    }
}

- (void)_drawSystemDividerInRect:(NSRect)rect text:(NSString *)text {
    NSDictionary *attrs;
    NSSize ts;
    CGFloat midY;
    CGFloat txtX;
    CGFloat gap = 8.0;

    if (NSWidth(rect) <= 20.0 || NSHeight(rect) <= 4.0) {
        return;
    }
    attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSFont systemFontOfSize:10.0], NSFontAttributeName,
        [NSColor colorWithCalibratedWhite:0.48 alpha:1.0], NSForegroundColorAttributeName,
        nil];
    ts = [text sizeWithAttributes:attrs];
    midY = floor(NSMidY(rect)) + 0.5;
    txtX = floor(NSMidX(rect) - ts.width * 0.5);

    [[NSColor colorWithCalibratedWhite:0.80 alpha:1.0] set];
    if (txtX - gap > NSMinX(rect)) {
        [NSBezierPath strokeLineFromPoint:NSMakePoint(NSMinX(rect), midY)
                                  toPoint:NSMakePoint(txtX - gap, midY)];
    }
    if (txtX + ts.width + gap < NSMaxX(rect)) {
        [NSBezierPath strokeLineFromPoint:NSMakePoint(txtX + ts.width + gap, midY)
                                  toPoint:NSMakePoint(NSMaxX(rect), midY)];
    }
    [text drawAtPoint:NSMakePoint(txtX, floor(NSMidY(rect) - ts.height * 0.5))
       withAttributes:attrs];
}

- (void)drawRect:(NSRect)dirtyRect {
    NSGraphicsContext *gc;
    CGContextRef ctx;
    NSUInteger i;
    NSUInteger msgCount;
    NSUInteger rectCount;

    if (NSWidth([self bounds]) <= 0.0 || NSHeight([self bounds]) <= 0.0) {
        return;
    }

    [[NSColor whiteColor] set];
    NSRectFill(dirtyRect);

    gc = [NSGraphicsContext currentContext];
    ctx = (gc != nil) ? (CGContextRef)[gc graphicsPort] : NULL;

    msgCount = [_messages count];
    rectCount = [_bubbleRects count];

    for (i = 0; i < msgCount && i < rectCount; i++) {
        NSRect r = [[_bubbleRects objectAtIndex:i] rectValue];
        NSDictionary *m = [_messages objectAtIndex:i];
        NSString *role = [m objectForKey:@"role"];
        NSString *text = [m objectForKey:@"text"];
        BOOL isUser = [role isEqualToString:@"user"];
        BOOL isSystem = [role isEqualToString:@"system"];

        if (!isUser && !isSystem) {
            NSRect mRect = NSMakeRect(12.0, NSMaxY(r) - kBubbleMarbleSize + 1.0,
                                      kBubbleMarbleSize, kBubbleMarbleSize);
            if (NSIntersectsRect(mRect, dirtyRect)) {
                [[G4MarbleCache sharedCache] drawMarbleID:_marbleID
                                                    frame:0
                                                  dormant:NO
                                                   inRect:mRect];
            }
        }
        if (!NSIntersectsRect(r, dirtyRect)) {
            continue;
        }
        if (isSystem) {
            [self _drawSystemDividerInRect:r text:text];
        } else {
            [self _drawBubbleInRect:r
                               text:text
                             isUser:isUser
                         isThinking:NO
                            context:ctx];
        }
    }

    if (rectCount > msgCount) {
        NSRect r = [[_bubbleRects objectAtIndex:msgCount] rectValue];
        NSRect mRect = NSMakeRect(12.0, NSMaxY(r) - kBubbleMarbleSize + 1.0,
                                  kBubbleMarbleSize, kBubbleMarbleSize);
        if (NSIntersectsRect(mRect, dirtyRect)) {
            [[G4MarbleCache sharedCache] drawMarbleID:_marbleID
                                                frame:(_thinking ? _thinkingFrame : 0)
                                              dormant:NO
                                               inRect:mRect];
        }
        if (NSIntersectsRect(r, dirtyRect)) {
            if (_streamingText != nil && [_streamingText length] > 0) {
                [self _drawBubbleInRect:r
                                   text:_streamingText
                                 isUser:NO
                             isThinking:NO
                                context:ctx];
            } else if (_thinking) {
                [self _drawBubbleInRect:r
                                   text:[self _activeThinkingLabel]
                                 isUser:NO
                             isThinking:YES
                                context:ctx];
            }
        }
    }
}

- (NSString *)bubbleTextAtPoint:(NSPoint)pt {
    NSUInteger i;

    for (i = 0; i < [_bubbleRects count] && i < [_bubbleTexts count]; i++) {
        NSRect r = [[_bubbleRects objectAtIndex:i] rectValue];
        if (NSPointInRect(pt, r)) {
            NSString *t = [_bubbleTexts objectAtIndex:i];
            if (t != nil && [t length] > 0) {
                return t;
            }
        }
    }
    return nil;
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSPoint pt;
    NSString *hit;
    NSMenu *menu;
    NSMenuItem *item;

    if (event == nil) {
        return nil;
    }
    pt = [self convertPoint:[event locationInWindow] fromView:nil];
    hit = [self bubbleTextAtPoint:pt];
    if (hit == nil || [hit length] == 0) {
        return nil;
    }
    [_clickedCopyText release];
    _clickedCopyText = [hit copy];

    menu = [[[NSMenu alloc] initWithTitle:@"Bubble"] autorelease];
    item = [menu addItemWithTitle:@"Copy Message"
                           action:@selector(_copyClickedBubble:)
                    keyEquivalent:@""];
    [item setTarget:self];
    return menu;
}

- (void)_copyClickedBubble:(id)sender {
    NSPasteboard *pb;

    (void)sender;
    if (_clickedCopyText == nil || [_clickedCopyText length] == 0) {
        return;
    }
    pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:_clickedCopyText forType:NSStringPboardType];
}

@end
