/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "LocalPlaylists.h"
#import "Api.h"
#import "G4IPC.h"

static BOOL G4EnsureDirectoryTree(NSString *dirPath) {
    NSFileManager *fm;
    NSString *parent;

    if (dirPath == nil || [dirPath length] == 0) {
        return NO;
    }
    fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:dirPath]) {
        return YES;
    }
    parent = [dirPath stringByDeletingLastPathComponent];
    if (parent != nil && [parent length] > 0 && ![parent isEqualToString:dirPath]) {
        if (![fm fileExistsAtPath:parent]) {
            G4EnsureDirectoryTree(parent);
        }
    }
    return [fm createDirectoryAtPath:dirPath attributes:[NSDictionary dictionary]];
}

static NSMutableDictionary *G4CleanStoredTrack(id rawTrack) {
    NSDictionary *src;
    id tid;
    id title;
    id artist;
    id album;
    id dur;
    id playable;
    NSMutableDictionary *clean;

    if (rawTrack == nil || ![rawTrack isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    src = (NSDictionary *)rawTrack;
    tid = [src objectForKey:@"id"];
    if (tid == nil || ![tid isKindOfClass:[NSString class]] || [(NSString *)tid length] == 0) {
        return nil;
    }
    title = [src objectForKey:@"title"];
    if (title == nil || ![title isKindOfClass:[NSString class]] || [(NSString *)title length] == 0) {
        title = tid;
    }

    clean = [NSMutableDictionary dictionary];
    [clean setObject:tid forKey:@"id"];
    [clean setObject:title forKey:@"title"];

    artist = [src objectForKey:@"artist"];
    if (artist != nil && [artist isKindOfClass:[NSString class]] && [(NSString *)artist length] > 0) {
        [clean setObject:artist forKey:@"artist"];
    }
    album = [src objectForKey:@"album"];
    if (album != nil && [album isKindOfClass:[NSString class]] && [(NSString *)album length] > 0) {
        [clean setObject:album forKey:@"album"];
    }
    dur = [src objectForKey:@"duration"];
    if (dur != nil && [dur respondsToSelector:@selector(intValue)]) {
        int d = [dur intValue];
        if (d > 0) {
            [clean setObject:[NSNumber numberWithInt:d] forKey:@"duration"];
        }
    }
    playable = [src objectForKey:@"playable"];
    [clean setObject:[NSNumber numberWithBool:(playable == nil ? YES : [playable boolValue])]
              forKey:@"playable"];
    return clean;
}

@interface G4LocalPlaylistStore (Private)
- (NSString *)_generateLocalID;
- (NSMutableDictionary *)_mutablePlaylistWithID:(NSString *)playlistID;
- (BOOL)_moveDamagedFileAside;
- (void)_handleDamagedFile;
- (void)_setLastError:(NSString *)msg;
@end

@implementation G4LocalPlaylistStore

+ (BOOL)isLocalPlaylistID:(NSString *)playlistID {
    return (playlistID != nil
            && [playlistID isKindOfClass:[NSString class]]
            && [playlistID hasPrefix:@"local-"]);
}

+ (NSString *)defaultFilePath {
    return [NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Application Support/G4 Music/Playlists.plist"];
}

- (id)initWithFilePath:(NSString *)filePath {
    self = [super init];
    if (self != nil) {
        if (filePath != nil && [filePath length] > 0) {
            _filePath = [filePath copy];
        } else {
            _filePath = [[G4LocalPlaylistStore defaultFilePath] copy];
        }
        _playlists = [[NSMutableArray alloc] init];
        _lastChatPlaylistID = nil;
        _lastDamagedBackupPath = nil;
        _lastErrorMessage = nil;
        _refuseSaveForDamagedFile = NO;
        _idSeq = 1;
    }
    return self;
}

- (void)dealloc {
    [_filePath release];
    [_playlists release];
    [_lastChatPlaylistID release];
    [_lastDamagedBackupPath release];
    [_lastErrorMessage release];
    [super dealloc];
}

- (NSString *)filePath {
    return _filePath;
}

- (NSString *)lastDamagedBackupPath {
    return _lastDamagedBackupPath;
}

- (NSString *)lastErrorMessage {
    return _lastErrorMessage;
}

- (BOOL)hasUnmovedDamagedFile {
    return _refuseSaveForDamagedFile;
}

- (void)_setLastError:(NSString *)msg {
    [_lastErrorMessage release];
    _lastErrorMessage = (msg != nil ? [msg copy] : nil);
}

- (NSArray *)playlists {
    return _playlists;
}

- (NSMutableDictionary *)_mutablePlaylistWithID:(NSString *)playlistID {
    NSUInteger i;

    if (playlistID == nil || [playlistID length] == 0) {
        return nil;
    }
    for (i = 0; i < [_playlists count]; i++) {
        NSMutableDictionary *pl = [_playlists objectAtIndex:i];
        if ([[pl objectForKey:@"id"] isEqualToString:playlistID]) {
            return pl;
        }
    }
    return nil;
}

- (NSDictionary *)playlistWithID:(NSString *)playlistID {
    return [self _mutablePlaylistWithID:playlistID];
}

- (NSArray *)playlistsMatchingTitle:(NSString *)title {
    NSMutableArray *matches = [NSMutableArray array];
    NSString *trimmed;
    NSUInteger i;

    if (title == nil || ![title isKindOfClass:[NSString class]]) {
        return matches;
    }
    trimmed = [title stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length] == 0) {
        return matches;
    }
    for (i = 0; i < [_playlists count]; i++) {
        NSDictionary *pl = [_playlists objectAtIndex:i];
        NSString *t = [pl objectForKey:@"title"];
        if (t != nil && [t localizedCaseInsensitiveCompare:trimmed] == NSOrderedSame) {
            [matches addObject:pl];
        }
    }
    return matches;
}

- (NSString *)lastChatPlaylistID {
    if (_lastChatPlaylistID != nil
        && [self _mutablePlaylistWithID:_lastChatPlaylistID] != nil) {
        return _lastChatPlaylistID;
    }
    return nil;
}

- (BOOL)setLastChatPlaylistID:(NSString *)playlistID {
    NSString *oldLast;

    [self _setLastError:nil];
    if (playlistID != nil && [playlistID length] > 0) {
        if ([self _mutablePlaylistWithID:playlistID] == nil) {
            return NO;
        }
    } else {
        playlistID = nil;
    }
    if ((_lastChatPlaylistID == nil && playlistID == nil)
        || (_lastChatPlaylistID != nil && playlistID != nil
            && [_lastChatPlaylistID isEqualToString:playlistID])) {
        return YES;
    }
    oldLast = [[_lastChatPlaylistID copy] autorelease];
    [_lastChatPlaylistID release];
    _lastChatPlaylistID = (playlistID != nil ? [playlistID copy] : nil);
    if (![self save]) {
        [_lastChatPlaylistID release];
        _lastChatPlaylistID = (oldLast != nil ? [oldLast copy] : nil);
        return NO;
    }
    return YES;
}

- (NSArray *)tracksForPlaylistID:(NSString *)playlistID {
    NSDictionary *pl = [self _mutablePlaylistWithID:playlistID];
    NSArray *tracks;

    if (pl == nil) {
        return [NSArray array];
    }
    tracks = [pl objectForKey:@"tracks"];
    return (tracks != nil ? tracks : [NSArray array]);
}

- (NSInteger)totalDurationSecondsForPlaylistID:(NSString *)playlistID {
    NSArray *tracks = [self tracksForPlaylistID:playlistID];
    NSUInteger i;
    NSInteger total = 0;

    for (i = 0; i < [tracks count]; i++) {
        NSDictionary *t = [tracks objectAtIndex:i];
        id dur = [t objectForKey:@"duration"];
        if (dur != nil && [dur respondsToSelector:@selector(intValue)]) {
            int d = [dur intValue];
            if (d > 0) {
                total += d;
            }
        }
    }
    return total;
}

- (BOOL)_moveDamagedFileAside {
    NSFileManager *fm;
    NSString *base;
    NSString *dest;
    int suffix = 1;
    BOOL moved;

    fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:_filePath]) {
        return NO;
    }
    base = [_filePath stringByAppendingString:@".damaged"];
    dest = base;
    while ([fm fileExistsAtPath:dest] && suffix < 1000) {
        suffix += 1;
        dest = [NSString stringWithFormat:@"%@-%d", base, suffix];
    }
    moved = [fm movePath:_filePath toPath:dest handler:nil];
    if (moved) {
        [_lastDamagedBackupPath release];
        _lastDamagedBackupPath = [dest copy];
        G4LogWrite(@"local_playlists moved damaged file aside");
    }
    return moved;
}

