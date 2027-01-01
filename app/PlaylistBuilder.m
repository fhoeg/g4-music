/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "PlaylistBuilder.h"
#import "LocalPlaylists.h"

static const NSInteger kG4BuilderSlackUnderSeconds = 90;
static const NSInteger kG4BuilderMaxOverSeconds    = 300;

static NSString *G4NormalizedTrackKey(NSDictionary *track) {
    id rawTitle;
    id rawArtist;
    NSString *t;
    NSString *a;

    if (track == nil || ![track isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    rawTitle = [track objectForKey:@"title"];
    rawArtist = [track objectForKey:@"artist"];
    t = (rawTitle != nil && [rawTitle isKindOfClass:[NSString class]])
        ? [[(NSString *)rawTitle stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString]
        : @"";
    a = (rawArtist != nil && [rawArtist isKindOfClass:[NSString class]])
        ? [[(NSString *)rawArtist stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString]
        : @"";
    if ([t length] == 0) {
        return nil;
    }
    return [NSString stringWithFormat:@"%@|%@", a, t];
}

@interface G4PlaylistBuilder (Private)
- (void)_cancelStepTimer;
- (void)_scheduleNextStepAfter:(NSTimeInterval)seconds;
- (void)_stepTimerFired:(NSTimer *)timer;
- (void)_lookupCurrentSong;
- (void)_matchFinished:(G4ApiResult *)result;
- (void)_finishWithMessage:(NSString *)message isError:(BOOL)isError;
- (void)_clearWorkingState;
@end

@implementation G4PlaylistBuilder

- (id)initWithApi:(G4Api *)api delegate:(id)delegate {
    self = [super init];
    if (self != nil) {
        _api = [api retain];
        _delegate = delegate;
        _building = NO;
        _isAppendMode = NO;
        _requestInFlight = NO;
        _buildGen = 0;
        _targetPlaylistID = nil;
        _title = nil;
        _targetMinutes = 0;
        _targetSeconds = 0;
        _maxTracksToAdd = G4_LOCAL_PLAYLIST_MAX_TRACKS;
        _candidates = nil;
        _nextIndex = 0;
        _checkedCount = 0;
        _foundTracks = [[NSMutableArray alloc] init];
        _seenTrackIDs = [[NSMutableSet alloc] init];
        _seenSongKeys = [[NSMutableSet alloc] init];
        _totalSeconds = 0;
        _retriedCurrent = NO;
        _stepTimer = nil;
        _stepDelay = 0.5;
        _retryDelay = 3.0;
    }
    return self;
}

- (void)dealloc {
    [self _cancelStepTimer];
    [_api release];
    [_targetPlaylistID release];
    [_title release];
    [_candidates release];
    [_foundTracks release];
    [_seenTrackIDs release];
    [_seenSongKeys release];
    [super dealloc];
}

- (void)setDelegate:(id)delegate {
    _delegate = delegate;
}

- (void)setStepDelay:(NSTimeInterval)seconds {
    if (seconds >= 0.0) {
        _stepDelay = seconds;
    }
}

- (void)setRetryDelay:(NSTimeInterval)seconds {
    if (seconds >= 0.0) {
        _retryDelay = seconds;
    }
}

- (BOOL)isBuilding { return _building; }
- (BOOL)isAppendMode { return _isAppendMode; }
- (NSString *)targetPlaylistID { return _targetPlaylistID; }
- (NSString *)title { return (_title != nil ? _title : @""); }
- (NSInteger)targetMinutes { return _targetMinutes; }
- (NSUInteger)checkedCount { return _checkedCount; }
- (NSUInteger)totalCandidates { return (_candidates != nil ? [_candidates count] : 0); }
- (NSUInteger)foundTrackCount { return [_foundTracks count]; }
- (NSInteger)totalDurationSeconds { return _totalSeconds; }

- (double)progressFraction {
    double byCount = 0.0;
    double byDur = 0.0;
    double frac;

    if (!_building) {
        return 0.0;
    }
    if (_candidates != nil && [_candidates count] > 0) {
        byCount = (double)_checkedCount / (double)[_candidates count];
    }
    if (_targetSeconds > 0) {
        byDur = (double)_totalSeconds / (double)_targetSeconds;
    }
    frac = (byDur > byCount) ? byDur : byCount;
    if (frac < 0.0) {
        frac = 0.0;
    }
    if (frac > 1.0) {
        frac = 1.0;
    }
    return frac;
}

- (NSString *)progressText {
    if (_isAppendMode && _targetSeconds <= 0) {
        return [NSString stringWithFormat:@"%lu of %lu checked, %lu added",
            (unsigned long)_checkedCount,
            (unsigned long)[self totalCandidates],
            (unsigned long)[_foundTracks count]];
    }
    {
        int foundMin = (int)((_totalSeconds + 30) / 60);
        if (_isAppendMode) {
            return [NSString stringWithFormat:@"%lu of %lu checked, +%d of %ld min",
                (unsigned long)_checkedCount,
                (unsigned long)[self totalCandidates],
                foundMin,
                (long)_targetMinutes];
        }
        return [NSString stringWithFormat:@"%lu of %lu checked, %d of %ld min",
            (unsigned long)_checkedCount,
            (unsigned long)[self totalCandidates],
            foundMin,
            (long)_targetMinutes];
    }
}

- (void)_cancelStepTimer {
    if (_stepTimer != nil) {
        [_stepTimer invalidate];
        [_stepTimer release];
        _stepTimer = nil;
    }
}

- (void)_clearWorkingState {
    [self _cancelStepTimer];
    _building = NO;
    _isAppendMode = NO;
    _requestInFlight = NO;
    [_targetPlaylistID release];
    _targetPlaylistID = nil;
    [_title release];
    _title = nil;
    [_candidates release];
    _candidates = nil;
    [_foundTracks removeAllObjects];
    [_seenTrackIDs removeAllObjects];
    [_seenSongKeys removeAllObjects];
    _nextIndex = 0;
    _checkedCount = 0;
    _targetMinutes = 0;
    _targetSeconds = 0;
    _maxTracksToAdd = G4_LOCAL_PLAYLIST_MAX_TRACKS;
    _totalSeconds = 0;
    _retriedCurrent = NO;
}

- (BOOL)startBuildWithTitle:(NSString *)title
                    minutes:(NSInteger)minutes
                      songs:(NSArray *)songs {
    if (_building) {
        return NO;
    }
    if (title == nil || [title length] == 0
        || minutes < 10 || minutes > 120
        || songs == nil || [songs count] == 0) {
        return NO;
    }

    [self _clearWorkingState];
    _buildGen += 1;
    _building = YES;
    _isAppendMode = NO;
    _title = [title copy];
    _targetMinutes = minutes;
    _targetSeconds = minutes * 60;
    _maxTracksToAdd = G4_LOCAL_PLAYLIST_MAX_TRACKS;
    _candidates = [songs copy];
    _nextIndex = 0;
    _checkedCount = 0;
    _totalSeconds = 0;
    _retriedCurrent = NO;

    G4LogWrite(@"playlist_build start minutes=%ld candidates=%ld",
        (long)_targetMinutes, (long)[_candidates count]);
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(playlistBuilderDidUpdateProgress:)]) {
        [_delegate playlistBuilderDidUpdateProgress:self];
    }
    [self _lookupCurrentSong];
    return YES;
}

- (BOOL)startAppendToPlaylistID:(NSString *)playlistID
                          title:(NSString *)title
                 existingTracks:(NSArray *)existingTracks
                        minutes:(NSInteger)minutes
                          songs:(NSArray *)songs {
    NSUInteger existingCount;
    NSUInteger i;

    if (_building) {
        return NO;
    }
    if (playlistID == nil || [playlistID length] == 0
        || title == nil || [title length] == 0
        || songs == nil || [songs count] == 0) {
        return NO;
    }
    if (minutes != 0 && (minutes < 5 || minutes > 120)) {
        return NO;
    }
    existingCount = (existingTracks != nil ? [existingTracks count] : 0);
    if (existingCount >= G4_LOCAL_PLAYLIST_MAX_TRACKS) {
        return NO;
    }

    [self _clearWorkingState];
    _buildGen += 1;
    _building = YES;
    _isAppendMode = YES;
    _targetPlaylistID = [playlistID copy];
    _title = [title copy];
    _targetMinutes = minutes;
    _targetSeconds = (minutes > 0 ? minutes * 60 : 0);
    _maxTracksToAdd = G4_LOCAL_PLAYLIST_MAX_TRACKS - existingCount;
    _candidates = [songs copy];
    _nextIndex = 0;
    _checkedCount = 0;
    _totalSeconds = 0;
    _retriedCurrent = NO;

    if (existingTracks != nil) {
        for (i = 0; i < [existingTracks count]; i++) {
            NSDictionary *t = [existingTracks objectAtIndex:i];
            if ([t isKindOfClass:[NSDictionary class]]) {
                id tid = [t objectForKey:@"id"];
                NSString *key = G4NormalizedTrackKey(t);
                if (tid != nil && [tid isKindOfClass:[NSString class]] && [(NSString *)tid length] > 0) {
                    [_seenTrackIDs addObject:tid];
                }
                if (key != nil) {
                    [_seenSongKeys addObject:key];
                }
            }
        }
    }

    G4LogWrite(@"playlist_add start id=%@ minutes=%ld candidates=%ld existing=%ld",
        _targetPlaylistID, (long)_targetMinutes, (long)[_candidates count], (long)existingCount);
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(playlistBuilderDidUpdateProgress:)]) {
        [_delegate playlistBuilderDidUpdateProgress:self];
    }
    [self _lookupCurrentSong];
    return YES;
}

