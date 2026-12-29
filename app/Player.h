/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef G4_PLAYER_H
#define G4_PLAYER_H

#import "Compat.h"
#import "Api.h"
#import <QTKit/QTKit.h>

typedef enum {
    G4PlayerStateStopped = 0,
    G4PlayerStateLoading = 1,
    G4PlayerStatePlaying = 2,
    G4PlayerStatePaused  = 3
} G4PlayerState;

@interface G4Player : NSObject {
    G4Api *_api;
    id _delegate;
    NSMutableArray *_queue;
    NSInteger _currentIndex;
    G4PlayerState _state;
    QTMovie *_movie;

    NSInteger _playGen;
    BOOL _prepareInFlight;
    BOOL _hasPendingPrepare;
    NSString *_pendingTrackID;
    NSArray *_pendingNextIDs;
    BOOL _pendingRetry;
    NSInteger _pendingGen;

    NSTimer *_pollTimer;
    NSTimer *_watchdogTimer;
    NSTimeInterval _pollInterval;
    NSTimeInterval _stallTimeout;

    NSInteger _loadingElapsed;
    BOOL _hasLoadingElapsed;
    BOOL _pausedWhileLoading;

    NSString *_currentMediaURL;
    NSString *_currentCoverURL;
    NSString *_currentItag;
    double _expectedDuration;
    float _volume;

    BOOL _interrupted;
    double _resumeTime;
    NSString *_interruptedURL;
    BOOL _failedCurrentTrack;

    BOOL _hasPendingSeek;
    double _pendingSeekTime;

    double _lastObservedTime;
    NSTimeInterval _lastProgressWallTime;
    NSTimeInterval _lastActivityWake;

    NSInteger _consecutiveUnavailable;
}

- (id)initWithApi:(G4Api *)api;
- (void)setDelegate:(id)delegate;
- (void)setPollInterval:(NSTimeInterval)seconds;
- (void)setStallTimeout:(NSTimeInterval)seconds;

- (void)playTracks:(NSArray *)tracks startingAtIndex:(NSInteger)index;
- (void)togglePlayPause;
- (BOOL)canRetryCurrentTrack;
- (void)retryCurrentTrack;
- (void)nextTrack;
- (void)previousTrack;
- (void)seekToSeconds:(double)seconds;
- (void)stop;

- (float)volume;
- (void)setVolume:(float)volume;

- (G4PlayerState)state;
- (NSDictionary *)currentTrack;
- (NSString *)currentTrackID;
- (NSString *)currentCoverURL;
- (BOOL)is128Kbps;
- (NSString *)statusSummary;
- (double)currentTimeSeconds;
- (double)durationSeconds;

- (QTMovie *)currentMovie;
- (BOOL)isPrepareInFlight;
- (BOOL)isInterrupted;
- (double)resumeTime;

@end

@interface NSObject (G4PlayerDelegate)
- (void)playerDidUpdateState:(G4Player *)player;
- (void)playerDidUpdateProgress:(G4Player *)player;
- (void)player:(G4Player *)player didReportMessage:(NSString *)message isError:(BOOL)isError;
@end

#endif