- (void)_handleDamagedFile {
    if ([self _moveDamagedFileAside]) {
        _refuseSaveForDamagedFile = NO;
        [self _setLastError:@"Damaged Playlists.plist was moved aside as a backup."];
    } else {
        _refuseSaveForDamagedFile = YES;
        [self _setLastError:@"Playlists.plist is damaged and could not be backed up. Saving is disabled to protect it."];
        G4LogWrite(@"local_playlists damaged_file_move_failed save_locked");
    }
}

- (BOOL)load {
    NSFileManager *fm;
    NSData *data;
    id parsed;
    NSDictionary *root;
    id rawList;
    NSArray *arr;
    NSMutableArray *loaded;
    NSMutableSet *seenIDs;
    NSUInteger i;

    [_playlists removeAllObjects];
    [_lastChatPlaylistID release];
    _lastChatPlaylistID = nil;
    [_lastDamagedBackupPath release];
    _lastDamagedBackupPath = nil;
    _refuseSaveForDamagedFile = NO;
    [self _setLastError:nil];

    fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:_filePath]) {
        return YES;
    }

    data = [NSData dataWithContentsOfFile:_filePath];
    if (data == nil || [data length] == 0) {
        [self _handleDamagedFile];
        return NO;
    }

    parsed = [NSPropertyListSerialization propertyListFromData:data
                                              mutabilityOption:NSPropertyListImmutable
                                                        format:NULL
                                              errorDescription:NULL];
    if (parsed == nil || ![parsed isKindOfClass:[NSDictionary class]]) {
        [self _handleDamagedFile];
        return NO;
    }
    root = (NSDictionary *)parsed;
    rawList = [root objectForKey:@"playlists"];
    if (rawList == nil || ![rawList isKindOfClass:[NSArray class]]) {
        [self _handleDamagedFile];
        return NO;
    }

    arr = (NSArray *)rawList;
    loaded = [NSMutableArray arrayWithCapacity:[arr count]];
    seenIDs = [NSMutableSet set];
    for (i = 0; i < [arr count] && [loaded count] < G4_LOCAL_PLAYLIST_MAX_COUNT; i++) {
        id itemObj = [arr objectAtIndex:i];
        NSDictionary *item;
        id pidObj;
        id titleObj;
        id tracksObj;
        NSMutableArray *cleanTracks;
        NSMutableDictionary *entry;
        NSUInteger j;

        if (itemObj == nil || ![itemObj isKindOfClass:[NSDictionary class]]) {
            [self _handleDamagedFile];
            return NO;
        }
        item = (NSDictionary *)itemObj;
        pidObj = [item objectForKey:@"id"];
        titleObj = [item objectForKey:@"title"];
        tracksObj = [item objectForKey:@"tracks"];
        if (![G4LocalPlaylistStore isLocalPlaylistID:pidObj]
            || titleObj == nil || ![titleObj isKindOfClass:[NSString class]]
            || [(NSString *)titleObj length] == 0
            || tracksObj == nil || ![tracksObj isKindOfClass:[NSArray class]]) {
            [self _handleDamagedFile];
            return NO;
        }
        if ([seenIDs containsObject:pidObj]) {
            continue;
        }
        [seenIDs addObject:pidObj];

        cleanTracks = [NSMutableArray array];
        for (j = 0; j < [(NSArray *)tracksObj count] && [cleanTracks count] < G4_LOCAL_PLAYLIST_MAX_TRACKS; j++) {
            NSMutableDictionary *ct = G4CleanStoredTrack([(NSArray *)tracksObj objectAtIndex:j]);
            if (ct != nil) {
                [cleanTracks addObject:ct];
            }
        }

        entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            pidObj, @"id",
            titleObj, @"title",
            cleanTracks, @"tracks",
            nil];
        if ([item objectForKey:@"created"] != nil) {
            [entry setObject:[item objectForKey:@"created"] forKey:@"created"];
        }
        if ([item objectForKey:@"saved_youtube_id"] != nil
            && [[item objectForKey:@"saved_youtube_id"] isKindOfClass:[NSString class]]) {
            [entry setObject:[item objectForKey:@"saved_youtube_id"] forKey:@"saved_youtube_id"];
        }
        if ([item objectForKey:@"last_save_request_id"] != nil
            && [[item objectForKey:@"last_save_request_id"] isKindOfClass:[NSString class]]) {
            [entry setObject:[item objectForKey:@"last_save_request_id"] forKey:@"last_save_request_id"];
        }
        if ([item objectForKey:@"save_uncertain"] != nil
            && [[item objectForKey:@"save_uncertain"] respondsToSelector:@selector(boolValue)]
            && [[item objectForKey:@"save_uncertain"] boolValue]) {
            [entry setObject:[NSNumber numberWithBool:YES] forKey:@"save_uncertain"];
        }
        [loaded addObject:entry];
    }

    [_playlists setArray:loaded];
    {
        id lastObj = [root objectForKey:@"last_chat_playlist_id"];
        if (lastObj != nil && [G4LocalPlaylistStore isLocalPlaylistID:lastObj]
            && [self _mutablePlaylistWithID:(NSString *)lastObj] != nil) {
            _lastChatPlaylistID = [(NSString *)lastObj copy];
        }
    }
    G4LogWrite(@"local_playlists loaded count=%ld", (long)[_playlists count]);
    return YES;
}

