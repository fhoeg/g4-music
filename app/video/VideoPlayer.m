/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "VideoPlayer.h"
#import <CoreServices/CoreServices.h>

static NSString *const kG4VideoVolumeDefaultsKey = @"VideoVolume";

@interface G4VideoPlayer (Private)
- (void)_requestStreamAtStart:(double)startSeconds;
- (void)_handleStreamResult:(G4ApiResult *)result;
- (void)_launchMPlayerWithURL:(NSString *)fullURL;
- (void)_stopMPlayer;
- (void)_startMonitorTimer;
- (void)_cancelMonitorTimer;
- (void)_monitorTimerFired:(NSTimer *)timer;
- (void)_addTimerToAllModes:(NSTimer *)timer;
- (void)_notifyState;
- (void)_notifyPosition;
- (void)_notifyMessage:(NSString *)msg isError:(BOOL)isError;
@end

@implementation G4VideoPlayer

- (id)initWithApi:(G4Api *)api {
    NSUserDefaults *defaults;
    id savedVol;

    self = [super init];
    if (self != nil) {
        _api = [api retain];
        _pictureView = nil;
        _mplayerPath = [[MPlayerTask defaultMPlayerPath] copy];
        _delegate = nil;

        _state = G4VideoStateStopped;
        _mplayer = nil;
        _currentVideo = nil;
        _playGen = 0;

        _streamStart = 0.0;
        _duration = 0.0;
        _currentPosition = 0.0;
        _savedResumePosition = 0.0;
        _videoWidth = 426;
        _videoHeight = 240;
        _currentItag = nil;

        _volume = 25.0f;
        defaults = [NSUserDefaults standardUserDefaults];
        savedVol = [defaults objectForKey:kG4VideoVolumeDefaultsKey];
        if (savedVol != nil && [savedVol respondsToSelector:@selector(floatValue)]) {
            float v = [savedVol floatValue];
            if (v >= 0.0f && v <= 25.0f) {
                _volume = v;
            }
        }

        _restartAttempted = NO;
        _restartCount = 0;
        _pausedLongStop = NO;
        _pausedAt = 0.0;

        _monitorTimer = nil;
        _monitorInterval = 1.0;
        _activityInterval = 30.0;
        _lastActivityWake = 0.0;
        _stallTimeout = 3.0;
        _longPauseTimeout = 600.0;
        _quitTimeout = 2.0;
        _activityWakeCount = 0;
    }
    return self;
}

- (void)dealloc {
    [self _cancelMonitorTimer];
    [self _stopMPlayer];
    [_api release];
    [_pictureView release];
    [_mplayerPath release];
    [_currentVideo release];
    [_currentItag release];
    [super dealloc];
}

- (void)setDelegate:(id)delegate { _delegate = delegate; }

- (void)setPictureView:(PictureView *)pictureView {
    if (_pictureView != pictureView) {
        [_pictureView release];
        _pictureView = [pictureView retain];
    }
}

- (void)setMPlayerPath:(NSString *)path {
    [_mplayerPath release];
    _mplayerPath = [path copy];
}

- (NSString *)mplayerPath { return _mplayerPath; }

- (void)setMonitorInterval:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _monitorInterval = seconds;
    }
}

- (void)setActivityInterval:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _activityInterval = seconds;
        if (_monitorInterval > seconds) {
            _monitorInterval = seconds;
        }
    }
}

- (void)setStallTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _stallTimeout = seconds;
    }
}

- (void)setLongPauseTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _longPauseTimeout = seconds;
    }
}

- (void)setQuitTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _quitTimeout = seconds;
    }
}

- (G4VideoState)state { return _state; }
- (NSDictionary *)currentVideo { return _currentVideo; }

- (NSString *)currentVideoID {
    if (_currentVideo == nil) {
        return nil;
    }
    return [_currentVideo objectForKey:@"id"];
}

- (MPlayerTask *)currentMPlayerTask { return _mplayer; }
- (double)streamStart { return _streamStart; }
- (double)duration { return _duration; }
- (double)currentPosition { return _currentPosition; }
- (double)savedResumePosition { return _savedResumePosition; }
- (NSInteger)videoWidth { return _videoWidth; }
- (NSInteger)videoHeight { return _videoHeight; }
- (NSString *)currentItag { return _currentItag; }
- (float)volume { return _volume; }
- (BOOL)isPausedLongStopped { return _pausedLongStop; }
- (NSInteger)restartCount { return _restartCount; }
- (NSInteger)activityWakeCount { return _activityWakeCount; }

