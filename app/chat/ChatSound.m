/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "ChatSound.h"

static NSString *const kG4ChatSoundsEnabledKey = @"ChatSoundsEnabled";

static NSString *G4FindFirstExisting(NSArray *candidates) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSUInteger i;

    for (i = 0; i < [candidates count]; i++) {
        NSString *p = [candidates objectAtIndex:i];
        if ([fm fileExistsAtPath:p]) {
            return p;
        }
    }
    return nil;
}

@implementation G4ChatSound

- (id)init {
    NSUserDefaults *defaults;
    id saved;
    NSString *ichatRes;
    NSArray *sentCandidates;
    NSArray *recvCandidates;

    self = [super init];
    if (self != nil) {
        _enabled = YES;
        defaults = [NSUserDefaults standardUserDefaults];
        saved = [defaults objectForKey:kG4ChatSoundsEnabledKey];
        if (saved != nil && [saved respondsToSelector:@selector(boolValue)]) {
            _enabled = [saved boolValue];
        }

        ichatRes = @"/Applications/iChat.app/Contents/Resources";
        sentCandidates = [NSArray arrayWithObjects:
            [ichatRes stringByAppendingPathComponent:@"Sent Message.aiff"],
            [ichatRes stringByAppendingPathComponent:@"Sounds/Sent Message.aiff"],
            @"/System/Library/Sounds/Pop.aiff",
            @"/System/Library/Sounds/Tink.aiff",
            nil];
        recvCandidates = [NSArray arrayWithObjects:
            [ichatRes stringByAppendingPathComponent:@"Received Message.aiff"],
            [ichatRes stringByAppendingPathComponent:@"Sounds/Received Message.aiff"],
            @"/System/Library/Sounds/Glass.aiff",
            @"/System/Library/Sounds/Ping.aiff",
            nil];

        _sentPath = [G4FindFirstExisting(sentCandidates) copy];
        _receivedPath = [G4FindFirstExisting(recvCandidates) copy];
        _activeSound = nil;
    }
    return self;
}

- (void)dealloc {
    [self stop];
    [_sentPath release];
    [_receivedPath release];
    [super dealloc];
}

- (BOOL)isEnabled { return _enabled; }

- (void)setEnabled:(BOOL)enabled {
    _enabled = enabled;
    [[NSUserDefaults standardUserDefaults] setBool:_enabled
                                            forKey:kG4ChatSoundsEnabledKey];
}

- (NSString *)sentSoundPath { return _sentPath; }
- (NSString *)receivedSoundPath { return _receivedPath; }

- (void)_playPath:(NSString *)path {
    NSSound *snd;

    if (!_enabled || path == nil || [path length] == 0) {
        return;
    }
    [self stop];
    snd = [[NSSound alloc] initWithContentsOfFile:path byReference:YES];
    if (snd != nil) {
        if ([snd play]) {
            _activeSound = snd;
        } else {
            [snd release];
        }
    }
}

- (void)playSent {
    [self _playPath:_sentPath];
}

- (void)playReceived {
    [self _playPath:_receivedPath];
}

- (void)stop {
    if (_activeSound != nil) {
        [_activeSound stop];
        [_activeSound release];
        _activeSound = nil;
    }
}

@end