- (BOOL)save {
    NSString *dir;
    NSMutableDictionary *root;
    NSData *data;
    BOOL ok;

    if (_refuseSaveForDamagedFile) {
        [self _setLastError:@"Playlists.plist is damaged and could not be backed up. Saving is disabled to protect it."];
        G4LogWrite(@"local_playlists save_refused damaged_file_in_place");
        return NO;
    }

    dir = [_filePath stringByDeletingLastPathComponent];
    if (dir != nil && [dir length] > 0) {
        if (!G4EnsureDirectoryTree(dir)) {
            [self _setLastError:@"Could not save local playlists to disk."];
            G4LogWrite(@"local_playlists save_failed dir");
            return NO;
        }
    }

    root = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:1], @"version",
        _playlists, @"playlists",
        nil];
    if (_lastChatPlaylistID != nil
        && [self _mutablePlaylistWithID:_lastChatPlaylistID] != nil) {
        [root setObject:_lastChatPlaylistID forKey:@"last_chat_playlist_id"];
    }
    data = [NSPropertyListSerialization dataFromPropertyList:root
                                                      format:NSPropertyListXMLFormat_v1_0
                                            errorDescription:NULL];
    if (data == nil) {
        [self _setLastError:@"Could not save local playlists to disk."];
        return NO;
    }
    ok = [data writeToFile:_filePath atomically:YES];
    if (!ok) {
        [self _setLastError:@"Could not save local playlists to disk."];
        G4LogWrite(@"local_playlists save_failed");
    } else {
        [self _setLastError:nil];
    }
    return ok;
}

