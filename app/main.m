/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "Compat.h"
#import "Api.h"
#import "Player.h"
#import "AppController.h"

@interface G4Application : NSApplication
@end

@implementation G4Application

- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown) {
        NSString *chars = [event charactersIgnoringModifiers];
        NSUInteger flags = [event modifierFlags];
        NSUInteger mods = flags & (NSCommandKeyMask
                                   | NSControlKeyMask
                                   | NSAlternateKeyMask
                                   | NSShiftKeyMask);
        if (mods == 0 && chars != nil && [chars isEqualToString:@" "]) {
            NSWindow *kw = [self keyWindow];
            id fr = (kw != nil ? [kw firstResponder] : nil);
            if (!(fr != nil && [fr isKindOfClass:[NSText class]])) {
                id del = [self delegate];
                if (del != nil && [del respondsToSelector:@selector(handleSpaceKey)]) {
                    [del handleSpaceKey];
                    return;
                }
            }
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
    float pollSec;
    float stallSec;
    G4Api *api;
    G4Player *player;
    AppController *controller;

    (void)argc;
    (void)argv;
    pool = [[NSAutoreleasePool alloc] init];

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

    G4LogInit(logPath, version, baseURL);

    [G4Application sharedApplication];

    api = [[G4Api alloc] initWithBaseURL:baseURL];
    player = [[G4Player alloc] initWithApi:api];

    pollSec = [defaults floatForKey:@"PollInterval"];
    if (pollSec > 0.0f) {
        [player setPollInterval:(NSTimeInterval)pollSec];
    }
    stallSec = [defaults floatForKey:@"StallTimeout"];
    if (stallSec > 0.0f) {
        [player setStallTimeout:(NSTimeInterval)stallSec];
    }

    controller = [[AppController alloc] initWithApi:api player:player];
    [NSApp setDelegate:(id)controller];
    [NSApp run];

    [controller release];
    [player release];
    [api release];
    [pool release];
    return 0;
}
#endif
