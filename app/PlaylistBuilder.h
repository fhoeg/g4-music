/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Asynchronous song-by-song playlist builder for G4 Music (Tiger 10.4 safe).
 * Uses POST /api/match one song at a time with a 0.5 s pause between lookups,
 * skips missing/duplicate/over-limit songs, retries once after 3 s on error,
 * and stops once at most 90 s are missing from the requested length.
 */

#ifndef G4_PLAYLIST_BUILDER_H
#define G4_PLAYLIST_BUILDER_H

#import "Compat.h"
#import "Api.h"

@interface G4PlaylistBuilder : NSObject {
    G4Api *_api;
    id _delegate;
    BOOL _building;
    BOOL _isAppendMode;
    BOOL _requestInFlight;
    NSInteger _buildGen;
    NSString *_targetPlaylistID;
    NSString *_title;
    NSInteger _targetMinutes;
    NSInteger _targetSeconds;
    NSUInteger _maxTracksToAdd;
    NSArray *_candidates;
    NSUInteger _nextIndex;
    NSUInteger _checkedCount;
    NSMutableArray *_foundTracks;
    NSMutableSet *_seenTrackIDs;
    NSMutableSet *_seenSongKeys;
    NSInteger _totalSeconds;
    BOOL _retriedCurrent;
    NSTimer *_stepTimer;
    NSTimeInterval _stepDelay;
    NSTimeInterval _retryDelay;
}

- (id)initWithApi:(G4Api *)api delegate:(id)delegate;
- (void)setDelegate:(id)delegate;
- (void)setStepDelay:(NSTimeInterval)seconds;
- (void)setRetryDelay:(NSTimeInterval)seconds;

- (BOOL)isBuilding;
- (BOOL)isAppendMode;
- (NSString *)targetPlaylistID;
- (NSString *)title;
- (NSInteger)targetMinutes;
- (NSUInteger)checkedCount;
- (NSUInteger)totalCandidates;
- (NSUInteger)foundTrackCount;
- (NSInteger)totalDurationSeconds;
- (double)progressFraction;
- (NSString *)progressText;

/* Returns NO if a build is already running or parameters are invalid. */
- (BOOL)startBuildWithTitle:(NSString *)title
                    minutes:(NSInteger)minutes
                      songs:(NSArray *)songs;

/* Append matched songs to an existing local playlist (minutes == 0 means no
 * extra-duration cap, or 5..120 for extra minutes of music). */
- (BOOL)startAppendToPlaylistID:(NSString *)playlistID
                          title:(NSString *)title
                 existingTracks:(NSArray *)existingTracks
                        minutes:(NSInteger)minutes
                          songs:(NSArray *)songs;

- (void)cancel;

@end

@interface NSObject (G4PlaylistBuilderDelegate)
- (void)playlistBuilderDidUpdateProgress:(G4PlaylistBuilder *)builder;
- (void)playlistBuilder:(G4PlaylistBuilder *)builder
     didFinishWithTitle:(NSString *)title
                 tracks:(NSArray *)tracks
                message:(NSString *)message
                isError:(BOOL)isError;
- (void)playlistBuilder:(G4PlaylistBuilder *)builder
didFinishAppendingToPlaylistID:(NSString *)playlistID
                  title:(NSString *)title
                 tracks:(NSArray *)tracks
                message:(NSString *)message
                isError:(BOOL)isError;
- (void)playlistBuilderDidCancel:(G4PlaylistBuilder *)builder;
@end

#endif
