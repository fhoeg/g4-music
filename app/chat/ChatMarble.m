/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "ChatMarble.h"

static G4MarbleCache *gSharedMarbleCache = nil;
static NSArray *gAllMarbleIDs = nil;

static NSColor *G4FallbackColorForMarble(NSString *marbleID, BOOL dormant) {
    if (dormant || marbleID == nil) {
        return [NSColor colorWithCalibratedWhite:0.65 alpha:1.0];
    }
    if ([marbleID hasPrefix:@"amber"]) {
        return [NSColor colorWithCalibratedRed:0.90 green:0.58 blue:0.12 alpha:1.0];
    }
    if ([marbleID hasPrefix:@"green"]) {
        return [NSColor colorWithCalibratedRed:0.24 green:0.72 blue:0.34 alpha:1.0];
    }
    if ([marbleID hasPrefix:@"red"]) {
        return [NSColor colorWithCalibratedRed:0.84 green:0.24 blue:0.22 alpha:1.0];
    }
    if ([marbleID hasPrefix:@"violet"]) {
        return [NSColor colorWithCalibratedRed:0.56 green:0.34 blue:0.84 alpha:1.0];
    }
    if ([marbleID hasPrefix:@"teal"]) {
        return [NSColor colorWithCalibratedRed:0.18 green:0.66 blue:0.68 alpha:1.0];
    }
    if ([marbleID hasPrefix:@"gold"]) {
        return [NSColor colorWithCalibratedRed:0.86 green:0.74 blue:0.22 alpha:1.0];
    }
    if ([marbleID hasPrefix:@"silver"]) {
        return [NSColor colorWithCalibratedWhite:0.78 alpha:1.0];
    }
    return [NSColor colorWithCalibratedRed:0.24 green:0.56 blue:0.90 alpha:1.0];
}

@implementation G4MarbleCache

+ (G4MarbleCache *)sharedCache {
    if (gSharedMarbleCache == nil) {
        gSharedMarbleCache = [[G4MarbleCache alloc] init];
    }
    return gSharedMarbleCache;
}

+ (NSArray *)allMarbleIDs {
    if (gAllMarbleIDs == nil) {
        gAllMarbleIDs = [[NSArray alloc] initWithObjects:
            @"blue0", @"blue1", @"blue2",
            @"amber0", @"amber1", @"amber2",
            @"green0", @"green1", @"green2",
            @"red0", @"red1", @"red2",
            @"violet0", @"violet1", @"violet2",
            @"teal0", @"teal1", @"teal2",
            @"gold0", @"gold1", @"gold2",
            @"silver0", @"silver1", @"silver2",
            nil];
    }
    return gAllMarbleIDs;
}

+ (NSString *)defaultMarbleForMindID:(NSString *)mindID {
    if ([mindID isEqualToString:@"dj"]) {
        return @"amber2";
    }
    if ([mindID isEqualToString:@"translator"]) {
        return @"green2";
    }
    return @"blue2";
}

+ (BOOL)isValidMarbleID:(NSString *)marbleID {
    if (marbleID == nil || [marbleID length] == 0) {
        return NO;
    }
    return [[G4MarbleCache allMarbleIDs] containsObject:marbleID];
}

- (id)init {
    NSString *resPath;

    self = [super init];
    if (self != nil) {
        resPath = [[NSBundle mainBundle] resourcePath];
        _marblesDir = (resPath != nil)
            ? [[resPath stringByAppendingPathComponent:@"marbles"] copy]
            : nil;
        _strips = [[NSMutableDictionary alloc] init];
        _dormant = [[NSMutableDictionary alloc] init];
        _missing = [[NSMutableSet alloc] init];
    }
    return self;
}

- (void)dealloc {
    [_marblesDir release];
    [_strips release];
    [_dormant release];
    [_missing release];
    [super dealloc];
}

- (void)setMarblesDirectory:(NSString *)dir {
    [_marblesDir release];
    _marblesDir = [dir copy];
    [_strips removeAllObjects];
    [_dormant removeAllObjects];
    [_missing removeAllObjects];
}

- (NSString *)marblesDirectory {
    return _marblesDir;
}

- (NSUInteger)loadedStripCount {
    return [_strips count];
}

