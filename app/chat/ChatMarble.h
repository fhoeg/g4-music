/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Lazy marble strip loader and desaturated dormant frame cache for G4 Chat.
 * Each marble PNG in Resources/marbles/<colour><0..2>.png is a 1344x56 RGBA
 * strip of 24 frames (56x56 each). Strips are loaded lazily on first use and
 * the greyscale dormant frame is computed once per marble.
 */

#ifndef G4_CHAT_MARBLE_H
#define G4_CHAT_MARBLE_H

#import "Compat.h"

#define G4_MARBLE_FRAME_SIZE 56
#define G4_MARBLE_FRAME_COUNT 24

@interface G4MarbleCache : NSObject {
    NSString *_marblesDir;
    NSMutableDictionary *_strips;   /* marbleID -> NSImage (1344x56) */
    NSMutableDictionary *_dormant;  /* marbleID -> NSImage (56x56 grey) */
    NSMutableSet *_missing;         /* marbleIDs whose PNG was not found */
}

+ (G4MarbleCache *)sharedCache;
+ (NSArray *)allMarbleIDs;
+ (NSString *)defaultMarbleForMindID:(NSString *)mindID;
+ (BOOL)isValidMarbleID:(NSString *)marbleID;

- (void)setMarblesDirectory:(NSString *)dir;
- (NSString *)marblesDirectory;
- (NSUInteger)loadedStripCount;

/* Lazy accessors */
- (NSImage *)stripForMarbleID:(NSString *)marbleID;
- (NSImage *)dormantImageForMarbleID:(NSString *)marbleID;

/* Tiger-safe drawing (handles both flipped and unflipped views, never raises). */
- (void)drawMarbleID:(NSString *)marbleID
               frame:(NSInteger)frameIndex
             dormant:(BOOL)dormant
              inRect:(NSRect)destRect;

@end

/* Lightweight single-marble view so dirty invalidation stays strictly local. */
@interface G4MarbleView : NSView {
    NSString *_marbleID;
    NSInteger _frameIndex;
    BOOL _dormant;
}

- (void)setMarbleID:(NSString *)marbleID;
- (NSString *)marbleID;
- (void)setFrameIndex:(NSInteger)frameIndex;
- (NSInteger)frameIndex;
- (void)setDormant:(BOOL)dormant;
- (BOOL)isDormant;

@end

#endif