- (NSString *)_generateLocalID {
    unsigned int attempt;

    for (attempt = 0; attempt < 256; attempt++) {
        double t = [NSDate timeIntervalSinceReferenceDate];
        unsigned int hi = (unsigned int)((long long)t & 0xFFFFFFFFu);
        unsigned int lo = (unsigned int)((t - floor(t)) * 1000000.0);
        unsigned int m1;
        unsigned int m2;
        unsigned int m3;
        unsigned int v;
        unsigned int s1;
        unsigned int s2;
        NSString *candidate;

        _idSeq += 1;
        m1 = lo << 11;
        m2 = _idSeq * 2654435761u;
        m3 = attempt * 2246822519u;
        v = hi ^ m1 ^ m2 ^ m3;
        s1 = v >> 16;
        v = v ^ s1;
        v *= 2246822507u;
        s2 = v >> 13;
        v = v ^ s2;
        candidate = [NSString stringWithFormat:@"local-%08x", v];
        if ([self _mutablePlaylistWithID:candidate] == nil) {
            return candidate;
        }
    }
    return [NSString stringWithFormat:@"local-%08x", _idSeq + 1];
}

- (BOOL)_titleExists:(NSString *)candidate excludingID:(NSString *)excludeID {
    NSUInteger i;

    for (i = 0; i < [_playlists count]; i++) {
        NSDictionary *pl = [_playlists objectAtIndex:i];
        NSString *pid = [pl objectForKey:@"id"];
        NSString *t = [pl objectForKey:@"title"];
        if (excludeID != nil && pid != nil && [pid isEqualToString:excludeID]) {
            continue;
        }
        if (t != nil && [t localizedCaseInsensitiveCompare:candidate] == NSOrderedSame) {
            return YES;
        }
    }
    return NO;
}

