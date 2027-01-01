/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * MPlayerOSXVOProto is copied from MPlayer r28284, libvo/vo_macosx.h
 * (copyright MPlayer authors, GPL-2.0-or-later).
 */

#ifndef G4_MPLAYER_TASK_H
#define G4_MPLAYER_TASK_H

#import "Compat.h"
#import "PictureView.h"
#include <stddef.h>

/* Distributed Objects protocol from MPlayer r28284, libvo/vo_macosx.h */
@protocol MPlayerOSXVOProto
- (int) startWithWidth: (bycopy int)width
            withHeight: (bycopy int)height
             withBytes: (bycopy int)bytes
            withAspect: (bycopy int)aspect;
- (void) stop;
- (void) render;
- (void) toggleFullscreen;
- (void) ontop;
@end

@interface MPlayerTask : NSObject <MPlayerOSXVOProto> {
    NSString *_mplayerPath;
    NSString *_url;
    NSString *_bufferName;
    PictureView *_pictureView;
    id _delegate;

    NSTask *_task;
    NSConnection *_conn;
    NSMutableString *_stdoutBuf;

    unsigned char *_pic;
    int _picW;
    int _picH;
    size_t _picSize;

    BOOL _running;
    BOOL _stopping;
    BOOL _paused;
    BOOL _hasFirstFrame;
    float _volume;
    NSTimeInterval _quitTimeout;
    NSTimeInterval _lastFrameTime;
    int _pid;
}

+ (NSString *)mplayerSupportDirectory;
+ (NSString *)installedMPlayerPath;
+ (NSString *)defaultMPlayerPath;
+ (void)setIgnoreDefaultsMPlayerPath:(BOOL)ignore;

- (id)initWithMPlayerPath:(NSString *)mplayerPath
                      url:(NSString *)url
              pictureView:(PictureView *)pictureView
            initialVolume:(float)volume;

- (void)setDelegate:(id)delegate;
- (void)setQuitTimeout:(NSTimeInterval)seconds;

- (BOOL)start;
- (void)stopAndWait;

- (void)setPaused:(BOOL)paused;
- (BOOL)isPaused;
- (void)setVolume:(float)volume;
- (void)requestTimePosition;

- (BOOL)isRunning;
- (BOOL)hasFirstFrame;
- (NSTimeInterval)lastFrameTime;
- (int)processIdentifier;
- (NSString *)bufferName;

@end

@interface NSObject (MPlayerTaskDelegate)
- (void)mplayerTask:(MPlayerTask *)task
    didRenderFirstFrameWithWidth:(int)width
                          height:(int)height;
- (void)mplayerTaskDidRenderFrame:(MPlayerTask *)task;
- (void)mplayerTask:(MPlayerTask *)task didUpdateTimePosition:(double)seconds;
- (void)mplayerTask:(MPlayerTask *)task didTerminateWithStatus:(int)status;
@end

#endif
