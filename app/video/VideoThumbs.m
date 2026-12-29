/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "VideoThumbs.h"
#include <math.h>

static const NSUInteger kG4ThumbMaxBatch = 30;
static const NSUInteger kG4ThumbDefaultCacheMax = 330;   /* a channel list reaches 300 */
static const NSUInteger kG4ThumbMissingMax = 300;
static const CGFloat kG4VideoThumbWidth = 48.0;
static const CGFloat kG4VideoThumbHeight = 36.0;
static const CGFloat kG4ChannelAvatarSide = 36.0;

static NSImage *G4MakeScaledThumbnailUnsafe(NSData *jpegData,
                                            NSSize targetSize,
                                            BOOL cropSquare) {
    NSImage *src;
    NSSize srcSize;
    NSRect srcRect;
    NSImage *smallImg;
    NSGraphicsContext *ctx;

    if (jpegData == nil || [jpegData length] < 4
        || targetSize.width <= 0.0 || targetSize.height <= 0.0) {
        return nil;
    }

    src = [[NSImage alloc] initWithData:jpegData];
    if (src == nil) {
        return nil;
    }
    srcSize = [src size];
    if (srcSize.width <= 0.0 || srcSize.height <= 0.0) {
        [src release];
        return nil;
    }

    if (cropSquare) {
        CGFloat side = (srcSize.width < srcSize.height) ? srcSize.width : srcSize.height;
        srcRect = NSMakeRect(floor((srcSize.width - side) * 0.5),
                             floor((srcSize.height - side) * 0.5),
                             side,
                             side);
    } else {
        CGFloat targetAspect = targetSize.width / targetSize.height;
        CGFloat srcAspect = srcSize.width / srcSize.height;
        if (srcAspect > targetAspect) {
            CGFloat cropW = srcSize.height * targetAspect;
            srcRect = NSMakeRect(floor((srcSize.width - cropW) * 0.5),
                                 0.0,
                                 cropW,
                                 srcSize.height);
        } else {
            CGFloat cropH = srcSize.width / targetAspect;
            srcRect = NSMakeRect(0.0,
                                 floor((srcSize.height - cropH) * 0.5),
                                 srcSize.width,
                                 cropH);
        }
    }

    smallImg = [[NSImage alloc] initWithSize:targetSize];
    if (smallImg == nil) {
        [src release];
        return nil;
    }

    [smallImg lockFocus];
    ctx = [NSGraphicsContext currentContext];
    if (ctx != nil) {
        [ctx setImageInterpolation:NSImageInterpolationHigh];
    }
    [src drawInRect:NSMakeRect(0.0, 0.0, targetSize.width, targetSize.height)
           fromRect:srcRect
          operation:NSCompositeCopy
           fraction:1.0];
    [smallImg unlockFocus];
    [src release];

    return [smallImg autorelease];
}

NSImage *G4VideoMakeScaledThumbnail(NSData *jpegData, NSSize targetSize, BOOL cropSquare) {
    static BOOL sLoggedDecodeError = NO;
    NSImage *result = nil;

    NS_DURING
        result = G4MakeScaledThumbnailUnsafe(jpegData, targetSize, cropSquare);
    NS_HANDLER
        result = nil;
        if (!sLoggedDecodeError) {
            sLoggedDecodeError = YES;
            G4LogWrite(@"thumb decode exception: %@", [localException name]);
        }
    NS_ENDHANDLER

    return result;
}

@interface G4VideoThumbCache (Private)
- (void)_workerFetchThumbsJob:(NSDictionary *)job;
- (void)_deliverThumbsOnMainThread:(NSDictionary *)packet;
- (void)_scheduleDecodeTimerIfNeeded;
- (void)_cancelDecodeTimer;
- (void)_decodeTimerFired:(NSTimer *)timer;
- (void)_storeImage:(NSImage *)img forID:(NSString *)itemID;
- (void)_markMissingID:(NSString *)itemID;
@end

@implementation G4VideoThumbCache