- (void)cancel {
    if (!_building) {
        return;
    }
    _buildGen += 1;
    [_api invalidatePendingMatchRequests];
    G4LogWrite(@"playlist_build cancelled mode=%@ checked=%ld found=%ld",
        (_isAppendMode ? @"add" : @"create"),
        (long)_checkedCount, (long)[_foundTracks count]);
    [self _clearWorkingState];
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(playlistBuilderDidCancel:)]) {
        [_delegate playlistBuilderDidCancel:self];
    }
}

- (void)_scheduleNextStepAfter:(NSTimeInterval)seconds {
    NSRunLoop *rl;

    [self _cancelStepTimer];
    if (!_building) {
        return;
    }
    _stepTimer = [[NSTimer timerWithTimeInterval:seconds
                                          target:self
                                        selector:@selector(_stepTimerFired:)
                                        userInfo:[NSNumber numberWithInt:(int)_buildGen]
                                         repeats:NO] retain];
    rl = [NSRunLoop currentRunLoop];
    [rl addTimer:_stepTimer forMode:NSDefaultRunLoopMode];
    [rl addTimer:_stepTimer forMode:NSEventTrackingRunLoopMode];
    [rl addTimer:_stepTimer forMode:NSModalPanelRunLoopMode];
}

- (void)_stepTimerFired:(NSTimer *)timer {
    NSNumber *genNum = (NSNumber *)[timer userInfo];
    NSInteger firedGen = (genNum != nil ? [genNum intValue] : -1);

    [self _cancelStepTimer];
    if (!_building || firedGen != _buildGen || _requestInFlight) {
        return;
    }
    [self _lookupCurrentSong];
}

