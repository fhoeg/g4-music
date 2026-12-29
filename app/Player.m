/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "Player.h"
#import <CoreServices/CoreServices.h>
#include <math.h>

@interface G4Player (Private)
- (BOOL)_isTrackPlayable:(NSDictionary *)track;
- (NSInteger)_findNextPlayableIndexAfter:(NSInteger)index;
- (NSInteger)_findPreviousPlayableIndexBefore:(NSInteger)index;
- (NSArray *)_nextPlayableIDsFromIndex:(NSInteger)startIndex;
- (void)_startCurrentTrackWithRetry:(BOOL)retry clearMessage:(BOOL)clearMessage;
- (void)_stopAfterErrorKeepQueue;
- (void)_dispatchPrepareForTrackID:(NSString *)trackID
                           nextIDs:(NSArray *)nextIDs
                             retry:(BOOL)retry
                        generation:(NSInteger)gen;
- (void)_handlePrepareResult:(G4ApiResult *)result;
- (void)_schedulePollTimer;
- (void)_cancelPollTimer;
- (void)_pollTimerFired:(NSTimer *)timer;
- (void)_startWatchdogTimer;
- (void)_cancelWatchdogTimer;
- (void)_watchdogFired:(NSTimer *)timer;
- (void)_openAndPlayURL:(NSString *)fullURL seekTo:(double)seekSeconds;
- (void)_applySeekAndPlay:(double)seekSeconds;
- (void)_releaseMovie;
- (void)_movieDidEnd:(NSNotification *)note;
- (void)_movieLoadStateDidChange:(NSNotification *)note;
- (double)_secondsFromQTTime:(QTTime)qtTime;
- (NSString *)_formatSeconds:(double)seconds;
- (void)_notifyState;
- (void)_notifyProgress;
- (void)_notifyMessage:(NSString *)msg isError:(BOOL)isError;
- (void)_addTimerToAllModes:(NSTimer *)timer;
@end

@implementation G4Player

- (id)initWithApi:(G4Api *)api {
    NSUserDefaults *defaults;
    id savedVol;

    self = [super init];
    if (self != nil) {
        _api = [api retain];
        _delegate = nil;
        _queue = [[NSMutableArray alloc] init];
        _currentIndex = -1;
        _state = G4PlayerStateStopped;
        _movie = nil;
        _playGen = 0;
        _prepareInFlight = NO;
        _hasPendingPrepare = NO;
        _pendingTrackID = nil;
        _pendingNextIDs = nil;
        _pendingRetry = NO;
        _pendingGen = 0;
        _pollTimer = nil;
        _watchdogTimer = nil;
        _pollInterval = 2.0;
        _stallTimeout = 15.0;
        _loadingElapsed = 0;
        _hasLoadingElapsed = NO;
        _pausedWhileLoading = NO;
        _currentMediaURL = nil;
        _currentCoverURL = nil;
        _currentItag = nil;
        _expectedDuration = 0.0;
        _volume = 0.8f;
        _interrupted = NO;
        _resumeTime = 0.0;
        _interruptedURL = nil;
        _failedCurrentTrack = NO;
        _hasPendingSeek = NO;
        _pendingSeekTime = 0.0;
        _lastObservedTime = 0.0;
        _lastProgressWallTime = 0.0;
        _lastActivityWake = 0.0;
        _consecutiveUnavailable = 0;

        defaults = [NSUserDefaults standardUserDefaults];
        savedVol = [defaults objectForKey:@"Volume"];
        if (savedVol != nil && [savedVol respondsToSelector:@selector(floatValue)]) {
            float v = [savedVol floatValue];
            if (v < 0.0f) {
                v = 0.0f;
            } else if (v > 1.0f) {
                v = 1.0f;
            }
            _volume = v;
        }
    }
    return self;
}

- (void)dealloc {
    [self _cancelPollTimer];
    [self _cancelWatchdogTimer];
    [self _releaseMovie];
    [_api release];
    [_queue release];
    [_pendingTrackID release];
    [_pendingNextIDs release];
    [_currentMediaURL release];
    [_currentCoverURL release];
    [_currentItag release];
    [_interruptedURL release];
    [super dealloc];
}

- (void)setDelegate:(id)delegate {
    _delegate = delegate;
}

- (void)setPollInterval:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _pollInterval = seconds;
    }
}

- (void)setStallTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _stallTimeout = seconds;
    }
}

- (float)volume {
    return _volume;
}

- (void)setVolume:(float)volume {
    NSUserDefaults *defaults;

    if (volume < 0.0f) {
        volume = 0.0f;
    } else if (volume > 1.0f) {
        volume = 1.0f;
    }
    _volume = volume;
    if (_movie != nil) {
        [_movie setVolume:_volume];
    }
    defaults = [NSUserDefaults standardUserDefaults];
    [defaults setFloat:_volume forKey:@"Volume"];
}

- (G4PlayerState)state {
    return _state;
}

- (NSDictionary *)currentTrack {
    if (_currentIndex >= 0 && _currentIndex < (NSInteger)[_queue count]) {
        return [_queue objectAtIndex:(NSUInteger)_currentIndex];
    }
    return nil;
}