- (NSString *)_pathForMarbleID:(NSString *)marbleID {
    NSString *useID;

    useID = [G4MarbleCache isValidMarbleID:marbleID] ? marbleID : @"blue2";
    if (_marblesDir == nil || [_marblesDir length] == 0) {
        return nil;
    }
    return [_marblesDir stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%@.png", useID]];
}

- (NSImage *)stripForMarbleID:(NSString *)marbleID {
    NSString *key;
    NSImage *img;
    NSString *path;

    key = [G4MarbleCache isValidMarbleID:marbleID] ? marbleID : @"blue2";
    img = [_strips objectForKey:key];
    if (img != nil) {
        return img;
    }
    if ([_missing containsObject:key]) {
        return nil;
    }
    path = [self _pathForMarbleID:key];
    if (path == nil || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [_missing addObject:key];
        return nil;
    }
    img = [[NSImage alloc] initWithContentsOfFile:path];
    if (img == nil) {
        [_missing addObject:key];
        return nil;
    }
    /* Ensure logical size matches exact pixel dimensions (1344x56). */
    [img setSize:NSMakeSize((CGFloat)(G4_MARBLE_FRAME_SIZE * G4_MARBLE_FRAME_COUNT),
                            (CGFloat)G4_MARBLE_FRAME_SIZE)];
    [_strips setObject:img forKey:key];
    [img release];
    return [_strips objectForKey:key];
}

- (NSImage *)dormantImageForMarbleID:(NSString *)marbleID {
    NSString *key;
    NSImage *cached;
    NSString *path;
    NSData *pngData;
    NSBitmapImageRep *srcRep;
    NSBitmapImageRep *dstRep;
    NSImage *greyImg;
    NSInteger w;
    NSInteger h;
    NSInteger x;
    NSInteger y;
    NSInteger spp;

    key = [G4MarbleCache isValidMarbleID:marbleID] ? marbleID : @"blue2";
    cached = [_dormant objectForKey:key];
    if (cached != nil) {
        return cached;
    }
    if ([_missing containsObject:key]) {
        return nil;
    }
    path = [self _pathForMarbleID:key];
    if (path == nil || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [_missing addObject:key];
        return nil;
    }

    pngData = [NSData dataWithContentsOfFile:path];
    if (pngData == nil || [pngData length] == 0) {
        [_missing addObject:key];
        return nil;
    }
    srcRep = [NSBitmapImageRep imageRepWithData:pngData];
    if (srcRep == nil) {
        return [self stripForMarbleID:key];
    }

    w = [srcRep pixelsWide];
    h = [srcRep pixelsHigh];
    spp = [srcRep samplesPerPixel];
    if (w < G4_MARBLE_FRAME_SIZE || h < G4_MARBLE_FRAME_SIZE || spp < 3) {
        return [self stripForMarbleID:key];
    }

    dstRep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                      pixelsWide:G4_MARBLE_FRAME_SIZE
                      pixelsHigh:G4_MARBLE_FRAME_SIZE
                   bitsPerSample:8
                 samplesPerPixel:4
                        hasAlpha:YES
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:(G4_MARBLE_FRAME_SIZE * 4)
                    bitsPerPixel:32];
    if (dstRep == nil) {
        return [self stripForMarbleID:key];
    }

    for (y = 0; y < G4_MARBLE_FRAME_SIZE; y++) {
        for (x = 0; x < G4_MARBLE_FRAME_SIZE; x++) {
            NSUInteger px[4];
            NSUInteger outPx[4];
            NSUInteger lum;
            NSUInteger alpha;

            px[0] = 0;
            px[1] = 0;
            px[2] = 0;
            px[3] = 255;
            [srcRep getPixel:px atX:x y:y];
            alpha = (spp >= 4) ? px[3] : 255;
            lum = (77 * px[0] + 150 * px[1] + 29 * px[2]) >> 8;
            if (lum > alpha) {
                lum = alpha;
            }
            outPx[0] = lum;
            outPx[1] = lum;
            outPx[2] = lum;
            outPx[3] = alpha;
            [dstRep setPixel:outPx atX:x y:y];
        }
    }

    greyImg = [[NSImage alloc] initWithSize:NSMakeSize((CGFloat)G4_MARBLE_FRAME_SIZE,
                                                       (CGFloat)G4_MARBLE_FRAME_SIZE)];
    [greyImg addRepresentation:dstRep];
    [dstRep release];

    [_dormant setObject:greyImg forKey:key];
    [greyImg release];
    return [_dormant objectForKey:key];
}

