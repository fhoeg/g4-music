/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef FAKE_QTKIT_H
#define FAKE_QTKIT_H

#import <Cocoa/Cocoa.h>

typedef struct {
    long long timeValue;
    long timeScale;
    long flags;
} QTTime;

enum {
    QTMovieLoadStateError         = -1L,
    QTMovieLoadStateLoading       = 1000L,
    QTMovieLoadStateLoaded        = 2000L,
    QTMovieLoadStatePlayable      = 10000L,
    QTMovieLoadStatePlaythroughOK = 20000L,
    QTMovieLoadStateComplete      = 100000L
};

extern NSString *const QTMovieDidEndNotification;
extern NSString *const QTMovieLoadStateDidChangeNotification;
extern NSString *const QTMovieLoadStateAttribute;

QTTime QTMakeTime(long long timeValue, long timeScale);
NSString *QTStringFromTime(QTTime time);

@interface QTMovie : NSObject {
    NSURL *_url;
    BOOL _playing;
    QTTime _currentTime;
    QTTime _duration;
    float _rate;
    float _volume;
    long _loadState;
    BOOL _inDidEndNotification;
}

+ (id)movieWithURL:(NSURL *)url error:(NSError **)errorPtr;
- (id)initWithURL:(NSURL *)url error:(NSError **)errorPtr;

- (void)play;
- (void)stop;
- (float)rate;
- (void)setRate:(float)rate;
- (float)volume;
- (void)setVolume:(float)volume;
- (QTTime)currentTime;
- (void)setCurrentTime:(QTTime)time;
- (QTTime)duration;
- (id)attributeForKey:(NSString *)attributeKey;
- (NSURL *)fakeURL;
- (BOOL)fakeIsPlaying;

/* Test hooks */
- (void)fakeSetCurrentSeconds:(double)sec;
- (void)fakeSetDurationSeconds:(double)sec;
- (void)fakeSetLoadState:(long)loadState;
- (void)fakeTriggerDidEnd;

@end

@interface QTMovieView : NSView {
    QTMovie *_movie;
    BOOL _controllerVisible;
    BOOL _preservesAspectRatio;
    BOOL _editable;
    NSColor *_fillColor;
}

- (QTMovie *)movie;
- (void)setMovie:(QTMovie *)movie;
- (BOOL)isControllerVisible;
- (void)setControllerVisible:(BOOL)controllerVisible;
- (BOOL)preservesAspectRatio;
- (void)setPreservesAspectRatio:(BOOL)preservesAspectRatio;
- (BOOL)isEditable;
- (void)setEditable:(BOOL)editable;
- (NSColor *)fillColor;
- (void)setFillColor:(NSColor *)fillColor;
- (void)play:(id)sender;
- (void)pause:(id)sender;

@end

void FakeQTKitReset(void);
void FakeQTKitSetFailNextOpen(BOOL shouldFail);
void FakeQTKitSetDefaultDuration(double seconds);
void FakeQTKitSetInitialLoadState(long loadState);
QTMovie *FakeQTKitLastMovie(void);
NSArray *FakeQTKitOpenedURLs(void);
NSArray *FakeQTKitSeekHistory(void);
int FakeQTKitPlayCount(void);
BOOL FakeQTKitDeallocatedDuringDidEnd(void);

#endif