- (void)setVolume:(float)volume {
    if (volume < 0.0f) {
        volume = 0.0f;
    } else if (volume > 25.0f) {
        volume = 25.0f;
    }
    _volume = volume;
    [[NSUserDefaults standardUserDefaults] setFloat:_volume
                                             forKey:kG4VideoVolumeDefaultsKey];
    if (_mplayer != nil) {
        [_mplayer setVolume:_volume];
    }
}

- (NSString *)statusSummary {
    NSString *ellipsis;

    ellipsis = [NSString stringWithUTF8String:"\xE2\x80\xA6"];
    if (_state == G4VideoStatePreparing) {
        return [NSString stringWithFormat:@"Preparing%@", ellipsis];
    }
    if (_state == G4VideoStateBuffering) {
        return [NSString stringWithFormat:@"Loading more%@", ellipsis];
    }
    if (_state == G4VideoStatePlaying) {
        if (_videoWidth > 0 && _videoHeight > 0) {
            return [NSString stringWithFormat:@"Playing (%dx%d)",
                (int)_videoWidth, (int)_videoHeight];
        }
        return @"Playing";
    }
    if (_state == G4VideoStatePaused) {
        return @"Paused";
    }
    return @"Ready";
}

- (void)playVideo:(NSDictionary *)video {
    NSString *vid;
    NSNumber *durNum;

    if (video == nil) {
        return;
    }
    vid = [video objectForKey:@"id"];
    if (vid == nil || [vid length] == 0) {
        return;
    }

    [self _cancelMonitorTimer];
    [self _stopMPlayer];

    [_currentVideo release];
    _currentVideo = [video retain];
    [_currentItag release];
    _currentItag = nil;

    durNum = [video objectForKey:@"duration"];
    _duration = (durNum != nil && [durNum respondsToSelector:@selector(doubleValue)])
        ? [durNum doubleValue] : 0.0;
    _streamStart = 0.0;
    _currentPosition = 0.0;
    _savedResumePosition = 0.0;
    _restartAttempted = NO;
    _pausedLongStop = NO;
    _pausedAt = 0.0;

    G4LogWrite(@"video select id=%@", vid);
    [self _requestStreamAtStart:0.0];
}

- (void)seekToTime:(double)seconds {
    if (_currentVideo == nil) {
        return;
    }
    if (seconds < 0.0) {
        seconds = 0.0;
    }
    if (_duration > 0.0 && seconds > _duration) {
        seconds = _duration;
    }

    [self _cancelMonitorTimer];
    [self _stopMPlayer];

    _restartAttempted = NO;
    _pausedLongStop = NO;
    _pausedAt = 0.0;
    _streamStart = seconds;
    _currentPosition = seconds;
    _savedResumePosition = seconds;

    G4LogWrite(@"video jump id=%@ to=%.1f",
        ([self currentVideoID] != nil ? [self currentVideoID] : @""),
        seconds);
    [self _requestStreamAtStart:seconds];
}

- (void)togglePlayPause {
    if (_state == G4VideoStatePlaying || _state == G4VideoStateBuffering) {
        if (_mplayer == nil || ![_mplayer isRunning]) {
            return;
        }
        [_mplayer setPaused:YES];
        _state = G4VideoStatePaused;
        _pausedAt = [NSDate timeIntervalSinceReferenceDate];
        _pausedLongStop = NO;
        _savedResumePosition = _currentPosition;
        G4LogWrite(@"video paused id=%@ pos=%.1f",
            ([self currentVideoID] != nil ? [self currentVideoID] : @""),
            _currentPosition);
        [self _notifyState];
        [self _notifyMessage:[self statusSummary] isError:NO];
        return;
    }

    if (_state == G4VideoStatePaused) {
        if (_pausedLongStop || _mplayer == nil || ![_mplayer isRunning]) {
            double resumePos = _savedResumePosition;
            G4LogWrite(@"video resume_restart id=%@ pos=%.1f",
                ([self currentVideoID] != nil ? [self currentVideoID] : @""),
                resumePos);
            _pausedLongStop = NO;
            _restartAttempted = NO;
            [self _requestStreamAtStart:resumePos];
            return;
        }
        [_mplayer setPaused:NO];
        _state = G4VideoStatePlaying;
        UpdateSystemActivity(UsrActivity);
        _lastActivityWake = [NSDate timeIntervalSinceReferenceDate];
        _activityWakeCount += 1;
        if (_monitorTimer == nil) {
            [self _startMonitorTimer];
        }
        G4LogWrite(@"video resumed id=%@",
            ([self currentVideoID] != nil ? [self currentVideoID] : @""));
        [self _notifyState];
        [self _notifyMessage:[self statusSummary] isError:NO];
        return;
    }

    if (_state == G4VideoStateStopped && _currentVideo != nil) {
        [self seekToTime:_savedResumePosition];
    }
}