- (NSString *)currentTrackID {
    NSDictionary *t = [self currentTrack];
    if (t != nil) {
        return [t objectForKey:@"id"];
    }
    return nil;
}

- (NSString *)currentCoverURL {
    return _currentCoverURL;
}

- (BOOL)is128Kbps {
    return (_currentItag != nil && [_currentItag isEqualToString:@"140"]);
}

- (double)currentTimeSeconds {
    if (_interrupted) {
        return _resumeTime;
    }
    if (_hasPendingSeek) {
        return _pendingSeekTime;
    }
    if (_movie != nil) {
        return [self _secondsFromQTTime:[_movie currentTime]];
    }
    return 0.0;
}

- (double)durationSeconds {
    if (_expectedDuration > 0.0) {
        return _expectedDuration;
    }
    if (_movie != nil) {
        return [self _secondsFromQTTime:[_movie duration]];
    }
    return 0.0;
}

- (QTMovie *)currentMovie {
    return _movie;
}

- (BOOL)isPrepareInFlight {
    return _prepareInFlight;
}

- (BOOL)isInterrupted {
    return _interrupted;
}

- (double)resumeTime {
    return _resumeTime;
}

- (NSString *)statusSummary {
    NSString *ellipsis;
    NSString *base;

    ellipsis = [NSString stringWithUTF8String:"\xE2\x80\xA6"];
    if (_state == G4PlayerStateLoading) {
        if (_hasLoadingElapsed) {
            return [NSString stringWithFormat:
                @"Loading%@ %d s (usually about 45 s)",
                ellipsis, (int)_loadingElapsed];
        }
        return [NSString stringWithFormat:
            @"Loading%@ (usually about 45 s)", ellipsis];
    }
    if (_state == G4PlayerStatePlaying) {
        base = @"Playing";
    } else if (_state == G4PlayerStatePaused) {
        if (_pausedWhileLoading) {
            return @"Paused (loading)";
        }
        if (_interrupted) {
            return [NSString stringWithFormat:@"Interrupted at %@",
                [self _formatSeconds:_resumeTime]];
        }
        base = @"Paused";
    } else {
        return @"Stopped";
    }

    if ([self is128Kbps]) {
        return [NSString stringWithFormat:@"%@ (128 kbps)", base];
    }
    return base;
}

- (BOOL)_isTrackPlayable:(NSDictionary *)track {
    NSNumber *p;
    if (track == nil) {
        return NO;
    }
    p = [track objectForKey:@"playable"];
    if (p != nil && ![p boolValue]) {
        return NO;
    }
    return ([[track objectForKey:@"id"] length] > 0);
}

- (NSInteger)_findNextPlayableIndexAfter:(NSInteger)index {
    NSInteger count = (NSInteger)[_queue count];
    NSInteger i;
    for (i = index + 1; i < count; i++) {
        if ([self _isTrackPlayable:[_queue objectAtIndex:(NSUInteger)i]]) {
            return i;
        }
    }
    return -1;
}

- (NSInteger)_findPreviousPlayableIndexBefore:(NSInteger)index {
    NSInteger i;
    for (i = index - 1; i >= 0; i--) {
        if ([self _isTrackPlayable:[_queue objectAtIndex:(NSUInteger)i]]) {
            return i;
        }
    }
    return -1;
}

- (NSArray *)_nextPlayableIDsFromIndex:(NSInteger)startIndex {
    NSMutableArray *ids;
    NSInteger count;
    NSInteger i;
    NSDictionary *t;

    ids = [NSMutableArray array];
    count = (NSInteger)[_queue count];
    for (i = startIndex + 1; i < count && (NSInteger)[ids count] < 10; i++) {
        t = [_queue objectAtIndex:(NSUInteger)i];
        if (![self _isTrackPlayable:t]) {
            continue;
        }
        [ids addObject:[t objectForKey:@"id"]];
    }
    return ids;
}

- (void)playTracks:(NSArray *)tracks startingAtIndex:(NSInteger)index {
    NSDictionary *chosen;

    if (tracks == nil || index < 0 || index >= (NSInteger)[tracks count]) {
        return;
    }
    chosen = [tracks objectAtIndex:(NSUInteger)index];
    if (![self _isTrackPlayable:chosen]) {
        G4LogWrite(@"skip_unplayable_click id=%@",
            ([chosen objectForKey:@"id"] != nil ? [chosen objectForKey:@"id"] : @"none"));
        [self _notifyMessage:@"This song is not available." isError:YES];
        return;
    }

    [_queue removeAllObjects];
    [_queue addObjectsFromArray:tracks];
    _currentIndex = index;
    _consecutiveUnavailable = 0;
    [self _startCurrentTrackWithRetry:YES clearMessage:YES];
}

- (void)nextTrack {
    NSInteger nextIdx;

    if ([_queue count] == 0) {
        return;
    }
    nextIdx = [self _findNextPlayableIndexAfter:_currentIndex];
    if (nextIdx < 0) {
        G4LogWrite(@"queue_end after index=%ld", (long)_currentIndex);
        [self stop];
        [self _notifyMessage:@"End of queue." isError:NO];
        return;
    }
    _currentIndex = nextIdx;
    _consecutiveUnavailable = 0;
    [self _startCurrentTrackWithRetry:NO clearMessage:YES];
}

