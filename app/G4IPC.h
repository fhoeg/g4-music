/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Shared NSDistributedNotificationCenter constants and strict command
 * validation helpers for G4 Chat <-> G4 Music / G4 Video (Step 2).
 * Mac OS X 10.4 Tiger compatible (Objective-C 1.0, pure ASCII).
 */

#ifndef G4_IPC_H
#define G4_IPC_H

#import "Compat.h"
#include <math.h>
#include <string.h>

#define G4_IPC_MUSIC_COMMAND_NOTE @"com.g4music.G4Music.Command"
#define G4_IPC_MUSIC_STATE_NOTE   @"com.g4music.G4Music.State"
#define G4_IPC_MUSIC_PING_NOTE    @"com.g4music.G4Music.Ping"

#define G4_IPC_VIDEO_COMMAND_NOTE @"com.g4music.G4Video.Command"
#define G4_IPC_VIDEO_STATE_NOTE   @"com.g4music.G4Video.State"
#define G4_IPC_VIDEO_PING_NOTE    @"com.g4music.G4Video.Ping"

#define G4_IPC_MAX_QUERY_CHARS           200
#define G4_IPC_MAX_PLAYLIST_TITLE_CHARS  60
#define G4_IPC_MIN_PLAYLIST_MINUTES      10
#define G4_IPC_MIN_PLAYLIST_ADD_MINUTES  5
#define G4_IPC_MAX_PLAYLIST_MINUTES      120
#define G4_IPC_MAX_PLAYLIST_SONGS        40
#define G4_IPC_MAX_SONG_ARTIST_CHARS     80
#define G4_IPC_MAX_SONG_TITLE_CHARS      120
#define G4_IPC_MAX_STATE_PLAYLISTS       20
#define G4_IPC_MAX_LOCAL_PLAYLISTS_IPC   50

static inline BOOL G4IPCStringHasControlChars(NSString *str) {
    NSUInteger i;
    NSUInteger len;

    if (str == nil) {
        return YES;
    }
    len = [str length];
    for (i = 0; i < len; i++) {
        unichar ch = [str characterAtIndex:i];
        if (ch < 0x20 || ch == 0x7F || (ch >= 0x80 && ch <= 0x9F)) {
            return YES;
        }
    }
    return NO;
}

static inline NSString *G4IPCSanitizedString(id rawValue,
                                             NSUInteger maxChars,
                                             BOOL forbidAngleBrackets) {
    NSString *s;
    NSString *trimmed;

    if (rawValue == nil || ![rawValue isKindOfClass:[NSString class]]) {
        return nil;
    }
    s = (NSString *)rawValue;
    if (G4IPCStringHasControlChars(s)) {
        return nil;
    }
    if (forbidAngleBrackets) {
        if ([s rangeOfString:@"<"].location != NSNotFound
            || [s rangeOfString:@">"].location != NSNotFound) {
            return nil;
        }
    }
    trimmed = [s stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length] == 0 || [trimmed length] > maxChars) {
        return nil;
    }
    return trimmed;
}

static inline NSString *G4IPCSanitizedQuery(id rawQuery) {
    return G4IPCSanitizedString(rawQuery, G4_IPC_MAX_QUERY_CHARS, NO);
}

static inline BOOL G4IPCExtractIntRange(id rawNum,
                                        int minVal,
                                        int maxVal,
                                        int *outVal) {
    NSNumber *num;
    const char *oct;
    double dv;
    int iv;

    if (rawNum == nil || ![rawNum isKindOfClass:[NSNumber class]]) {
        return NO;
    }
    num = (NSNumber *)rawNum;
    oct = [num objCType];
    if (oct == NULL || strcmp(oct, "c") == 0 || strcmp(oct, "B") == 0) {
        return NO;
    }
    dv = [num doubleValue];
    iv = [num intValue];
    if (fabs(dv - (double)iv) > 0.0001) {
        return NO;
    }
    if (iv < minVal || iv > maxVal) {
        return NO;
    }
    if (outVal != NULL) {
        *outVal = iv;
    }
    return YES;
}

static inline BOOL G4IPCExtractVolume(id rawVolume, int *outVolume) {
    return G4IPCExtractIntRange(rawVolume, 0, 100, outVolume);
}