- (NSString *)uniqueTitleForBaseTitle:(NSString *)baseTitle
                          excludingID:(NSString *)excludeID {
    NSString *clean;
    NSString *cand;
    int num = 2;

    clean = (baseTitle != nil)
        ? [baseTitle stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    if ([clean length] == 0) {
        clean = @"Untitled Playlist";
    }
    if ([clean length] > G4_LOCAL_PLAYLIST_MAX_TITLE_CHARS) {
        clean = [clean substringToIndex:G4_LOCAL_PLAYLIST_MAX_TITLE_CHARS];
    }
    if (![self _titleExists:clean excludingID:excludeID]) {
        return clean;
    }

    while (num < 1000) {
        NSString *suffix = [NSString stringWithFormat:@" %d", num];
        NSUInteger maxBase = (G4_LOCAL_PLAYLIST_MAX_TITLE_CHARS > [suffix length])
            ? (G4_LOCAL_PLAYLIST_MAX_TITLE_CHARS - [suffix length])
            : 1;
        NSString *trimmedBase = ([clean length] > maxBase)
            ? [clean substringToIndex:maxBase]
            : clean;
        cand = [trimmedBase stringByAppendingString:suffix];
        if (![self _titleExists:cand excludingID:excludeID]) {
            return cand;
        }
        num += 1;
    }
    return clean;
}

- (NSDictionary *)addPlaylistWithTitle:(NSString *)title
                                tracks:(NSArray *)tracks
                          errorMessage:(NSString **)outError {
    NSString *pid;
    NSString *finalTitle;
    NSMutableArray *cleanTracks;
    NSMutableDictionary *entry;
    NSUInteger i;

    if (outError != NULL) {
        *outError = nil;
    }
    if ([_playlists count] >= G4_LOCAL_PLAYLIST_MAX_COUNT) {
        if (outError != NULL) {
            *outError = @"Maximum of 50 local playlists reached. Delete one first.";
        }
        return nil;
    }
    if (tracks == nil || [tracks count] == 0) {
        if (outError != NULL) {
            *outError = @"Cannot save an empty playlist.";
        }
        return nil;
    }

    cleanTracks = [NSMutableArray arrayWithCapacity:[tracks count]];
    for (i = 0; i < [tracks count] && [cleanTracks count] < G4_LOCAL_PLAYLIST_MAX_TRACKS; i++) {
        NSMutableDictionary *ct = G4CleanStoredTrack([tracks objectAtIndex:i]);
        if (ct != nil) {
            [cleanTracks addObject:ct];
        }
    }
    if ([cleanTracks count] == 0) {
        if (outError != NULL) {
            *outError = @"Cannot save an empty playlist.";
        }
        return nil;
    }

    pid = [self _generateLocalID];
    finalTitle = [self uniqueTitleForBaseTitle:title excludingID:nil];
    entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        pid, @"id",
        finalTitle, @"title",
        cleanTracks, @"tracks",
        [NSNumber numberWithDouble:[NSDate timeIntervalSinceReferenceDate]], @"created",
        nil];
    [_playlists addObject:entry];
    if (![self save]) {
        [_playlists removeObjectIdenticalTo:entry];
        if (outError != NULL) {
            *outError = (_lastErrorMessage != nil
                ? _lastErrorMessage
                : @"Could not save playlist to disk.");
        }
        return nil;
    }
    G4LogWrite(@"local_playlist created id=%@ tracks=%ld", pid, (long)[cleanTracks count]);
    return entry;
}