- (void)previousTrack {
    NSInteger prevIdx;
    double curSec;
    NSString *tid;

    if ([_queue count] == 0 || _currentIndex < 0) {
        return;
    }
    tid = [self currentTrackID];
    if ((_state == G4PlayerStatePlaying || _state == G4PlayerStatePaused)
        && _movie != nil && !_pausedWhileLoading && !_interrupted) {
        curSec = [self currentTimeSeconds];
        if (curSec > 3.0) {
            G4LogWrite(@"prev_restart id=%@ from=%.1f",
                (tid != nil ? tid : @"none"), curSec);
            [self seekToSeconds:0.0];
            return;
        }
    }

    prevIdx = [self _findPreviousPlayableIndexBefore:_currentIndex];
    if (prevIdx >= 0) {
        _currentIndex = prevIdx;
        _consecutiveUnavailable = 0;
        [self _startCurrentTrackWithRetry:NO clearMessage:YES];
        return;
    }

    if (_movie != nil) {
        G4LogWrite(@"prev_at_start_restart id=%@", (tid != nil ? tid : @"none"));
        [self seekToSeconds:0.0];
    }
}

- (void)seekToSeconds:(double)seconds {
    double dur;
    NSString *tid;

    dur = [self durationSeconds];
    if (seconds < 0.0) {
        seconds = 0.0;
    }
    if (dur > 0.0 && seconds > dur) {
        seconds = dur;
    }
    tid = [self currentTrackID];

    if (_interrupted) {
        _resumeTime = seconds;
        [self _notifyProgress];
        return;
    }
    if (_hasPendingSeek) {
        _pendingSeekTime = seconds;
        [self _notifyProgress];
        return;
    }
    if (_movie == nil) {
        return;
    }

    [_movie setCurrentTime:QTMakeTime((long long)(seconds * 1000.0), 1000)];
    _lastObservedTime = [self _secondsFromQTTime:[_movie currentTime]];
    _lastProgressWallTime = [NSDate timeIntervalSinceReferenceDate];
    G4LogWrite(@"seek id=%@ to=%.1f", (tid != nil ? tid : @"none"), seconds);
    [self _notifyProgress];
}

- (BOOL)canRetryCurrentTrack {
    return (_failedCurrentTrack && [self currentTrack] != nil);
}

- (void)retryCurrentTrack {
    double savedResume;

    if (![self canRetryCurrentTrack]) {
        return;
    }
    savedResume = _resumeTime;
    _failedCurrentTrack = NO;
    _consecutiveUnavailable = 0;
    G4LogWrite(@"retry_failed_track id=%@ resume=%.1f",
        ([self currentTrackID] != nil ? [self currentTrackID] : @"none"),
        savedResume);
    [self _startCurrentTrackWithRetry:YES clearMessage:YES];
    if (savedResume > 0.0) {
        _resumeTime = savedResume;
    }
}

- (void)_stopAfterErrorKeepQueue {
    _playGen += 1;
    _hasPendingPrepare = NO;
    [_pendingTrackID release];
    _pendingTrackID = nil;
    [_pendingNextIDs release];
    _pendingNextIDs = nil;

    [self _cancelPollTimer];
    [self _cancelWatchdogTimer];
    [self _releaseMovie];

    _pausedWhileLoading = NO;
    _hasPendingSeek = NO;
    _pendingSeekTime = 0.0;
    _hasLoadingElapsed = NO;
    _loadingElapsed = 0;
    _failedCurrentTrack = ([self currentTrack] != nil);

    if (_state != G4PlayerStateStopped) {
        _state = G4PlayerStateStopped;
        G4LogWrite(@"state=stopped_error id=%@",
            ([self currentTrackID] != nil ? [self currentTrackID] : @"none"));
    }
    [self _notifyState];
}

- (void)stop {
    _playGen += 1;
    _hasPendingPrepare = NO;
    [_pendingTrackID release];
    _pendingTrackID = nil;
    [_pendingNextIDs release];
    _pendingNextIDs = nil;

    [self _cancelPollTimer];
    [self _cancelWatchdogTimer];
    [self _releaseMovie];

    _pausedWhileLoading = NO;
    _interrupted = NO;
    _resumeTime = 0.0;
    _failedCurrentTrack = NO;
    _hasPendingSeek = NO;
    _pendingSeekTime = 0.0;
    [_interruptedURL release];
    _interruptedURL = nil;
    [_currentMediaURL release];
    _currentMediaURL = nil;
    [_currentCoverURL release];
    _currentCoverURL = nil;
    [_currentItag release];
    _currentItag = nil;
    _expectedDuration = 0.0;
    _hasLoadingElapsed = NO;
    _loadingElapsed = 0;

    if (_state != G4PlayerStateStopped) {
        _state = G4PlayerStateStopped;
        G4LogWrite(@"state=stopped");
    }
    [self _notifyState];
}