- (id)initWithApi:(G4Api *)api {
    self = [super init];
    if (self != nil) {
        _api = [api retain];
        _delegate = nil;
        _requestTimeout = 15.0;
        _decodeInterval = 0.05;
        _maxCachedImages = kG4ThumbDefaultCacheMax;
        _paused = NO;

        _images = [[NSMutableDictionary alloc] init];
        _lruOrder = [[NSMutableArray alloc] init];
        _missingIDs = [[NSMutableSet alloc] init];
        _inFlightIDs = [[NSMutableSet alloc] init];
        _decodeQueue = [[NSMutableArray alloc] init];

        _listGen = 0;
        _decodeTimer = nil;
        _requestCount = 0;
        _decodeCount = 0;
    }
    return self;
}

- (void)dealloc {
    [self _cancelDecodeTimer];
    [_api release];
    [_images release];
    [_lruOrder release];
    [_missingIDs release];
    [_inFlightIDs release];
    [_decodeQueue release];
    [super dealloc];
}

- (void)setDelegate:(id)delegate {
    _delegate = delegate;
}

- (void)setRequestTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _requestTimeout = seconds;
    }
}

- (void)setDecodeInterval:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _decodeInterval = seconds;
    }
}

- (void)setMaxCachedImages:(NSUInteger)limit {
    if (limit >= 1) {
        _maxCachedImages = limit;
    }
}

- (BOOL)isPaused {
    return _paused;
}

- (void)setPaused:(BOOL)paused {
    if (_paused == paused) {
        return;
    }
    _paused = paused;
    if (_paused) {
        [self _cancelDecodeTimer];
    } else {
        [self _scheduleDecodeTimerIfNeeded];
    }
}

- (NSUInteger)cachedCount {
    return [_images count];
}

- (NSUInteger)pendingDecodeCount {
    return [_decodeQueue count];
}

- (NSInteger)requestCount {
    return _requestCount;
}

- (NSInteger)decodeCount {
    return _decodeCount;
}

- (void)resetStats {
    _requestCount = 0;
    _decodeCount = 0;
}

- (NSImage *)cachedImageForID:(NSString *)itemID {
    if (itemID == nil || [itemID length] == 0) {
        return nil;
    }
    return [_images objectForKey:itemID];
}

- (void)resetForNewList {
    _listGen += 1;
    [self _cancelDecodeTimer];
    [_decodeQueue removeAllObjects];
    [_inFlightIDs removeAllObjects];
}

- (void)requestThumbsForIDs:(NSArray *)itemIDs isChannelAvatars:(BOOL)isAvatars {
    NSMutableArray *batch;
    NSMutableSet *seen;
    NSUInteger i;
    NSUInteger count;
    NSMutableString *joined;
    NSString *urlStr;
    NSMutableDictionary *job;

    if (itemIDs == nil || [itemIDs count] == 0) {
        return;
    }

    batch = [NSMutableArray array];
    seen = [NSMutableSet set];
    count = [itemIDs count];
    for (i = 0; i < count && [batch count] < kG4ThumbMaxBatch; i++) {
        id raw = [itemIDs objectAtIndex:i];
        NSString *iid;
        if (raw == nil || ![raw isKindOfClass:[NSString class]]) {
            continue;
        }
        iid = (NSString *)raw;
        if ([iid length] == 0
            || [seen containsObject:iid]
            || [_images objectForKey:iid] != nil
            || [_missingIDs containsObject:iid]
            || [_inFlightIDs containsObject:iid]) {
            continue;
        }
        [seen addObject:iid];
        [batch addObject:iid];
    }

    if ([batch count] == 0) {
        return;
    }

    joined = [NSMutableString string];
    count = [batch count];
    for (i = 0; i < count; i++) {
        NSString *iid = [batch objectAtIndex:i];
        [_inFlightIDs addObject:iid];
        if (i > 0) {
            [joined appendString:@","];
        }
        [joined appendString:[G4Api percentEncode:iid]];
    }

    urlStr = [NSString stringWithFormat:@"%@/api/thumbs?ids=%@",
        [_api baseURL], joined];
    job = [NSMutableDictionary dictionary];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:[NSNumber numberWithDouble:_requestTimeout] forKey:@"timeout"];
    [job setObject:[NSNumber numberWithInt:(int)_listGen] forKey:@"gen"];
    [job setObject:batch forKey:@"ids"];
    [job setObject:[NSNumber numberWithBool:isAvatars] forKey:@"isAvatars"];

    _requestCount += 1;
    G4LogWrite(@"thumbs fetch count=%lu gen=%ld",
        (unsigned long)[batch count], (long)_listGen);

    [NSThread detachNewThreadSelector:@selector(_workerFetchThumbsJob:)
                             toTarget:self
                           withObject:job];
}

