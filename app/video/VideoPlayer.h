/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef G4_VIDEO_PLAYER_H
#define G4_VIDEO_PLAYER_H

#import "Compat.h"
#import "Api.h"
#import "PictureView.h"
#import "MPlayerTask.h"

typedef enum {
    G4VideoStateStopped   = 0,
    G4VideoStatePreparing = 1,
    G4VideoStatePlaying   = 2,
    G4VideoStateBuffering = 3,
    G4VideoStatePaused    = 4
} G4VideoState;

@interface G4VideoPlayer : NSObject {
    G4Api *_api;
    PictureView *_pictureView;
    NSString *_mplayerPath;
    id _delegate;

    G4VideoState _state;
    MPlayerTask *_mplayer;
    NSDictionary *_currentVideo;
    NSInteger _playGen;

    double _streamStart;
    double _duration;
    double _currentPosition;
    double _savedResumePosition;
    NSInteger _videoWidth;
    NSInteger _videoHeight;
    NSString *_currentItag;
    float _volume;

    BOOL _restartAttempted;
    NSInteger _restartCount;
    BOOL _pausedLongStop;
    NSTimeInterval _pausedAt;

    NSTimer *_monitorTimer;
    NSTimeInterval _monitorInterval;
    NSTimeInterval _activityInterval;
    NSTimeInterval _lastActivityWake;
    NSTimeInterval _stallTimeout;
    NSTimeInterval _longPauseTimeout;
    NSTimeInterval _quitTimeout;
    NSInteger _activityWakeCount;
}

- (id)initWithApi:(G4Api *)api;
- (void)setDelegate:(id)delegate;
- (void)setPictureView:(PictureView *)pictureView;
- (void)setMPlayerPath:(NSString *)path;
- (NSString *)mplayerPath;

- (void)setMonitorInterval:(NSTimeInterval)seconds;
- (void)setActivityInterval:(NSTimeInterval)seconds;
- (void)setStallTimeout:(NSTimeInterval)seconds;
- (void)setLongPauseTimeout:(NSTimeInterval)seconds;
- (void)setQuitTimeout:(NSTimeInterval)seconds;

- (G4VideoState)state;
- (NSDictionary *)currentVideo;
- (NSString *)currentVideoID;
- (MPlayerTask *)currentMPlayerTask;
- (double)streamStart;
- (double)duration;
- (double)currentPosition;
- (double)savedResumePosition;
- (NSInteger)videoWidth;
- (NSInteger)videoHeight;
- (NSString *)currentItag;
- (float)volume;
- (void)setVolume:(float)volume;
- (BOOL)isPausedLongStopped;
- (NSInteger)restartCount;
- (NSInteger)activityWakeCount;
- (NSString *)statusSummary;

- (void)playVideo:(NSDictionary *)video;
- (void)seekToTime:(double)seconds;
- (void)togglePlayPause;
- (void)stop;

@end

@interface NSObject (G4VideoPlayerDelegate)
- (void)videoPlayerDidChangeState:(G4VideoPlayer *)player;
- (void)videoPlayer:(G4VideoPlayer *)player
     didUpdatePosition:(double)position
              duration:(double)duration;
- (void)videoPlayer:(G4VideoPlayer *)player
     didShowMessage:(NSString *)message
            isError:(BOOL)isError;
@end

#endif