- (void)stop {
    [self _cancelMonitorTimer];
    [self _stopMPlayer];
    _playGen += 1;
    _pausedLongStop = NO;
    _state = G4VideoStateStopped;
    G4LogWrite(@"video stopped");
    [self _notifyState];
}

/* --- Internal stream request & MPlayer lifecycle --- */

- (void)_requestStreamAtStart:(double)startSeconds {
    NSString *vid;

    vid = [self currentVideoID];
    if (vid == nil || [vid length] == 0) {
        return;
    }
    _playGen += 1;
    _state = G4VideoStatePreparing;
    _currentPosition = startSeconds;
    [self _notifyState];
    [self _notifyPosition];
    [self _notifyMessage:[self statusSummary] isError:NO];

    [_api requestStreamForVideoID:vid
                            start:startSeconds
                          quality:@"240"
                       generation:_playGen
                           target:self
                           action:@selector(_handleStreamResult:)];
}

- (void)_handleStreamResult:(G4ApiResult *)result {
    NSDictionary *plist;
    NSString *urlPath;
    NSNumber *startNum;
    NSNumber *durNum;
    NSNumber *wNum;
    NSNumber *hNum;
    NSString *itag;
    NSString *fullURL;
    NSString *vid;

    if ([result generation] != _playGen) {
        G4LogWrite(@"video discard stale stream id=%@ gen=%ld current=%ld",
            [result contextID], (long)[result generation], (long)_playGen);
        return;
    }

    vid = [self currentVideoID];
    if (![result ok]) {
        NSString *errCode = [result errorCode];
        NSString *errMsg = [result errorMessage];

        _state = G4VideoStateStopped;
        G4LogWrite(@"video stream_error id=%@ code=%@",
            (vid != nil ? vid : @""),
            (errCode != nil ? errCode : @"unknown"));
        [self _notifyState];
        [self _notifyMessage:(errMsg != nil ? errMsg : @"Video error.")
                     isError:YES];
        return;
    }

    plist = [result plist];
    urlPath = [plist objectForKey:@"url"];
    if (urlPath == nil || ![urlPath isKindOfClass:[NSString class]] || [urlPath length] == 0) {
        _state = G4VideoStateStopped;
        G4LogWrite(@"video stream_no_url id=%@", (vid != nil ? vid : @""));
        [self _notifyState];
        [self _notifyMessage:@"Server returned no stream URL." isError:YES];
        return;
    }

    startNum = [plist objectForKey:@"start"];
    durNum = [plist objectForKey:@"duration"];
    wNum = [plist objectForKey:@"width"];
    hNum = [plist objectForKey:@"height"];
    itag = [plist objectForKey:@"itag"];

    _streamStart = (startNum != nil && [startNum respondsToSelector:@selector(doubleValue)])
        ? [startNum doubleValue] : 0.0;
    if (_streamStart < 0.0) {
        _streamStart = 0.0;
    }
    if (durNum != nil && [durNum respondsToSelector:@selector(doubleValue)]) {
        double d = [durNum doubleValue];
        if (d > 0.0) {
            _duration = d;
        }
    }
    _currentPosition = _streamStart;
    _videoWidth = (wNum != nil && [wNum intValue] > 0) ? (NSInteger)[wNum intValue] : 426;
    _videoHeight = (hNum != nil && [hNum intValue] > 0) ? (NSInteger)[hNum intValue] : 240;
    [_currentItag release];
    _currentItag = ([itag isKindOfClass:[NSString class]]) ? [itag copy] : nil;

    if ([urlPath hasPrefix:@"http://"] || [urlPath hasPrefix:@"https://"]) {
        fullURL = urlPath;
    } else {
        fullURL = [NSString stringWithFormat:@"%@%@", [_api baseURL], urlPath];
    }

    G4LogWrite(@"video stream_ready id=%@ itag=%@ start=%.1f dur=%.0f size=%dx%d",
        (vid != nil ? vid : @""),
        (_currentItag != nil ? _currentItag : @"?"),
        _streamStart,
        _duration,
        (int)_videoWidth,
        (int)_videoHeight);

    [self _notifyPosition];
    [self _launchMPlayerWithURL:fullURL];
}

