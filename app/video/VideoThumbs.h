/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef G4_VIDEO_THUMBS_H
#define G4_VIDEO_THUMBS_H

#import "Compat.h"
#import "Api.h"

NSImage *G4VideoMakeScaledThumbnail(NSData *jpegData, NSSize targetSize, BOOL cropSquare);

@interface G4VideoThumbCache : NSObject {
    G4Api *_api;
    id _delegate;
    NSTimeInterval _requestTimeout;
    NSTimeInterval _decodeInterval;
    NSUInteger _maxCachedImages;
    BOOL _paused;

    NSMutableDictionary *_images;       /* itemID -> pre-scaled NSImage */
    NSMutableArray *_lruOrder;          /* oldest first */
    NSMutableSet *_missingIDs;          /* known missing / invalid IDs */
    NSMutableSet *_inFlightIDs;         /* currently requested or queued */
    NSMutableArray *_decodeQueue;       /* dicts: id, data, isAvatar */

    NSInteger _listGen;
    NSTimer *_decodeTimer;

    /* Test inspection counters */
    NSInteger _requestCount;
    NSInteger _decodeCount;
}

- (id)initWithApi:(G4Api *)api;
- (void)setDelegate:(id)delegate;
- (void)setRequestTimeout:(NSTimeInterval)seconds;
- (void)setDecodeInterval:(NSTimeInterval)seconds;
- (void)setMaxCachedImages:(NSUInteger)limit;
- (void)setPaused:(BOOL)paused;
- (BOOL)isPaused;

- (void)resetForNewList;
- (void)requestThumbsForIDs:(NSArray *)itemIDs isChannelAvatars:(BOOL)isAvatars;
- (NSImage *)cachedImageForID:(NSString *)itemID;

- (NSUInteger)cachedCount;
- (NSUInteger)pendingDecodeCount;
- (NSInteger)requestCount;
- (NSInteger)decodeCount;
- (void)resetStats;

@end

@interface NSObject (G4VideoThumbCacheDelegate)
- (void)videoThumbCache:(G4VideoThumbCache *)cache
      didDecodeImageForID:(NSString *)itemID;
@end

#endif