- (void)drawMarbleID:(NSString *)marbleID
               frame:(NSInteger)frameIndex
             dormant:(BOOL)dormant
              inRect:(NSRect)destRect {
    NSImage *img;
    NSRect srcRect;
    NSGraphicsContext *gc;
    BOOL flipped;

    if (NSWidth(destRect) <= 1.0 || NSHeight(destRect) <= 1.0) {
        return;
    }

    if (dormant) {
        img = [self dormantImageForMarbleID:marbleID];
        srcRect = NSMakeRect(0.0, 0.0,
                             (CGFloat)G4_MARBLE_FRAME_SIZE,
                             (CGFloat)G4_MARBLE_FRAME_SIZE);
    } else {
        NSInteger f = frameIndex % G4_MARBLE_FRAME_COUNT;
        if (f < 0) {
            f += G4_MARBLE_FRAME_COUNT;
        }
        img = [self stripForMarbleID:marbleID];
        srcRect = NSMakeRect((CGFloat)(f * G4_MARBLE_FRAME_SIZE), 0.0,
                             (CGFloat)G4_MARBLE_FRAME_SIZE,
                             (CGFloat)G4_MARBLE_FRAME_SIZE);
    }

    if (img == nil) {
        NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(destRect, 1.0, 1.0)];
        [G4FallbackColorForMarble(marbleID, dormant) set];
        [circle fill];
        [[NSColor colorWithCalibratedWhite:0.25 alpha:0.45] set];
        [circle setLineWidth:1.0];
        [circle stroke];
        return;
    }

    gc = [NSGraphicsContext currentContext];
    flipped = ([NSView focusView] != nil && [[NSView focusView] isFlipped]);

    [NSGraphicsContext saveGraphicsState];
    if (gc != nil) {
        [gc setImageInterpolation:NSImageInterpolationHigh];
    }
    if (flipped) {
        NSAffineTransform *xf = [NSAffineTransform transform];
        [xf translateXBy:0.0 yBy:(NSMinY(destRect) + NSMaxY(destRect))];
        [xf scaleXBy:1.0 yBy:-1.0];
        [xf concat];
    }
    [img drawInRect:destRect
           fromRect:srcRect
          operation:NSCompositeSourceOver
           fraction:1.0];
    [NSGraphicsContext restoreGraphicsState];
}

@end

@implementation G4MarbleView

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _marbleID = [@"blue2" copy];
        _frameIndex = 0;
        _dormant = NO;
    }
    return self;
}

- (void)dealloc {
    [_marbleID release];
    [super dealloc];
}

- (void)setMarbleID:(NSString *)marbleID {
    NSString *next = [G4MarbleCache isValidMarbleID:marbleID] ? marbleID : @"blue2";
    if (![_marbleID isEqualToString:next]) {
        [_marbleID release];
        _marbleID = [next copy];
        [self setNeedsDisplay:YES];
    }
}

- (NSString *)marbleID { return _marbleID; }

- (void)setFrameIndex:(NSInteger)frameIndex {
    NSInteger norm = frameIndex % G4_MARBLE_FRAME_COUNT;
    if (norm < 0) {
        norm += G4_MARBLE_FRAME_COUNT;
    }
    if (_frameIndex != norm) {
        _frameIndex = norm;
        [self setNeedsDisplay:YES];
    }
}

- (NSInteger)frameIndex { return _frameIndex; }

- (void)setDormant:(BOOL)dormant {
    if (_dormant != dormant) {
        _dormant = dormant;
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)isDormant { return _dormant; }

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = [self bounds];

    (void)dirtyRect;
    if (NSWidth(b) <= 1.0 || NSHeight(b) <= 1.0) {
        return;
    }
    [[G4MarbleCache sharedCache] drawMarbleID:_marbleID
                                        frame:_frameIndex
                                      dormant:_dormant
                                       inRect:b];
}

@end