- (void)_finishCandidatesExhausted {
    if ([_foundTracks count] == 0) {
        [self _finishWithMessage:(_isAppendMode
            ? @"No new matching songs found."
            : @"No matching songs found.")
                         isError:YES];
        return;
    }
    if (_targetSeconds > 0 && _totalSeconds < (_targetSeconds - kG4BuilderSlackUnderSeconds)) {
        int foundMin = (int)((_totalSeconds + 30) / 60);
        if (foundMin >= (int)_targetMinutes && _targetMinutes > 1) {
            foundMin = (int)_targetMinutes - 1;
        }
        [self _finishWithMessage:[NSString stringWithFormat:
            (_isAppendMode ? @"Only %d of %ld extra minutes found" : @"Only %d of %ld minutes found"),
            foundMin, (long)_targetMinutes]
                         isError:NO];
        return;
    }
    [self _finishWithMessage:nil isError:NO];
}

- (void)_lookupCurrentSong {
    NSDictionary *entry;
    NSString *artist;
    NSString *songTitle;

    if (!_building || _requestInFlight) {
        return;
    }
    if (_nextIndex >= [_candidates count]) {
        [self _finishCandidatesExhausted];
        return;
    }

    entry = [_candidates objectAtIndex:_nextIndex];
    artist = [entry objectForKey:@"artist"];
    songTitle = [entry objectForKey:@"title"];
    _requestInFlight = YES;
    [_api matchSongWithArtist:artist
                        title:songTitle
                       target:self
                       action:@selector(_matchFinished:)];
}