- (void)togglePlayPause {
    NSString *tid;

    tid = [self currentTrackID];
    if (_state == G4PlayerStateStopped && [self canRetryCurrentTrack]) {
        [self retryCurrentTrack];
        return;
    }
    if (_state == G4PlayerStatePlaying) {
        if (_movie != nil) {
            [_movie stop];
        }
        [self _cancelWatchdogTimer];
        _state = G4PlayerStatePaused;
        G4LogWrite(@"state=paused id=%@", (tid != nil ? tid : @"none"));
        [self _notifyState];
        return;
    }

    if (_state == G4PlayerStateLoading) {
        if (_hasPendingSeek) {
            double savedSeek = _pendingSeekTime;
            _hasPendingSeek = NO;
            _pendingSeekTime = 0.0;
            [self _releaseMovie];
            _interrupted = YES;
            _resumeTime = savedSeek;
            if (_interruptedURL == nil && _currentMediaURL != nil) {
                _interruptedURL = [_currentMediaURL copy];
            }
            _state = G4PlayerStatePaused;
            G4LogWrite(@"state=paused_while_resuming id=%@ at=%.1f",
                (tid != nil ? tid : @"none"), savedSeek);
            [self _notifyState];
            return;
        }
        _pausedWhileLoading = YES;
        [self _cancelPollTimer];
        _state = G4PlayerStatePaused;
        G4LogWrite(@"state=paused_while_loading id=%@", (tid != nil ? tid : @"none"));
        [self _notifyState];
        return;
    }

    if (_state == G4PlayerStatePaused) {
        if (_interrupted && _interruptedURL != nil) {
            double seekTo = _resumeTime;
            NSString *urlCopy = [[_interruptedURL copy] autorelease];
            _interrupted = NO;
            G4LogWrite(@"resume_interrupted id=%@ at=%.1f",
                (tid != nil ? tid : @"none"), seekTo);
            [self _notifyMessage:@"" isError:NO];
            [self _openAndPlayURL:urlCopy seekTo:seekTo];
            return;
        }
        if (_pausedWhileLoading) {
            _pausedWhileLoading = NO;
            if (_currentMediaURL != nil) {
                NSString *urlCopy = [[_currentMediaURL copy] autorelease];
                G4LogWrite(@"resume_ready_after_pause id=%@",
                    (tid != nil ? tid : @"none"));
                [self _openAndPlayURL:urlCopy seekTo:0.0];
                return;
            }
            _state = G4PlayerStateLoading;
            G4LogWrite(@"resume_loading id=%@", (tid != nil ? tid : @"none"));
            [self _notifyState];
            if (!_prepareInFlight && tid != nil) {
                [self _dispatchPrepareForTrackID:tid
                                         nextIDs:[self _nextPlayableIDsFromIndex:_currentIndex]
                                           retry:NO
                                      generation:_playGen];
            }
            return;
        }
        if (_movie != nil) {
            [_movie setVolume:_volume];
            [_movie play];
            _state = G4PlayerStatePlaying;
            _lastObservedTime = [self _secondsFromQTTime:[_movie currentTime]];
            _lastProgressWallTime = [NSDate timeIntervalSinceReferenceDate];
            [self _startWatchdogTimer];
            G4LogWrite(@"state=playing id=%@", (tid != nil ? tid : @"none"));
            [self _notifyState];
            return;
        }
    }
}

- (void)_startCurrentTrackWithRetry:(BOOL)retry clearMessage:(BOOL)clearMessage {
    NSString *tid;
    NSArray *nextIDs;
    NSDictionary *track;
    NSNumber *durNum;

    [self _cancelPollTimer];
    [self _cancelWatchdogTimer];
    [self _releaseMovie];

    _playGen += 1;
    _pausedWhileLoading = NO;
    _interrupted = NO;
    _resumeTime = 0.0;
    _failedCurrentTrack = NO;
    _hasPendingSeek = NO;
    _pendingSeekTime = 0.0;
    [_interruptedURL release];
    _interruptedURL = nil;
    [_currentMediaURL release];
    _currentMediaURL = nil;
    [_currentCoverURL release];
    _currentCoverURL = nil;
    [_currentItag release];
    _currentItag = nil;
    _hasLoadingElapsed = NO;
    _loadingElapsed = 0;

    track = [self currentTrack];
    durNum = [track objectForKey:@"duration"];
    _expectedDuration = (durNum != nil ? [durNum doubleValue] : 0.0);

    tid = [self currentTrackID];
    if (tid == nil) {
        [self stop];
        return;
    }

    nextIDs = [self _nextPlayableIDsFromIndex:_currentIndex];
    _state = G4PlayerStateLoading;
    G4LogWrite(@"state=loading id=%@ next=%ld retry=%d gen=%ld",
        tid, (long)[nextIDs count], (retry ? 1 : 0), (long)_playGen);
    if (clearMessage) {
        [self _notifyMessage:@"" isError:NO];
    }
    [self _notifyState];

    [self _dispatchPrepareForTrackID:tid
                             nextIDs:nextIDs
                               retry:retry
                          generation:_playGen];
}