- (void)_launchMPlayerWithURL:(NSString *)fullURL {
    MPlayerTask *task;

    [self _stopMPlayer];
    if (_mplayerPath == nil || [_mplayerPath length] == 0) {
        _state = G4VideoStateStopped;
        [self _notifyState];
        [self _notifyMessage:@"MPlayer is missing from G4 Video.app." isError:YES];
        return;
    }

    task = [[MPlayerTask alloc] initWithMPlayerPath:_mplayerPath
                                                url:fullURL
                                        pictureView:_pictureView
                                      initialVolume:_volume];
    [task setDelegate:self];
    [task setQuitTimeout:_quitTimeout];
    if (![task start]) {
        [task release];
        _state = G4VideoStateStopped;
        [self _notifyState];
        [self _notifyMessage:@"Could not start MPlayer." isError:YES];
        return;
    }
    _mplayer = task;
    /* Stay in G4VideoStatePreparing ("Preparing...") until the first picture. */
    [self _startMonitorTimer];
}

- (void)_stopMPlayer {
    if (_mplayer != nil) {
        MPlayerTask *old = _mplayer;
        _mplayer = nil;
        [old setDelegate:nil];
        [old stopAndWait];
        [old release];
    }
}

/* --- MPlayerTaskDelegate --- */

- (void)mplayerTask:(MPlayerTask *)task
    didRenderFirstFrameWithWidth:(int)width
                          height:(int)height {
    if (task != _mplayer) {
        return;
    }
    if (width > 0 && height > 0) {
        _videoWidth = (NSInteger)width;
        _videoHeight = (NSInteger)height;
    }
    _state = G4VideoStatePlaying;
    UpdateSystemActivity(UsrActivity);
    _lastActivityWake = [NSDate timeIntervalSinceReferenceDate];
    _activityWakeCount += 1;
    G4LogWrite(@"video first_frame id=%@ size=%dx%d",
        ([self currentVideoID] != nil ? [self currentVideoID] : @""),
        (int)_videoWidth, (int)_videoHeight);
    [self _notifyState];
    [self _notifyPosition];
    [self _notifyMessage:[self statusSummary] isError:NO];
}

- (void)mplayerTaskDidRenderFrame:(MPlayerTask *)task {
    if (task != _mplayer) {
        return;
    }
    if (_state == G4VideoStateBuffering) {
        _state = G4VideoStatePlaying;
        G4LogWrite(@"video buffering_recovered id=%@",
            ([self currentVideoID] != nil ? [self currentVideoID] : @""));
        [self _notifyState];
        [self _notifyMessage:[self statusSummary] isError:NO];
    }
}

- (void)mplayerTask:(MPlayerTask *)task didUpdateTimePosition:(double)seconds {
    double pos;

    if (task != _mplayer || _state == G4VideoStatePaused) {
        return;
    }
    pos = _streamStart + seconds;
    if (pos < 0.0) {
        pos = 0.0;
    }
    if (_duration > 0.0 && pos > _duration) {
        pos = _duration;
    }
    _currentPosition = pos;
    [self _notifyPosition];
}