- (BOOL)appendTracks:(NSArray *)tracks
        toPlaylistID:(NSString *)playlistID
          addedCount:(NSUInteger *)outAddedCount
        errorMessage:(NSString **)outError {
    NSMutableDictionary *pl;
    NSMutableArray *existingTracks;
    NSMutableSet *existingIDs;
    NSMutableArray *toAdd;
    NSUInteger i;
    NSUInteger startCount;

    if (outAddedCount != NULL) {
        *outAddedCount = 0;
    }
    if (outError != NULL) {
        *outError = nil;
    }
    [self _setLastError:nil];

    pl = [self _mutablePlaylistWithID:playlistID];
    if (pl == nil) {
        if (outError != NULL) {
            *outError = @"Target local playlist no longer exists.";
        }
        return NO;
    }
    existingTracks = [pl objectForKey:@"tracks"];
    if (existingTracks == nil || ![existingTracks isKindOfClass:[NSMutableArray class]]) {
        existingTracks = [NSMutableArray array];
        [pl setObject:existingTracks forKey:@"tracks"];
    }
    startCount = [existingTracks count];
    if (startCount >= G4_LOCAL_PLAYLIST_MAX_TRACKS) {
        if (outError != NULL) {
            *outError = @"Playlist already has the maximum of 100 songs.";
        }
        return NO;
    }

    existingIDs = [NSMutableSet set];
    for (i = 0; i < startCount; i++) {
        NSDictionary *t = [existingTracks objectAtIndex:i];
        id tid = [t objectForKey:@"id"];
        if (tid != nil && [tid isKindOfClass:[NSString class]] && [(NSString *)tid length] > 0) {
            [existingIDs addObject:tid];
        }
    }

    toAdd = [NSMutableArray array];
    if (tracks != nil) {
        for (i = 0; i < [tracks count]; i++) {
            NSMutableDictionary *ct;
            NSString *tid;

            if (startCount + [toAdd count] >= G4_LOCAL_PLAYLIST_MAX_TRACKS) {
                break;
            }
            ct = G4CleanStoredTrack([tracks objectAtIndex:i]);
            if (ct == nil) {
                continue;
            }
            tid = [ct objectForKey:@"id"];
            if (tid == nil || [existingIDs containsObject:tid]) {
                continue;
            }
            [existingIDs addObject:tid];
            [toAdd addObject:ct];
        }
    }

    if ([toAdd count] == 0) {
        return YES;
    }

    [existingTracks addObjectsFromArray:toAdd];
    if (![self save]) {
        while ([existingTracks count] > startCount) {
            [existingTracks removeObjectAtIndex:([existingTracks count] - 1)];
        }
        if (outError != NULL) {
            *outError = (_lastErrorMessage != nil
                ? _lastErrorMessage
                : @"Could not save playlist changes to disk.");
        }
        return NO;
    }
    if (outAddedCount != NULL) {
        *outAddedCount = [toAdd count];
    }
    G4LogWrite(@"local_playlist appended id=%@ added=%ld total=%ld",
        playlistID, (long)[toAdd count], (long)[existingTracks count]);
    return YES;
}

- (NSString *)renamePlaylistID:(NSString *)playlistID
                       toTitle:(NSString *)newTitle {
    NSMutableDictionary *pl;
    NSString *sanitized;
    NSString *finalTitle;
    NSString *oldTitle;

    [self _setLastError:nil];
    pl = [self _mutablePlaylistWithID:playlistID];
    if (pl == nil) {
        return nil;
    }
    sanitized = G4IPCSanitizedString(newTitle, G4_LOCAL_PLAYLIST_MAX_TITLE_CHARS, YES);
    if (sanitized == nil) {
        [self _setLastError:@"Invalid playlist name."];
        return nil;
    }
    finalTitle = [self uniqueTitleForBaseTitle:sanitized excludingID:playlistID];
    oldTitle = [[[pl objectForKey:@"title"] copy] autorelease];
    [pl setObject:finalTitle forKey:@"title"];
    if (![self save]) {
        if (oldTitle != nil) {
            [pl setObject:oldTitle forKey:@"title"];
        }
        return nil;
    }
    G4LogWrite(@"local_playlist renamed id=%@", playlistID);
    return finalTitle;
}