- (void)_dispatchPrepareForTrackID:(NSString *)trackID
                           nextIDs:(NSArray *)nextIDs
                             retry:(BOOL)retry
                        generation:(NSInteger)gen {
    if (_prepareInFlight) {
        _hasPendingPrepare = YES;
        [_pendingTrackID release];
        _pendingTrackID = [trackID copy];
        [_pendingNextIDs release];
        _pendingNextIDs = [nextIDs copy];
        _pendingRetry = retry;
        _pendingGen = gen;
        return;
    }

    _prepareInFlight = YES;
    [_api prepareTrackID:trackID
                 nextIDs:nextIDs
                   retry:retry
              generation:gen
                  target:self
                  action:@selector(_handlePrepareResult:)];
}

- (void)_handlePrepareResult:(G4ApiResult *)result {
    NSString *tid;
    NSDictionary *plist;
    NSArray *tracks;
    NSDictionary *match;
    NSUInteger i;
    NSString *tState;

    _prepareInFlight = NO;

    if (_hasPendingPrepare) {
        NSString *nextTid = [[_pendingTrackID copy] autorelease];
        NSArray *nextList = [[_pendingNextIDs copy] autorelease];
        BOOL nextRetry = _pendingRetry;
        NSInteger nextGen = _pendingGen;

        _hasPendingPrepare = NO;
        [_pendingTrackID release];
        _pendingTrackID = nil;
        [_pendingNextIDs release];
        _pendingNextIDs = nil;

        if (nextGen == _playGen && nextTid != nil
            && _state != G4PlayerStateStopped && !_pausedWhileLoading) {
            [self _dispatchPrepareForTrackID:nextTid
                                     nextIDs:nextList
                                       retry:nextRetry
                                  generation:nextGen];
        }
        return;
    }

    if ([result generation] != _playGen) {
        G4LogWrite(@"prepare_discard_stale gen=%ld current=%ld",
            (long)[result generation], (long)_playGen);
        return;
    }

    if (_state == G4PlayerStateStopped) {
        return;
    }

    tid = [self currentTrackID];
    if (![result ok]) {
        NSString *code = [result errorCode];
        NSString *msg = [result errorMessage];
        G4LogWrite(@"prepare_error id=%@ code=%@ http=%ld",
            (tid != nil ? tid : @"none"),
            (code != nil ? code : @"unknown"),
            (long)[result httpStatus]);
        [self _stopAfterErrorKeepQueue];
        [self _notifyMessage:(msg != nil ? msg : @"Playback error.") isError:YES];
        return;
    }

    plist = [result plist];
    tracks = [plist objectForKey:@"tracks"];
    match = nil;
    if (tracks != nil && [tracks isKindOfClass:[NSArray class]]) {
        for (i = 0; i < [tracks count]; i++) {
            NSDictionary *entry = [tracks objectAtIndex:i];
            if ([entry isKindOfClass:[NSDictionary class]]
                && [[entry objectForKey:@"id"] isEqualToString:tid]) {
                match = entry;
                break;
            }
        }
    }

    if (match == nil) {
        G4LogWrite(@"prepare_missing_track id=%@", (tid != nil ? tid : @"none"));
        [self _stopAfterErrorKeepQueue];
        [self _notifyMessage:[G4Api unreachableMessage] isError:YES];
        return;
    }

    tState = [match objectForKey:@"state"];
    if ([tState isEqualToString:@"ready"]) {
        NSString *relURL;
        NSString *fullURL;
        NSString *coverPath;
        NSNumber *durNum;
        NSString *itag;

        [self _cancelPollTimer];
        relURL = [match objectForKey:@"url"];
        if (relURL == nil || [relURL length] == 0) {
            G4LogWrite(@"ready_without_url id=%@", tid);
            [self _stopAfterErrorKeepQueue];
            [self _notifyMessage:@"Server returned no audio URL." isError:YES];
            return;
        }
        if ([relURL hasPrefix:@"http://"] || [relURL hasPrefix:@"https://"]) {
            fullURL = relURL;
        } else {
            fullURL = [NSString stringWithFormat:@"%@%@", [_api baseURL], relURL];
        }

        [_currentMediaURL release];
        _currentMediaURL = [fullURL copy];

        coverPath = [match objectForKey:@"cover_url"];
        [_currentCoverURL release];
        if (coverPath != nil && [coverPath isKindOfClass:[NSString class]]
            && [coverPath length] > 0) {
            _currentCoverURL = [coverPath copy];
        } else {
            _currentCoverURL = nil;
        }

        durNum = [match objectForKey:@"duration"];
        if (durNum != nil && [durNum doubleValue] > 0.0) {
            _expectedDuration = [durNum doubleValue];
        }

        itag = [match objectForKey:@"itag"];
        [_currentItag release];
        _currentItag = (itag != nil ? [[NSString stringWithFormat:@"%@", itag] copy] : nil);

        G4LogWrite(@"state=ready id=%@ itag=%@ dur=%.0f cover=%d",
            tid, (_currentItag != nil ? _currentItag : @"?"),
            _expectedDuration, (_currentCoverURL != nil ? 1 : 0));

        if (_pausedWhileLoading) {
            G4LogWrite(@"ready_deferred_paused id=%@", tid);
            [self _notifyState];
            return;
        }

        {
            double startAt = (_resumeTime > 0.0 ? _resumeTime : 0.0);
            _resumeTime = 0.0;
            [self _openAndPlayURL:fullURL seekTo:startAt];
        }
        return;
    }

    if ([tState isEqualToString:@"loading"] || [tState isEqualToString:@"waiting"]) {
        NSNumber *elapsedNum = [match objectForKey:@"elapsed"];
        if (elapsedNum != nil) {
            _loadingElapsed = [elapsedNum intValue];
            _hasLoadingElapsed = YES;
        } else {
            _hasLoadingElapsed = NO;
        }
        [self _notifyState];
        if (!_pausedWhileLoading) {
            [self _schedulePollTimer];
        }
        return;
    }

    if ([tState isEqualToString:@"error"]) {
        NSDictionary *errDict = [match objectForKey:@"error"];
        NSString *code = nil;
        NSString *msg = nil;
        if (errDict != nil && [errDict isKindOfClass:[NSDictionary class]]) {
            code = [errDict objectForKey:@"code"];
            msg = [errDict objectForKey:@"message"];
        }
        if (code == nil) {
            code = @"unknown";
        }
        if (msg == nil || [msg length] == 0) {
            msg = [NSString stringWithFormat:@"Track error (%@).", code];
        }
        G4LogWrite(@"track_error id=%@ code=%@", tid, code);

        if ([code isEqualToString:@"not_available"]) {
            _consecutiveUnavailable += 1;
            if (_consecutiveUnavailable < 3) {
                NSInteger nextIdx = [self _findNextPlayableIndexAfter:_currentIndex];
                if (nextIdx >= 0) {
                    G4LogWrite(@"skip_unavailable count=%ld next_index=%ld paused=%d",
                        (long)_consecutiveUnavailable, (long)nextIdx,
                        (_pausedWhileLoading ? 1 : 0));
                    [self _notifyMessage:msg isError:YES];
                    _currentIndex = nextIdx;
                    if (_pausedWhileLoading) {
                        /* Stay paused: advance queue index, do not load or play */
                        _playGen += 1;
                        [_currentMediaURL release];
                        _currentMediaURL = nil;
                        [_currentCoverURL release];
                        _currentCoverURL = nil;
                        [_currentItag release];
                        _currentItag = nil;
                        _hasLoadingElapsed = NO;
                        _loadingElapsed = 0;
                        [self _notifyState];
                        return;
                    }
                    [self _startCurrentTrackWithRetry:NO clearMessage:NO];
                    return;
                }
            }
            G4LogWrite(@"stop_after_unavailable count=%ld", (long)_consecutiveUnavailable);
        }

        [self _stopAfterErrorKeepQueue];
        [self _notifyMessage:msg isError:YES];
        return;
    }

    G4LogWrite(@"unknown_track_state id=%@ state=%@", tid, (tState != nil ? tState : @"nil"));
    [self _stopAfterErrorKeepQueue];
    [self _notifyMessage:@"Unexpected response from Pi." isError:YES];
}