- (void)_workerFetchThumbsJob:(NSDictionary *)job {
    NSAutoreleasePool *pool;
    NSString *urlStr;
    NSTimeInterval timeout;
    NSURL *url;
    NSMutableURLRequest *req;
    NSURLResponse *resp;
    NSError *err;
    NSData *data;
    NSInteger httpStatus;
    id parsed;
    NSDictionary *thumbsDict;
    NSMutableDictionary *packet;

    pool = [[NSAutoreleasePool alloc] init];
    urlStr = [job objectForKey:@"url"];
    timeout = [[job objectForKey:@"timeout"] doubleValue];

    url = [NSURL URLWithString:urlStr];
    req = [NSMutableURLRequest requestWithURL:url
                                  cachePolicy:NSURLRequestReloadIgnoringCacheData
                              timeoutInterval:timeout];
    [req setHTTPMethod:@"GET"];

    resp = nil;
    err = nil;
    data = [NSURLConnection sendSynchronousRequest:req
                                 returningResponse:&resp
                                             error:&err];

    httpStatus = 0;
    if (resp != nil && [resp isKindOfClass:[NSHTTPURLResponse class]]) {
        httpStatus = [(NSHTTPURLResponse *)resp statusCode];
    }

    thumbsDict = nil;
    if (err == nil && httpStatus == 200 && data != nil && [data length] > 0) {
        parsed = [NSPropertyListSerialization
            propertyListFromData:data
                mutabilityOption:NSPropertyListImmutable
                          format:NULL
                errorDescription:NULL];
        if (parsed != nil && [parsed isKindOfClass:[NSDictionary class]]) {
            NSNumber *okNum = [(NSDictionary *)parsed objectForKey:@"ok"];
            id rawThumbs = [(NSDictionary *)parsed objectForKey:@"thumbs"];
            if (okNum != nil && [okNum boolValue]
                && rawThumbs != nil && [rawThumbs isKindOfClass:[NSDictionary class]]) {
                thumbsDict = (NSDictionary *)rawThumbs;
            }
        }
    }

    packet = [NSMutableDictionary dictionary];
    [packet setObject:[job objectForKey:@"gen"] forKey:@"gen"];
    [packet setObject:[job objectForKey:@"ids"] forKey:@"ids"];
    [packet setObject:[job objectForKey:@"isAvatars"] forKey:@"isAvatars"];
    if (thumbsDict != nil) {
        [packet setObject:thumbsDict forKey:@"thumbs"];
    }

    [self performSelectorOnMainThread:@selector(_deliverThumbsOnMainThread:)
                           withObject:packet
                        waitUntilDone:NO];
    [pool release];
}

- (void)_deliverThumbsOnMainThread:(NSDictionary *)packet {
    NSInteger gen;
    NSArray *requestedIDs;
    BOOL isAvatars;
    NSDictionary *thumbsDict;
    NSUInteger i;
    NSUInteger count;

    gen = (NSInteger)[[packet objectForKey:@"gen"] intValue];
    requestedIDs = [packet objectForKey:@"ids"];
    isAvatars = [[packet objectForKey:@"isAvatars"] boolValue];
    thumbsDict = [packet objectForKey:@"thumbs"];

    if (gen != _listGen) {
        return;
    }

    if (thumbsDict == nil) {
        /* Network/server hiccup: clear in-flight so a future list can retry. */
        count = [requestedIDs count];
        for (i = 0; i < count; i++) {
            [_inFlightIDs removeObject:[requestedIDs objectAtIndex:i]];
        }
        return;
    }

    count = [requestedIDs count];
    for (i = 0; i < count; i++) {
        NSString *iid = [requestedIDs objectAtIndex:i];
        id rawData = [thumbsDict objectForKey:iid];
        if (rawData != nil && [rawData isKindOfClass:[NSData class]]
            && [(NSData *)rawData length] > 0) {
            NSDictionary *entry = [NSDictionary dictionaryWithObjectsAndKeys:
                iid, @"id",
                rawData, @"data",
                [NSNumber numberWithBool:isAvatars], @"isAvatar",
                nil];
            [_decodeQueue addObject:entry];
        } else {
            [_inFlightIDs removeObject:iid];
            /* If server returned empty dict while paused, do not poison _missingIDs. */
            if ([thumbsDict count] > 0) {
                [self _markMissingID:iid];
            }
        }
    }

    [self _scheduleDecodeTimerIfNeeded];
}