- (void)_matchFinished:(G4ApiResult *)result {
    NSDictionary *plist;
    NSNumber *foundNum;
    id trackObj;

    if (!_building) {
        return;
    }
    _requestInFlight = NO;

    if (![result ok]) {
        if (!_retriedCurrent) {
            _retriedCurrent = YES;
            G4LogWrite(@"playlist_build retry code=%@ http=%ld",
                ([result errorCode] != nil ? [result errorCode] : @"unknown"),
                (long)[result httpStatus]);
            [self _scheduleNextStepAfter:_retryDelay];
            return;
        }
        {
            NSString *reason = [result errorMessage];
            NSString *msg;
            if (reason == nil || [reason length] == 0) {
                reason = @"Could not look up songs.";
            }
            G4LogWrite(@"playlist_build stopped_error code=%@ found=%ld",
                ([result errorCode] != nil ? [result errorCode] : @"unknown"),
                (long)[_foundTracks count]);
            if ([_foundTracks count] > 0) {
                msg = [NSString stringWithFormat:
                    (_isAppendMode ? @"Stopped early (%ld songs added): %@" : @"Stopped early (%ld songs kept): %@"),
                    (long)[_foundTracks count], reason];
            } else {
                msg = reason;
            }
            [self _finishWithMessage:msg isError:YES];
            return;
        }
    }

    _retriedCurrent = NO;
    _checkedCount += 1;
    _nextIndex += 1;

    plist = [result plist];
    foundNum = (plist != nil ? [plist objectForKey:@"found"] : nil);
    trackObj = (plist != nil ? [plist objectForKey:@"track"] : nil);
    if (foundNum != nil && [foundNum boolValue]
        && trackObj != nil && [trackObj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *track = (NSDictionary *)trackObj;
        NSString *tid = [track objectForKey:@"id"];
        NSString *songKey = G4NormalizedTrackKey(track);
        id durObj = [track objectForKey:@"duration"];
        int dur = (durObj != nil && [durObj respondsToSelector:@selector(intValue)])
            ? [durObj intValue]
            : 0;
        BOOL durOK = (_targetSeconds <= 0)
            || ((_totalSeconds + dur) <= (_targetSeconds + kG4BuilderMaxOverSeconds));
        BOOL keyDup = (songKey != nil && [_seenSongKeys containsObject:songKey]);

        if (tid != nil && [tid length] > 0
            && ![_seenTrackIDs containsObject:tid]
            && !keyDup
            && dur > 0
            && durOK
            && [_foundTracks count] < _maxTracksToAdd) {
            [_seenTrackIDs addObject:tid];
            if (songKey != nil) {
                [_seenSongKeys addObject:songKey];
            }
            [_foundTracks addObject:track];
            _totalSeconds += dur;
        }
    }

    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(playlistBuilderDidUpdateProgress:)]) {
        [_delegate playlistBuilderDidUpdateProgress:self];
    }

    if ([_foundTracks count] >= _maxTracksToAdd) {
        NSString *limitMsg = nil;
        if (_isAppendMode
            && (_nextIndex < [_candidates count]
                || (_targetSeconds > 0 && _totalSeconds < (_targetSeconds - kG4BuilderSlackUnderSeconds)))) {
            limitMsg = @"Playlist reached the 100-song limit.";
        }
        [self _finishWithMessage:limitMsg isError:NO];
        return;
    }

    if (_targetSeconds > 0 && _totalSeconds >= (_targetSeconds - kG4BuilderSlackUnderSeconds)) {
        [self _finishWithMessage:nil isError:NO];
        return;
    }

    if (_nextIndex >= [_candidates count]) {
        [self _finishCandidatesExhausted];
        return;
    }

    [self _scheduleNextStepAfter:_stepDelay];
}

- (void)_finishWithMessage:(NSString *)message isError:(BOOL)isError {
    BOOL wasAppend = _isAppendMode;
    NSString *donePID = [[_targetPlaylistID copy] autorelease];
    NSString *doneTitle = [[_title copy] autorelease];
    NSArray *doneTracks = [[[NSArray alloc] initWithArray:_foundTracks] autorelease];
    NSString *doneMsg = [[message copy] autorelease];

    G4LogWrite(@"playlist_build done mode=%@ tracks=%ld seconds=%ld",
        (wasAppend ? @"add" : @"create"),
        (long)[doneTracks count], (long)_totalSeconds);
    [self _clearWorkingState];
    if (wasAppend) {
        if (_delegate != nil
            && [_delegate respondsToSelector:@selector(playlistBuilder:didFinishAppendingToPlaylistID:title:tracks:message:isError:)]) {
            [_delegate playlistBuilder:self
        didFinishAppendingToPlaylistID:donePID
                                 title:doneTitle
                                tracks:doneTracks
                               message:doneMsg
                               isError:isError];
        }
    } else if (_delegate != nil
        && [_delegate respondsToSelector:@selector(playlistBuilder:didFinishWithTitle:tracks:message:isError:)]) {
        [_delegate playlistBuilder:self
                didFinishWithTitle:doneTitle
                            tracks:doneTracks
                           message:doneMsg
                           isError:isError];
    }
}

@end