- (void)_addTimerToAllModes:(NSTimer *)timer {
    NSRunLoop *rl = [NSRunLoop currentRunLoop];
    [rl addTimer:timer forMode:NSDefaultRunLoopMode];
    [rl addTimer:timer forMode:NSEventTrackingRunLoopMode];
    [rl addTimer:timer forMode:NSModalPanelRunLoopMode];
}

- (void)_schedulePollTimer {
    [self _cancelPollTimer];
    _pollTimer = [[NSTimer timerWithTimeInterval:_pollInterval
                                          target:self
                                        selector:@selector(_pollTimerFired:)
                                        userInfo:nil
                                         repeats:NO] retain];
    [self _addTimerToAllModes:_pollTimer];
}

- (void)_cancelPollTimer {
    if (_pollTimer != nil) {
        [_pollTimer invalidate];
        [_pollTimer release];
        _pollTimer = nil;
    }
}

- (void)_pollTimerFired:(NSTimer *)timer {
    NSString *tid;

    (void)timer;
    [self _cancelPollTimer];
    if (_state != G4PlayerStateLoading || _pausedWhileLoading) {
        return;
    }
    tid = [self currentTrackID];
    if (tid == nil) {
        return;
    }
    [self _dispatchPrepareForTrackID:tid
                             nextIDs:[self _nextPlayableIDsFromIndex:_currentIndex]
                               retry:NO
                          generation:_playGen];
}

- (void)_startWatchdogTimer {
    [self _cancelWatchdogTimer];
    _lastActivityWake = [NSDate timeIntervalSinceReferenceDate];
    UpdateSystemActivity(OverallAct);
    _watchdogTimer = [[NSTimer timerWithTimeInterval:0.5
                                              target:self
                                            selector:@selector(_watchdogFired:)
                                            userInfo:nil
                                             repeats:YES] retain];
    [self _addTimerToAllModes:_watchdogTimer];
}

- (void)_cancelWatchdogTimer {
    if (_watchdogTimer != nil) {
        [_watchdogTimer invalidate];
        [_watchdogTimer release];
        _watchdogTimer = nil;
    }
}