- (void)_scheduleDecodeTimerIfNeeded {
    if (_paused || _decodeTimer != nil || [_decodeQueue count] == 0) {
        return;
    }
    /* Default run-loop mode only: never competes with live slider drags or menus. */
    _decodeTimer = [[NSTimer timerWithTimeInterval:_decodeInterval
                                            target:self
                                          selector:@selector(_decodeTimerFired:)
                                          userInfo:nil
                                           repeats:NO] retain];
    [[NSRunLoop currentRunLoop] addTimer:_decodeTimer forMode:NSDefaultRunLoopMode];
}

- (void)_cancelDecodeTimer {
    if (_decodeTimer != nil) {
        [_decodeTimer invalidate];
        [_decodeTimer autorelease];
        _decodeTimer = nil;
    }
}

- (void)_decodeTimerFired:(NSTimer *)timer {
    NSDictionary *entry;
    NSString *iid;
    NSData *jpegData;
    BOOL isAvatar;
    NSSize targetSize;
    NSImage *smallImg;

    (void)timer;
    [_decodeTimer autorelease];
    _decodeTimer = nil;

    if (_paused || [_decodeQueue count] == 0) {
        return;
    }

    /* Decode exactly ONE thumbnail per run-loop pass so playback stays smooth. */
    entry = [[[_decodeQueue objectAtIndex:0] retain] autorelease];
    [_decodeQueue removeObjectAtIndex:0];

    iid = [entry objectForKey:@"id"];
    jpegData = [entry objectForKey:@"data"];
    isAvatar = [[entry objectForKey:@"isAvatar"] boolValue];

    [_inFlightIDs removeObject:iid];

    if ([_images objectForKey:iid] == nil) {
        targetSize = isAvatar
            ? NSMakeSize(kG4ChannelAvatarSide, kG4ChannelAvatarSide)
            : NSMakeSize(kG4VideoThumbWidth, kG4VideoThumbHeight);
        smallImg = G4VideoMakeScaledThumbnail(jpegData, targetSize, isAvatar);
        if (smallImg != nil) {
            _decodeCount += 1;
            [self _storeImage:smallImg forID:iid];
            if (_delegate != nil
                && [_delegate respondsToSelector:@selector(videoThumbCache:didDecodeImageForID:)]) {
                [_delegate videoThumbCache:self didDecodeImageForID:iid];
            }
        } else {
            [self _markMissingID:iid];
        }
    }

    [self _scheduleDecodeTimerIfNeeded];
}

- (void)_storeImage:(NSImage *)img forID:(NSString *)itemID {
    NSUInteger idx;

    if (img == nil || itemID == nil) {
        return;
    }
    [_images setObject:img forKey:itemID];
    idx = [_lruOrder indexOfObject:itemID];
    if (idx != NSNotFound) {
        [_lruOrder removeObjectAtIndex:idx];
    }
    [_lruOrder addObject:itemID];
    while ([_lruOrder count] > _maxCachedImages) {
        NSString *oldest = [_lruOrder objectAtIndex:0];
        [_images removeObjectForKey:oldest];
        [_lruOrder removeObjectAtIndex:0];
    }
}

- (void)_markMissingID:(NSString *)itemID {
    if (itemID == nil) {
        return;
    }
    if ([_missingIDs count] >= kG4ThumbMissingMax) {
        [_missingIDs removeAllObjects];
    }
    [_missingIDs addObject:itemID];
}

@end