static inline BOOL G4IPCValidateMusicCommand(NSDictionary *info,
                                      NSString **outAction,
                                      NSString **outQuery,
                                      int *outVolume) {
    id rawAct;
    NSString *act;
    NSUInteger keyCount;

    if (info == nil || ![info isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    rawAct = [info objectForKey:@"action"];
    if (rawAct == nil || ![rawAct isKindOfClass:[NSString class]]) {
        return NO;
    }
    act = (NSString *)rawAct;
    keyCount = [[info allKeys] count];

    if ([act isEqualToString:@"music_play"] || [act isEqualToString:@"music_search"]) {
        NSString *q;
        if (keyCount != 2) {
            return NO;
        }
        q = G4IPCSanitizedQuery([info objectForKey:@"query"]);
        if (q == nil) {
            return NO;
        }
        if (outAction != NULL) {
            *outAction = act;
        }
        if (outQuery != NULL) {
            *outQuery = q;
        }
        return YES;
    }

    if ([act isEqualToString:@"music_pause"]
        || [act isEqualToString:@"music_resume"]
        || [act isEqualToString:@"music_next"]) {
        if (keyCount != 1) {
            return NO;
        }
        if (outAction != NULL) {
            *outAction = act;
        }
        return YES;
    }

    if ([act isEqualToString:@"music_volume"]) {
        int vol = 0;
        if (keyCount != 2) {
            return NO;
        }
        if (!G4IPCExtractVolume([info objectForKey:@"volume"], &vol)) {
            return NO;
        }
        if (outAction != NULL) {
            *outAction = act;
        }
        if (outVolume != NULL) {
            *outVolume = vol;
        }
        return YES;
    }

    return NO;
}

static inline BOOL G4IPCValidateMusicPlaylistSongs(id rawSongs,
                                                   NSArray **outSongs) {
    NSArray *songsArr;
    NSUInteger count;
    NSUInteger i;
    NSMutableArray *cleanSongs;

    if (rawSongs == nil || ![rawSongs isKindOfClass:[NSArray class]]) {
        return NO;
    }
    songsArr = (NSArray *)rawSongs;
    count = [songsArr count];
    if (count < 1 || count > G4_IPC_MAX_PLAYLIST_SONGS) {
        return NO;
    }
    cleanSongs = [NSMutableArray arrayWithCapacity:count];
    for (i = 0; i < count; i++) {
        id entryObj = [songsArr objectAtIndex:i];
        NSDictionary *entry;
        NSString *artist;
        NSString *songTitle;

        if (entryObj == nil || ![entryObj isKindOfClass:[NSDictionary class]]) {
            return NO;
        }
        entry = (NSDictionary *)entryObj;
        if ([[entry allKeys] count] != 2) {
            return NO;
        }
        artist = G4IPCSanitizedString([entry objectForKey:@"artist"],
                                      G4_IPC_MAX_SONG_ARTIST_CHARS,
                                      NO);
        songTitle = G4IPCSanitizedString([entry objectForKey:@"title"],
                                         G4_IPC_MAX_SONG_TITLE_CHARS,
                                         NO);
        if (artist == nil || songTitle == nil) {
            return NO;
        }
        [cleanSongs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            artist, @"artist",
            songTitle, @"title",
            nil]];
    }
    if (outSongs != NULL) {
        *outSongs = cleanSongs;
    }
    return YES;
}

static inline BOOL G4IPCValidateMusicPlaylistCommand(NSDictionary *info,
                                                     NSString **outTitle,
                                                     int *outMinutes,
                                                     NSArray **outSongs) {
    id rawAct;
    NSString *title;
    int minutes = 0;
    NSArray *cleanSongs = nil;

    if (info == nil || ![info isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    if ([[info allKeys] count] != 4) {
        return NO;
    }
    rawAct = [info objectForKey:@"action"];
    if (rawAct == nil || ![rawAct isKindOfClass:[NSString class]]) {
        return NO;
    }
    if (![(NSString *)rawAct isEqualToString:@"music_playlist"]) {
        return NO;
    }
    title = G4IPCSanitizedString([info objectForKey:@"title"],
                                 G4_IPC_MAX_PLAYLIST_TITLE_CHARS,
                                 YES);
    if (title == nil) {
        return NO;
    }
    if (!G4IPCExtractIntRange([info objectForKey:@"minutes"],
                              G4_IPC_MIN_PLAYLIST_MINUTES,
                              G4_IPC_MAX_PLAYLIST_MINUTES,
                              &minutes)) {
        return NO;
    }
    if (!G4IPCValidateMusicPlaylistSongs([info objectForKey:@"songs"], &cleanSongs)) {
        return NO;
    }

    if (outTitle != NULL) {
        *outTitle = title;
    }
    if (outMinutes != NULL) {
        *outMinutes = minutes;
    }
    if (outSongs != NULL) {
        *outSongs = cleanSongs;
    }
    return YES;
}

static inline BOOL G4IPCValidateMusicPlaylistAddCommand(NSDictionary *info,
                                                        NSString **outTitle,
                                                        BOOL *outHasMinutes,
                                                        int *outMinutes,
                                                        NSArray **outSongs) {
    id rawAct;
    NSArray *keys;
    NSUInteger i;
    NSUInteger keyCount;
    BOOL hasTitle = NO;
    BOOL hasMinutes = NO;
    BOOL hasSongs = NO;
    NSString *title = nil;
    int minutes = 0;
    NSArray *cleanSongs = nil;

    if (info == nil || ![info isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    rawAct = [info objectForKey:@"action"];
    if (rawAct == nil || ![rawAct isKindOfClass:[NSString class]]) {
        return NO;
    }
    if (![(NSString *)rawAct isEqualToString:@"music_playlist_add"]) {
        return NO;
    }
    keys = [info allKeys];
    keyCount = [keys count];
    if (keyCount < 2 || keyCount > 4) {
        return NO;
    }
    for (i = 0; i < keyCount; i++) {
        id k = [keys objectAtIndex:i];
        if (![k isKindOfClass:[NSString class]]) {
            return NO;
        }
        if ([k isEqualToString:@"action"]) {
            continue;
        } else if ([k isEqualToString:@"songs"]) {
            hasSongs = YES;
        } else if ([k isEqualToString:@"title"]) {
            hasTitle = YES;
        } else if ([k isEqualToString:@"minutes"]) {
            hasMinutes = YES;
        } else {
            return NO;
        }
    }
    if (!hasSongs) {
        return NO;
    }
    if (!G4IPCValidateMusicPlaylistSongs([info objectForKey:@"songs"], &cleanSongs)) {
        return NO;
    }
    if (hasTitle) {
        title = G4IPCSanitizedString([info objectForKey:@"title"],
                                     G4_IPC_MAX_PLAYLIST_TITLE_CHARS,
                                     YES);
        if (title == nil) {
            return NO;
        }
    }
    if (hasMinutes) {
        if (!G4IPCExtractIntRange([info objectForKey:@"minutes"],
                                  G4_IPC_MIN_PLAYLIST_ADD_MINUTES,
                                  G4_IPC_MAX_PLAYLIST_MINUTES,
                                  &minutes)) {
            return NO;
        }
    }

    if (outTitle != NULL) {
        *outTitle = title;
    }
    if (outHasMinutes != NULL) {
        *outHasMinutes = hasMinutes;
    }
    if (outMinutes != NULL) {
        *outMinutes = minutes;
    }
    if (outSongs != NULL) {
        *outSongs = cleanSongs;
    }
    return YES;
}

static inline BOOL G4IPCValidateVideoCommand(NSDictionary *info, NSString **outQuery) {
    id rawAct;
    NSString *q;

    if (info == nil || ![info isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    if ([[info allKeys] count] != 2) {
        return NO;
    }
    rawAct = [info objectForKey:@"action"];
    if (rawAct == nil || ![rawAct isKindOfClass:[NSString class]]) {
        return NO;
    }
    if (![(NSString *)rawAct isEqualToString:@"video_search"]) {
        return NO;
    }
    q = G4IPCSanitizedQuery([info objectForKey:@"query"]);
    if (q == nil) {
        return NO;
    }
    if (outQuery != NULL) {
        *outQuery = q;
    }
    return YES;
}

#endif