- (void)_watchdogFired:(NSTimer *)timer {
    NSTimeInterval now;
    double curSec;
    NSString *tid;

    (void)timer;
    if (_state != G4PlayerStatePlaying || _movie == nil) {
        return;
    }
    now = [NSDate timeIntervalSinceReferenceDate];
    if ((now - _lastActivityWake) >= 30.0) {
        UpdateSystemActivity(OverallAct);
        _lastActivityWake = now;
    }

    curSec = [self _secondsFromQTTime:[_movie currentTime]];
    [self _notifyProgress];

    if (fabs(curSec - _lastObservedTime) > 0.05) {
        _lastObservedTime = curSec;
        _lastProgressWallTime = now;
        return;
    }

    if ((now - _lastProgressWallTime) >= _stallTimeout) {
        tid = [self currentTrackID];
        _interrupted = YES;
        _resumeTime = curSec;
        [_interruptedURL release];
        _interruptedURL = [_currentMediaURL copy];
        [self _cancelWatchdogTimer];
        [self _releaseMovie];
        _state = G4PlayerStatePaused;
        G4LogWrite(@"state=stalled id=%@ at=%.1f",
            (tid != nil ? tid : @"none"), curSec);
        [self _notifyMessage:
            [NSString stringWithFormat:@"Playback stalled at %@. Press Play to resume.",
                [self _formatSeconds:curSec]]
                     isError:YES];
        [self _notifyState];
    }
}

- (void)_openAndPlayURL:(NSString *)fullURL seekTo:(double)seekSeconds {
    NSURL *url;
    NSError *err;
    QTMovie *m;
    NSString *tid;
    NSNumber *loadStateNum;

    [self _releaseMovie];
    _hasPendingSeek = NO;
    _pendingSeekTime = 0.0;

    tid = [self currentTrackID];
    url = [NSURL URLWithString:fullURL];
    err = nil;
    m = [QTMovie movieWithURL:url error:&err];
    if (m == nil) {
        G4LogWrite(@"qtmovie_open_failed id=%@ err=%ld seek=%.1f",
            (tid != nil ? tid : @"none"), (long)(err != nil ? [err code] : 0), seekSeconds);
        if (seekSeconds > 0.0) {
            _interrupted = YES;
            _resumeTime = seekSeconds;
            [_interruptedURL release];
            _interruptedURL = [fullURL copy];
            _state = G4PlayerStatePaused;
            [self _notifyState];
        } else {
            [self _stopAfterErrorKeepQueue];
        }
        [self _notifyMessage:@"QuickTime could not open the song." isError:YES];
        return;
    }

    _movie = [m retain];
    [_movie setVolume:_volume];
    if (_expectedDuration <= 0.0) {
        double mdur = [self _secondsFromQTTime:[_movie duration]];
        if (mdur > 0.0) {
            _expectedDuration = mdur;
        }
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_movieDidEnd:)
                                                 name:QTMovieDidEndNotification
                                               object:_movie];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_movieLoadStateDidChange:)
                                                 name:QTMovieLoadStateDidChangeNotification
                                               object:_movie];

    loadStateNum = [_movie attributeForKey:QTMovieLoadStateAttribute];
    if (loadStateNum != nil && [loadStateNum longValue] == QTMovieLoadStateError) {
        G4LogWrite(@"qtmovie_load_error id=%@ seek=%.1f",
            (tid != nil ? tid : @"none"), seekSeconds);
        if (seekSeconds > 0.0) {
            [self _releaseMovie];
            _interrupted = YES;
            _resumeTime = seekSeconds;
            [_interruptedURL release];
            _interruptedURL = [fullURL copy];
            _state = G4PlayerStatePaused;
            [self _notifyState];
        } else {
            [self _stopAfterErrorKeepQueue];
        }
        [self _notifyMessage:@"QuickTime could not load the song." isError:YES];
        return;
    }

    if (seekSeconds > 0.0 && loadStateNum != nil
        && [loadStateNum longValue] < QTMovieLoadStatePlayable) {
        _hasPendingSeek = YES;
        _pendingSeekTime = seekSeconds;
        _state = G4PlayerStateLoading;
        _hasLoadingElapsed = NO;
        G4LogWrite(@"resume_wait_loadstate id=%@ seek=%.1f loadstate=%ld",
            (tid != nil ? tid : @"none"), seekSeconds, [loadStateNum longValue]);
        [self _notifyState];
        return;
    }

    [self _applySeekAndPlay:seekSeconds];
}

- (void)_applySeekAndPlay:(double)seekSeconds {
    NSString *tid;

    if (_movie == nil) {
        return;
    }
    tid = [self currentTrackID];
    [_movie setVolume:_volume];
    if (seekSeconds > 0.0) {
        QTTime target = QTMakeTime((long long)(seekSeconds * 1000.0), 1000);
        [_movie setCurrentTime:target];
    }

    [_movie play];
    _state = G4PlayerStatePlaying;
    _consecutiveUnavailable = 0;
    _lastObservedTime = [self _secondsFromQTTime:[_movie currentTime]];
    _lastProgressWallTime = [NSDate timeIntervalSinceReferenceDate];
    [self _startWatchdogTimer];
    G4LogWrite(@"state=playing id=%@ seek=%.1f",
        (tid != nil ? tid : @"none"), seekSeconds);
    [self _notifyState];
}

