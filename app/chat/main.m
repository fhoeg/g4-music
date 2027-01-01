/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "Compat.h"
#import "Api.h"
#import "ChatAppController.h"
#include <signal.h>

#ifndef G4_TESTING
int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool;
    NSUserDefaults *defaults;
    NSString *baseURL;
    NSString *logPath;
    NSString *version;
    G4Api *api;
    G4ChatAppController *controller;

    (void)argc;
    (void)argv;
    pool = [[NSAutoreleasePool alloc] init];

    signal(SIGPIPE, SIG_IGN);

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

    G4LogInitWithAppName(@"G4 Chat", logPath, version, baseURL);

    [NSApplication sharedApplication];

    api = [[G4Api alloc] initWithBaseURL:baseURL];
    controller = [[G4ChatAppController alloc] initWithApi:api];
    [NSApp setDelegate:(id)controller];
    [NSApp run];

    [controller release];
    [api release];
    [pool release];
    return 0;
}
#endif