- (BOOL)deletePlaylistID:(NSString *)playlistID {
    NSMutableDictionary *pl = [self _mutablePlaylistWithID:playlistID];
    NSUInteger idx;
    NSString *oldLast = nil;

    [self _setLastError:nil];
    if (pl == nil) {
        return NO;
    }
    idx = [_playlists indexOfObjectIdenticalTo:pl];
    if (_lastChatPlaylistID != nil && [_lastChatPlaylistID isEqualToString:playlistID]) {
        oldLast = [[_lastChatPlaylistID copy] autorelease];
        [_lastChatPlaylistID release];
        _lastChatPlaylistID = nil;
    }
    [pl retain];
    [_playlists removeObjectIdenticalTo:pl];
    if (![self save]) {
        if (idx <= [_playlists count]) {
            [_playlists insertObject:pl atIndex:idx];
        } else {
            [_playlists addObject:pl];
        }
        if (oldLast != nil) {
            [_lastChatPlaylistID release];
            _lastChatPlaylistID = [oldLast copy];
        }
        [pl release];
        return NO;
    }
    [pl release];
    G4LogWrite(@"local_playlist deleted id=%@", playlistID);
    return YES;
}

- (BOOL)removeTrack:(NSDictionary *)track
     fromPlaylistID:(NSString *)playlistID {
    NSMutableDictionary *pl;
    NSMutableArray *tracks;
    NSUInteger idx;
    NSString *targetID;
    NSUInteger i;

    [self _setLastError:nil];
    if (track == nil) {
        return NO;
    }
    pl = [self _mutablePlaylistWithID:playlistID];
    if (pl == nil) {
        return NO;
    }
    tracks = [pl objectForKey:@"tracks"];
    if (tracks == nil || ![tracks isKindOfClass:[NSMutableArray class]]) {
        return NO;
    }
    idx = [tracks indexOfObjectIdenticalTo:track];
    if (idx != NSNotFound) {
        id removed = [[tracks objectAtIndex:idx] retain];
        [tracks removeObjectAtIndex:idx];
        if (![self save]) {
            [tracks insertObject:removed atIndex:idx];
            [removed release];
            return NO;
        }
        [removed release];
        G4LogWrite(@"local_playlist removed_track id=%@ remaining=%ld",
            playlistID, (long)[tracks count]);
        return YES;
    }
    targetID = [track objectForKey:@"id"];
    if (targetID != nil && [targetID length] > 0) {
        for (i = 0; i < [tracks count]; i++) {
            NSDictionary *item = [tracks objectAtIndex:i];
            if ([[item objectForKey:@"id"] isEqualToString:targetID]) {
                id removed = [item retain];
                [tracks removeObjectAtIndex:i];
                if (![self save]) {
                    [tracks insertObject:removed atIndex:i];
                    [removed release];
                    return NO;
                }
                [removed release];
                G4LogWrite(@"local_playlist removed_track id=%@ remaining=%ld",
                    playlistID, (long)[tracks count]);
                return YES;
            }
        }
    }
    return NO;
}

- (BOOL)isPlaylistSavedToYouTube:(NSString *)playlistID {
    NSDictionary *pl = [self _mutablePlaylistWithID:playlistID];
    id savedID;

    if (pl == nil) {
        return NO;
    }
    savedID = [pl objectForKey:@"saved_youtube_id"];
    return (savedID != nil && [savedID isKindOfClass:[NSString class]] && [(NSString *)savedID length] > 0);
}

- (BOOL)isPlaylistSaveUncertain:(NSString *)playlistID {
    NSDictionary *pl = [self _mutablePlaylistWithID:playlistID];
    id flag;

    if (pl == nil) {
        return NO;
    }
    flag = [pl objectForKey:@"save_uncertain"];
    return (flag != nil && [flag respondsToSelector:@selector(boolValue)] && [flag boolValue]);
}