- (void)_movieLoadStateDidChange:(NSNotification *)note {
    NSNumber *loadStateNum;
    long ls;
    NSString *tid;

    if ([note object] != _movie) {
        return;
    }
    loadStateNum = [_movie attributeForKey:QTMovieLoadStateAttribute];
    if (loadStateNum == nil) {
        return;
    }
    ls = [loadStateNum longValue];
    tid = [self currentTrackID];

    if (ls == QTMovieLoadStateError) {
        double savedSeek = (_hasPendingSeek ? _pendingSeekTime : 0.0);
        G4LogWrite(@"qtmovie_load_error id=%@ seek=%.1f",
            (tid != nil ? tid : @"none"), savedSeek);
        if (savedSeek > 0.0) {
            _hasPendingSeek = NO;
            _pendingSeekTime = 0.0;
            [self _releaseMovie];
            _interrupted = YES;
            _resumeTime = savedSeek;
            if (_interruptedURL == nil && _currentMediaURL != nil) {
                _interruptedURL = [_currentMediaURL copy];
            }
            _state = G4PlayerStatePaused;
            [self _notifyState];
        } else {
            [self _stopAfterErrorKeepQueue];
        }
        [self _notifyMessage:@"QuickTime could not load the song." isError:YES];
        return;
    }

    if (_hasPendingSeek && ls >= QTMovieLoadStatePlayable) {
        double seekTo = _pendingSeekTime;
        _hasPendingSeek = NO;
        _pendingSeekTime = 0.0;
        if (_pausedWhileLoading || _state == G4PlayerStateStopped) {
            return;
        }
        G4LogWrite(@"resume_seek_applied id=%@ at=%.1f loadstate=%ld",
            (tid != nil ? tid : @"none"), seekTo, ls);
        [self _applySeekAndPlay:seekTo];
    }
}

- (void)_releaseMovie {
    if (_movie != nil) {
        QTMovie *oldMovie = _movie;
        _movie = nil;
        [[NSNotificationCenter defaultCenter] removeObserver:self
                                                        name:QTMovieDidEndNotification
                                                      object:oldMovie];
        [[NSNotificationCenter defaultCenter] removeObserver:self
                                                        name:QTMovieLoadStateDidChangeNotification
                                                      object:oldMovie];
        [oldMovie stop];
        [oldMovie autorelease];
    }
}

- (void)_movieDidEnd:(NSNotification *)note {
    double curSec;
    double expected;
    NSString *tid;
    NSInteger nextIdx;

    if ([note object] != _movie) {
        return;
    }
    if (_state != G4PlayerStatePlaying) {
        return;
    }

    tid = [self currentTrackID];
    curSec = [self _secondsFromQTTime:[_movie currentTime]];
    expected = _expectedDuration;
    if (expected <= 0.0) {
        expected = [self _secondsFromQTTime:[_movie duration]];
    }

    if (expected > 5.0 && curSec < (expected - 3.0)) {
        _interrupted = YES;
        _resumeTime = curSec;
        [_interruptedURL release];
        _interruptedURL = [_currentMediaURL copy];
        [self _cancelWatchdogTimer];
        [self _releaseMovie];
        _state = G4PlayerStatePaused;
        G4LogWrite(@"state=interrupted_early id=%@ at=%.1f expected=%.1f",
            (tid != nil ? tid : @"none"), curSec, expected);
        [self _notifyMessage:
            [NSString stringWithFormat:@"Playback stopped early at %@. Press Play to resume.",
                [self _formatSeconds:curSec]]
                     isError:YES];
        [self _notifyState];
        return;
    }

    G4LogWrite(@"ended id=%@ at=%.1f", (tid != nil ? tid : @"none"), curSec);
    _consecutiveUnavailable = 0;
    nextIdx = [self _findNextPlayableIndexAfter:_currentIndex];
    if (nextIdx < 0) {
        [self stop];
        return;
    }
    _currentIndex = nextIdx;
    [self _startCurrentTrackWithRetry:NO clearMessage:YES];
}

- (double)_secondsFromQTTime:(QTTime)qtTime {
    if (qtTime.timeScale == 0) {
        return 0.0;
    }
    return (double)qtTime.timeValue / (double)qtTime.timeScale;
}

- (NSString *)_formatSeconds:(double)seconds {
    int total;
    int mins;
    int secs;

    if (seconds < 0.0) {
        seconds = 0.0;
    }
    total = (int)(seconds + 0.5);
    mins = total / 60;
    secs = total % 60;
    return [NSString stringWithFormat:@"%d:%02d", mins, secs];
}

- (void)_notifyState {
    if (_delegate != nil && [_delegate respondsToSelector:@selector(playerDidUpdateState:)]) {
        [_delegate performSelector:@selector(playerDidUpdateState:) withObject:self];
    }
}

- (void)_notifyProgress {
    if (_delegate != nil && [_delegate respondsToSelector:@selector(playerDidUpdateProgress:)]) {
        [_delegate performSelector:@selector(playerDidUpdateProgress:) withObject:self];
    }
}

- (void)_notifyMessage:(NSString *)msg isError:(BOOL)isError {
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(player:didReportMessage:isError:)]) {
        [_delegate player:self didReportMessage:msg isError:isError];
    }
}

@end