- (void)mplayerTask:(MPlayerTask *)task didTerminateWithStatus:(int)status {
    BOOL earlyEnd;
    double resumePos;
    NSString *vid;

    (void)status;
    if (task != _mplayer) {
        return;
    }
    vid = [self currentVideoID];
    [_mplayer setDelegate:nil];
    [_mplayer release];
    _mplayer = nil;
    [self _cancelMonitorTimer];

    if (_state == G4VideoStateStopped) {
        return;
    }

    earlyEnd = NO;
    if (_state == G4VideoStatePreparing) {
        earlyEnd = YES;
    } else if (_duration > 0.0 && (_duration - _currentPosition) > 5.0) {
        earlyEnd = YES;
    }

    if (earlyEnd) {
        if (!_restartAttempted && vid != nil) {
            _restartAttempted = YES;
            _restartCount += 1;
            resumePos = _currentPosition;
            G4LogWrite(@"video early_end_restart id=%@ pos=%.1f dur=%.0f",
                vid, resumePos, _duration);
            [self _requestStreamAtStart:resumePos];
            return;
        }
        _state = G4VideoStateStopped;
        G4LogWrite(@"video early_end_error id=%@ pos=%.1f dur=%.0f",
            (vid != nil ? vid : @""), _currentPosition, _duration);
        [self _notifyState];
        [self _notifyMessage:@"Playback stopped unexpectedly." isError:YES];
        return;
    }

    _state = G4VideoStateStopped;
    if (_duration > 0.0) {
        _currentPosition = _duration;
    }
    _savedResumePosition = 0.0;
    G4LogWrite(@"video finished id=%@", (vid != nil ? vid : @""));
    [self _notifyState];
    [self _notifyPosition];
    [self _notifyMessage:@"Finished" isError:NO];
}

/* --- Monitor timer (position poll, 3 s stall, 10 min pause, screen wake) --- */

- (void)_startMonitorTimer {
    [self _cancelMonitorTimer];
    _monitorTimer = [[NSTimer timerWithTimeInterval:_monitorInterval
                                             target:self
                                           selector:@selector(_monitorTimerFired:)
                                           userInfo:nil
                                            repeats:YES] retain];
    [self _addTimerToAllModes:_monitorTimer];
}

- (void)_cancelMonitorTimer {
    if (_monitorTimer != nil) {
        [_monitorTimer invalidate];
        [_monitorTimer release];
        _monitorTimer = nil;
    }
}

- (void)_monitorTimerFired:(NSTimer *)timer {
    NSTimeInterval now;

    (void)timer;
    now = [NSDate timeIntervalSinceReferenceDate];

    if (_state == G4VideoStatePlaying || _state == G4VideoStateBuffering) {
        if (_mplayer == nil || ![_mplayer isRunning]) {
            return;
        }
        [_mplayer requestTimePosition];

        if ((now - _lastActivityWake) >= _activityInterval) {
            UpdateSystemActivity(UsrActivity);
            _lastActivityWake = now;
            _activityWakeCount += 1;
        }

        if (_state == G4VideoStatePlaying
            && [_mplayer hasFirstFrame]
            && [_mplayer lastFrameTime] > 0.0
            && (now - [_mplayer lastFrameTime]) >= _stallTimeout) {
            _state = G4VideoStateBuffering;
            G4LogWrite(@"video buffering id=%@",
                ([self currentVideoID] != nil ? [self currentVideoID] : @""));
            [self _notifyState];
            [self _notifyMessage:[self statusSummary] isError:NO];
        }
        return;
    }

    if (_state == G4VideoStatePaused && !_pausedLongStop) {
        if (_pausedAt > 0.0 && (now - _pausedAt) >= _longPauseTimeout) {
            _savedResumePosition = _currentPosition;
            _pausedLongStop = YES;
            [self _cancelMonitorTimer];
            [self _stopMPlayer];
            G4LogWrite(@"video pause_timeout id=%@ pos=%.1f",
                ([self currentVideoID] != nil ? [self currentVideoID] : @""),
                _savedResumePosition);
            [self _notifyState];
        }
    }
}

- (void)_addTimerToAllModes:(NSTimer *)timer {
    NSRunLoop *rl;

    rl = [NSRunLoop currentRunLoop];
    [rl addTimer:timer forMode:NSDefaultRunLoopMode];
    [rl addTimer:timer forMode:NSEventTrackingRunLoopMode];
    [rl addTimer:timer forMode:NSModalPanelRunLoopMode];
}

- (void)_notifyState {
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(videoPlayerDidChangeState:)]) {
        [_delegate videoPlayerDidChangeState:self];
    }
}

- (void)_notifyPosition {
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(videoPlayer:didUpdatePosition:duration:)]) {
        [_delegate videoPlayer:self
             didUpdatePosition:_currentPosition
                      duration:_duration];
    }
}

- (void)_notifyMessage:(NSString *)msg isError:(BOOL)isError {
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(videoPlayer:didShowMessage:isError:)]) {
        [_delegate videoPlayer:self didShowMessage:msg isError:isError];
    }
}

@end