- (NSString *)lastSaveRequestIDForPlaylistID:(NSString *)playlistID {
    NSDictionary *pl = [self _mutablePlaylistWithID:playlistID];
    id reqID;

    if (pl == nil) {
        return nil;
    }
    reqID = [pl objectForKey:@"last_save_request_id"];
    if (reqID != nil && [reqID isKindOfClass:[NSString class]] && [(NSString *)reqID length] > 0) {
        return (NSString *)reqID;
    }
    return nil;
}

- (NSString *)generateAndStoreSaveRequestIDForPlaylistID:(NSString *)playlistID {
    NSMutableDictionary *pl = [self _mutablePlaylistWithID:playlistID];
    double t;
    unsigned int hi;
    unsigned int lo;
    unsigned int m1;
    unsigned int m2;
    unsigned int a;
    unsigned int b;
    unsigned int s1;
    unsigned int s2;
    NSString *reqID;

    NSString *oldReqID;

    [self _setLastError:nil];
    if (pl == nil) {
        return nil;
    }
    oldReqID = [[[pl objectForKey:@"last_save_request_id"] copy] autorelease];
    t = [NSDate timeIntervalSinceReferenceDate];
    hi = (unsigned int)((long long)t & 0xFFFFFFFFu);
    lo = (unsigned int)((t - floor(t)) * 1000000.0);
    _idSeq += 1;
    m1 = lo * 2654435761u;
    m2 = _idSeq * 2246822519u;
    a = hi ^ m1 ^ m2;
    s1 = a >> 16;
    a = a ^ s1;
    a *= 2246822507u;
    m1 = hi * 3266489917u;
    m2 = _idSeq * 668265263u;
    b = lo ^ m1 ^ m2;
    s2 = b >> 13;
    b = b ^ s2;
    b *= 3266489917u;
    reqID = [NSString stringWithFormat:@"%08x%08x", a, b];
    [pl setObject:reqID forKey:@"last_save_request_id"];
    if (![self save]) {
        if (oldReqID != nil) {
            [pl setObject:oldReqID forKey:@"last_save_request_id"];
        } else {
            [pl removeObjectForKey:@"last_save_request_id"];
        }
        return nil;
    }
    return reqID;
}

- (BOOL)markPlaylistSaveUncertain:(NSString *)playlistID {
    NSMutableDictionary *pl = [self _mutablePlaylistWithID:playlistID];
    id oldFlag;

    [self _setLastError:nil];
    if (pl == nil) {
        return NO;
    }
    oldFlag = [[[pl objectForKey:@"save_uncertain"] retain] autorelease];
    [pl setObject:[NSNumber numberWithBool:YES] forKey:@"save_uncertain"];
    if (![self save]) {
        if (oldFlag != nil) {
            [pl setObject:oldFlag forKey:@"save_uncertain"];
        } else {
            [pl removeObjectForKey:@"save_uncertain"];
        }
        return NO;
    }
    G4LogWrite(@"local_playlist marked_save_uncertain id=%@", playlistID);
    return YES;
}

- (BOOL)markPlaylistID:(NSString *)playlistID
        savedYouTubeID:(NSString *)youtubeID {
    NSMutableDictionary *pl = [self _mutablePlaylistWithID:playlistID];
    NSString *oldSaved;
    id oldUncertain;

    [self _setLastError:nil];
    if (pl == nil || youtubeID == nil || [youtubeID length] == 0) {
        return NO;
    }
    oldSaved = [[[pl objectForKey:@"saved_youtube_id"] copy] autorelease];
    oldUncertain = [[[pl objectForKey:@"save_uncertain"] retain] autorelease];
    [pl setObject:youtubeID forKey:@"saved_youtube_id"];
    [pl removeObjectForKey:@"save_uncertain"];
    if (![self save]) {
        if (oldSaved != nil) {
            [pl setObject:oldSaved forKey:@"saved_youtube_id"];
        } else {
            [pl removeObjectForKey:@"saved_youtube_id"];
        }
        if (oldUncertain != nil) {
            [pl setObject:oldUncertain forKey:@"save_uncertain"];
        }
        return NO;
    }
    G4LogWrite(@"local_playlist marked_saved id=%@", playlistID);
    return YES;
}

@end
