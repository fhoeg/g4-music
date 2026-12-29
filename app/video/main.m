/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "Compat.h"
#import "Api.h"
#import "PictureView.h"
#import "VideoPlayer.h"
#import "VideoAppController.h"
#include <signal.h>

@interface G4VideoApplication : NSApplication
@end

@implementation G4VideoApplication

- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown) {
        id del = [self delegate];
        if (del != nil
            && [del respondsToSelector:@selector(handleKeyEvent:)]
            && [del handleKeyEvent:event]) {
            return;
        }
    }
    [super sendEvent:event];
}

@end

#ifndef G4_TESTING
int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool;
    NSUserDefaults *defaults;
    NSString *baseURL;
    NSString *logPath;
    NSString *version;
    G4Api *api;
    G4VideoPlayer *player;
    VideoAppController *controller;

    (void)argc;
    (void)argv;
    pool = [[NSAutoreleasePool alloc] init];

    signal(SIGPIPE, SIG_IGN);
    [PictureView initializeQuickTime];

    defaults = [NSUserDefaults standardUserDefaults];
    baseURL = [defaults stringForKey:@"BaseURL"];
    if (baseURL == nil || [baseURL length] == 0) {
        baseURL = @"http://10.77.0.1:8080";
    }
    logPath = [defaults stringForKey:@"LogPath"];

    version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if (version == nil || [version length] == 0) {
        version = @"dev";
    }

    G4LogInitWithAppName(@"G4 Video", logPath, version, baseURL);

    [G4VideoApplication sharedApplication];

    api = [[G4Api alloc] initWithBaseURL:baseURL];
    player = [[G4VideoPlayer alloc] initWithApi:api];
    controller = [[VideoAppController alloc] initWithApi:api player:player];
    [NSApp setDelegate:(id)controller];
    [NSApp run];

    [controller release];
    [player release];
    [api release];
    [pool release];
    return 0;
}
#endif
