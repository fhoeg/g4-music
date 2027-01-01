/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Runtime sound loader for G4 Chat.
 * Loads Apple iChat sounds at runtime from /Applications/iChat.app if present,
 * falling back to /System/Library/Sounds. Never embeds Apple sound files.
 */

#ifndef G4_CHAT_SOUND_H
#define G4_CHAT_SOUND_H

#import "Compat.h"

@interface G4ChatSound : NSObject {
    BOOL _enabled;
    NSString *_sentPath;
    NSString *_receivedPath;
    NSSound *_activeSound;
}

- (id)init;
- (BOOL)isEnabled;
- (void)setEnabled:(BOOL)enabled;
- (NSString *)sentSoundPath;
- (NSString *)receivedSoundPath;

- (void)playSent;
- (void)playReceived;
- (void)stop;

@end

#endif
