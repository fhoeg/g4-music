/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "ChatActions.h"

static NSString *G4JSONEscapeString(NSString *str) {
    NSMutableString *out;
    NSUInteger i;
    NSUInteger len;

    if (str == nil) {
        return @"";
    }
    len = [str length];
    out = [NSMutableString stringWithCapacity:(len + 8)];
    for (i = 0; i < len; i++) {
        unichar ch = [str characterAtIndex:i];
        if (ch == '"') {
            [out appendString:@"\\\""];
        } else if (ch == '\\') {
            [out appendString:@"\\\\"];
        } else if (ch == '\n' || ch == '\r' || ch == '\t') {
            [out appendString:@" "];
        } else if (ch < 0x20 || ch == 0x7F || (ch >= 0x80 && ch <= 0x9F)) {
            continue;
        } else {
            [out appendFormat:@"%C", ch];
        }
    }
    return out;
}

static BOOL G4IsRawActionLine(NSString *line) {
    NSString *trimmed;
    NSUInteger len;
    NSUInteger idx = 0;
    BOOL hadWrap = NO;

    if (line == nil) {
        return NO;
    }
    trimmed = [line stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    len = [trimmed length];
    while (idx < len) {
        unichar c = [trimmed characterAtIndex:idx];
        if (c == '*' || c == '_' || c == '`') {
            hadWrap = YES;
            idx += 1;
        } else {
            break;
        }
    }
    if (len - idx < 6) {
        return NO;
    }
    if (![[trimmed substringFromIndex:idx] hasPrefix:@"ACTION"]) {
        return NO;
    }
    idx += 6;
    while (idx < len) {
        unichar c = [trimmed characterAtIndex:idx];
        if (c == '*' || c == '_' || c == '`') {
            idx += 1;
        } else {
            break;
        }
    }
    if (idx == len) {
        (void)hadWrap;
        return YES;
    }
    {
        unichar nextCh = [trimmed characterAtIndex:idx];
        return (nextCh == ' ' || nextCh == '\t' || nextCh == ':' || nextCh == '{');
    }
}

static void G4ScanJSONBraces(NSString *line,
                             int *ioDepth,
                             BOOL *ioInStr,
                             BOOL *ioEscape,
                             BOOL *ioSeenOpen) {
    NSUInteger i;
    NSUInteger len;

    if (line == nil) {
        return;
    }
    len = [line length];
    for (i = 0; i < len; i++) {
        unichar ch = [line characterAtIndex:i];
        if (*ioInStr) {
            if (*ioEscape) {
                *ioEscape = NO;
            } else if (ch == '\\') {
                *ioEscape = YES;
            } else if (ch == '"') {
                *ioInStr = NO;
            }
            continue;
        }
        if (ch == '"') {
            *ioInStr = YES;
        } else if (ch == '{') {
            *ioDepth += 1;
            *ioSeenOpen = YES;
        } else if (ch == '}') {
            if (*ioDepth > 0) {
                *ioDepth -= 1;
            }
        }
    }
}

static NSString *G4TruncateString(NSString *str, NSUInteger maxLen) {
    if (str == nil) {
        return @"";
    }
    if ([str length] <= maxLen) {
        return str;
    }
    return [str substringToIndex:maxLen];
}

@interface G4ChatActionController (Private)
- (BOOL)_isAppRunningNamed:(NSString *)appName;
- (NSDictionary *)_resolvePlaylistAddCommand:(NSDictionary *)cmd errorNoteOut:(NSString **)outErrNote;
- (void)_postCommand:(NSDictionary *)cmd isVideo:(BOOL)isVideo;
- (void)_sendPingIsVideo:(BOOL)isVideo;
- (void)_launchAppNamed:(NSString *)appName;
- (void)_cancelMusicLaunchTimer;
- (void)_cancelVideoLaunchTimer;
- (void)_musicLaunchTimedOut:(NSTimer *)timer;
- (void)_videoLaunchTimedOut:(NSTimer *)timer;
- (void)_handleMusicStateNotification:(NSNotification *)note;
- (void)_handleVideoStateNotification:(NSNotification *)note;
- (void)_notifyNote:(NSString *)note forMindID:(NSString *)mindID;
@end

@implementation G4ChatActionController

+ (NSDictionary *)validateServerAction:(NSDictionary *)rawAction {
    id rawDo;
    NSString *doName;
    NSUInteger keyCount;
    NSDictionary *cmd;
    NSString *outAct = nil;
    NSString *outQuery = nil;
    int outVol = 0;

    if (rawAction == nil || ![rawAction isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    rawDo = [rawAction objectForKey:@"do"];
    if (rawDo == nil || ![rawDo isKindOfClass:[NSString class]]) {
        return nil;
    }
    doName = (NSString *)rawDo;
    keyCount = [[rawAction allKeys] count];

    if ([doName isEqualToString:@"music_play"] || [doName isEqualToString:@"music_search"]) {
        NSString *q;
        if (keyCount != 2) {
            return nil;
        }
        q = G4IPCSanitizedQuery([rawAction objectForKey:@"query"]);
        if (q == nil) {
            return nil;
        }
        cmd = [NSDictionary dictionaryWithObjectsAndKeys:
            doName, @"action",
            q, @"query",
            nil];
        return G4IPCValidateMusicCommand(cmd, &outAct, &outQuery, &outVol) ? cmd : nil;
    }

    if ([doName isEqualToString:@"music_pause"]
        || [doName isEqualToString:@"music_resume"]
        || [doName isEqualToString:@"music_next"]) {
        if (keyCount != 1) {
            return nil;
        }
        cmd = [NSDictionary dictionaryWithObjectsAndKeys:
            doName, @"action",
            nil];
        return G4IPCValidateMusicCommand(cmd, &outAct, &outQuery, &outVol) ? cmd : nil;
    }

    if ([doName isEqualToString:@"music_volume"]) {
        int vol = 0;
        if (keyCount != 2) {
            return nil;
        }
        if (!G4IPCExtractVolume([rawAction objectForKey:@"volume"], &vol)) {
            return nil;
        }
        cmd = [NSDictionary dictionaryWithObjectsAndKeys:
            doName, @"action",
            [NSNumber numberWithInt:vol], @"volume",
            nil];
        return G4IPCValidateMusicCommand(cmd, &outAct, &outQuery, &outVol) ? cmd : nil;
    }

    if ([doName isEqualToString:@"music_playlist"]) {
        id rawTitle;
        id rawMinutes;
        id rawSongs;
        NSString *cleanTitle = nil;
        int cleanMinutes = 0;
        NSArray *cleanSongs = nil;

        if (keyCount != 4) {
            return nil;
        }
        rawTitle = [rawAction objectForKey:@"title"];
        rawMinutes = [rawAction objectForKey:@"minutes"];
        rawSongs = [rawAction objectForKey:@"songs"];
        if (rawTitle == nil || rawMinutes == nil || rawSongs == nil) {
            return nil;
        }
        cmd = [NSDictionary dictionaryWithObjectsAndKeys:
            doName, @"action",
            rawTitle, @"title",
            rawMinutes, @"minutes",
            rawSongs, @"songs",
            nil];
        if (!G4IPCValidateMusicPlaylistCommand(cmd, &cleanTitle, &cleanMinutes, &cleanSongs)) {
            return nil;
        }
        return [NSDictionary dictionaryWithObjectsAndKeys:
            doName, @"action",
            cleanTitle, @"title",
            [NSNumber numberWithInt:cleanMinutes], @"minutes",
            cleanSongs, @"songs",
            nil];
    }

    if ([doName isEqualToString:@"music_playlist_add"]) {
        NSArray *keys = [rawAction allKeys];
        NSUInteger i;
        BOOL hasTitle = NO;
        BOOL hasMinutes = NO;
        BOOL hasSongs = NO;
        NSMutableDictionary *cand;
        NSString *cleanTitle = nil;
        BOOL outHasMinutes = NO;
        int cleanMinutes = 0;
        NSArray *cleanSongs = nil;
        NSMutableDictionary *outCmd;

        if (keyCount < 2 || keyCount > 4) {
            return nil;
        }
        for (i = 0; i < keyCount; i++) {
            id k = [keys objectAtIndex:i];
            if (![k isKindOfClass:[NSString class]]) {
                return nil;
            }
            if ([k isEqualToString:@"do"]) {
                continue;
            } else if ([k isEqualToString:@"songs"]) {
                hasSongs = YES;
            } else if ([k isEqualToString:@"title"]) {
                hasTitle = YES;
            } else if ([k isEqualToString:@"minutes"]) {
                hasMinutes = YES;
            } else {
                return nil;
            }
        }
        if (!hasSongs) {
            return nil;
        }
        cand = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            doName, @"action",
            [rawAction objectForKey:@"songs"], @"songs",
            nil];
        if (hasTitle) {
            id rt = [rawAction objectForKey:@"title"];
            if (rt == nil) {
                return nil;
            }
            [cand setObject:rt forKey:@"title"];
        }
        if (hasMinutes) {
            id rm = [rawAction objectForKey:@"minutes"];
            if (rm == nil) {
                return nil;
            }
            [cand setObject:rm forKey:@"minutes"];
        }
        if (!G4IPCValidateMusicPlaylistAddCommand(cand, &cleanTitle, &outHasMinutes, &cleanMinutes, &cleanSongs)) {
            return nil;
        }
        outCmd = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            doName, @"action",
            cleanSongs, @"songs",
            nil];
        if (cleanTitle != nil) {
            [outCmd setObject:cleanTitle forKey:@"title"];
        }
        if (outHasMinutes) {
            [outCmd setObject:[NSNumber numberWithInt:cleanMinutes] forKey:@"minutes"];
        }
        return outCmd;
    }

    if ([doName isEqualToString:@"video_search"]) {
        NSString *q;
        if (keyCount != 2) {
            return nil;
        }
        q = G4IPCSanitizedQuery([rawAction objectForKey:@"query"]);
        if (q == nil) {
            return nil;
        }
        cmd = [NSDictionary dictionaryWithObjectsAndKeys:
            doName, @"action",
            q, @"query",
            nil];
        return G4IPCValidateVideoCommand(cmd, &outQuery) ? cmd : nil;
    }

    return nil;
}

+ (NSString *)stripRawActionLines:(NSString *)text {
    NSArray *lines;
    NSMutableArray *kept;
    NSUInteger i;
    NSUInteger count;
    BOOL inAction = NO;
    BOOL awaitingBrace = NO;
    int depth = 0;
    BOOL inStr = NO;
    BOOL escape = NO;
    BOOL seenOpen = NO;

    if (text == nil || [text length] == 0) {
        return text;
    }
    if ([text rangeOfString:@"ACTION"].location == NSNotFound) {
        return text;
    }
    lines = [text componentsSeparatedByString:@"\n"];
    count = [lines count];
    kept = [NSMutableArray arrayWithCapacity:count];
    for (i = 0; i < count; i++) {
        NSString *ln = [lines objectAtIndex:i];
        if (inAction) {
            G4ScanJSONBraces(ln, &depth, &inStr, &escape, &seenOpen);
            if (depth <= 0) {
                inAction = NO;
                depth = 0;
                inStr = NO;
                escape = NO;
                seenOpen = NO;
            }
            continue;
        }
        if (awaitingBrace) {
            NSString *trimmed = [ln stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
            awaitingBrace = NO;
            if ([trimmed hasPrefix:@"{"]) {
                depth = 0;
                inStr = NO;
                escape = NO;
                seenOpen = NO;
                G4ScanJSONBraces(ln, &depth, &inStr, &escape, &seenOpen);
                if (seenOpen && depth > 0) {
                    inAction = YES;
                }
                continue;
            }
        }
        if (G4IsRawActionLine(ln)) {
            depth = 0;
            inStr = NO;
            escape = NO;
            seenOpen = NO;
            G4ScanJSONBraces(ln, &depth, &inStr, &escape, &seenOpen);
            if (seenOpen && depth > 0) {
                inAction = YES;
            } else if (!seenOpen) {
                awaitingBrace = YES;
            }
        } else {
            [kept addObject:ln];
        }
    }
    while ([kept count] > 0) {
        NSString *last = [[kept lastObject] stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([last length] == 0) {
            [kept removeLastObject];
        } else {
            break;
        }
    }
    return [kept componentsJoinedByString:@"\n"];
}

+ (NSString *)noteForDispatchedCommand:(NSDictionary *)cmd {
    NSString *act = (cmd != nil) ? [cmd objectForKey:@"action"] : nil;

    if ([act isEqualToString:@"music_play"]) {
        return @"Loading in G4 Music (an uncached song takes about 45 s)...";
    }
    if ([act isEqualToString:@"music_search"]) {
        return @"Searching G4 Music...";
    }
    if ([act isEqualToString:@"music_pause"]) {
        return @"Paused G4 Music.";
    }
    if ([act isEqualToString:@"music_resume"]) {
        return @"Resumed G4 Music.";
    }
    if ([act isEqualToString:@"music_next"]) {
        return @"Skipped to the next song in G4 Music.";
    }
    if ([act isEqualToString:@"music_volume"]) {
        int vol = [[cmd objectForKey:@"volume"] intValue];
        return [NSString stringWithFormat:@"Set G4 Music volume to %d%%.", vol];
    }
    if ([act isEqualToString:@"music_playlist"]) {
        return @"Checking songs in G4 Music...";
    }
    if ([act isEqualToString:@"music_playlist_add"]) {
        NSString *t = [cmd objectForKey:@"title"];
        if (t != nil && [t length] > 0) {
            return [NSString stringWithFormat:@"Checking songs to add to \"%@\" in G4 Music...", t];
        }
        return @"Checking songs to add to playlist in G4 Music...";
    }
    if ([act isEqualToString:@"video_search"]) {
        return @"Searching G4 Video...";
    }
    return nil;
}

- (id)initWithDelegate:(id)delegate {
    self = [super init];
    if (self != nil) {
        _delegate = delegate;
        _ipcRegistered = NO;
        _musicReady = NO;
        _videoReady = NO;
        _musicState = [@"not_running" copy];
        _musicTitle = [@"" copy];
        _musicArtist = [@"" copy];
        _musicVolume = -1;
        _musicLocalPlaylists = [[NSMutableArray alloc] init];
        _musicSelectedPlaylist = [@"" copy];
        _musicLastPlaylist = [@"" copy];
        _hasMusicLocalPlaylistsInfo = NO;

        _pendingMusicCommand = nil;
        _pendingMusicMindID = nil;
        _musicLaunchTimer = nil;

        _pendingVideoCommand = nil;
        _pendingVideoMindID = nil;
        _videoLaunchTimer = nil;

        _launchTimeout = 30.0;
        _testingMode = NO;
        _testMusicRunning = NO;
        _testVideoRunning = NO;
        _testLaunchedApps = [[NSMutableArray alloc] init];
        _testPingedApps = [[NSMutableArray alloc] init];
        _testPostedCommands = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc {
    [self stopObserving];
    [self _cancelMusicLaunchTimer];
    [self _cancelVideoLaunchTimer];
    [_musicState release];
    [_musicTitle release];
    [_musicArtist release];
    [_musicLocalPlaylists release];
    [_musicSelectedPlaylist release];
    [_musicLastPlaylist release];
    [_pendingMusicCommand release];
    [_pendingMusicMindID release];
    [_pendingVideoCommand release];
    [_pendingVideoMindID release];
    [_testLaunchedApps release];
    [_testPingedApps release];
    [_testPostedCommands release];
    [super dealloc];
}

- (BOOL)isMusicReady { return _musicReady; }
- (BOOL)isVideoReady { return _videoReady; }

- (void)setTestingMode:(BOOL)testing {
    _testingMode = testing;
}

- (void)setTestingAppRunning:(BOOL)running forVideo:(BOOL)isVideo {
    if (isVideo) {
        _testVideoRunning = running;
    } else {
        _testMusicRunning = running;
    }
}

- (void)setLaunchTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _launchTimeout = seconds;
    }
}

- (NSArray *)testLaunchedApps { return _testLaunchedApps; }
- (NSArray *)testPingedApps { return _testPingedApps; }
- (NSArray *)testPostedCommands { return _testPostedCommands; }

- (void)clearTestRecords {
    [_testLaunchedApps removeAllObjects];
    [_testPingedApps removeAllObjects];
    [_testPostedCommands removeAllObjects];
}

- (void)startObserving {
    NSDistributedNotificationCenter *dnc;

    if (_ipcRegistered) {
        return;
    }
    dnc = [NSDistributedNotificationCenter defaultCenter];
    [dnc addObserver:self
            selector:@selector(_handleMusicStateNotification:)
                name:G4_IPC_MUSIC_STATE_NOTE
              object:nil
  suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    [dnc addObserver:self
            selector:@selector(_handleVideoStateNotification:)
                name:G4_IPC_VIDEO_STATE_NOTE
              object:nil
  suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    _ipcRegistered = YES;

    /* Ask any already-running G4 Music / G4 Video to report state immediately. */
    [dnc postNotificationName:G4_IPC_MUSIC_PING_NOTE
                       object:nil
                     userInfo:nil
           deliverImmediately:YES];
    [dnc postNotificationName:G4_IPC_VIDEO_PING_NOTE
                       object:nil
                     userInfo:nil
           deliverImmediately:YES];
}

- (void)stopObserving {
    [self _cancelMusicLaunchTimer];
    [self _cancelVideoLaunchTimer];
    if (!_ipcRegistered) {
        return;
    }
    _ipcRegistered = NO;
    [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
}

- (BOOL)_isAppRunningNamed:(NSString *)appName {
    NSArray *apps;
    NSUInteger i;

    if (_testingMode) {
        if ([appName isEqualToString:@"G4 Music"]) {
            return (_testMusicRunning || _musicReady);
        }
        if ([appName isEqualToString:@"G4 Video"]) {
            return (_testVideoRunning || _videoReady);
        }
        return NO;
    }

    apps = [[NSWorkspace sharedWorkspace] launchedApplications];
    for (i = 0; i < [apps count]; i++) {
        NSDictionary *entry = [apps objectAtIndex:i];
        NSString *name = [entry objectForKey:@"NSApplicationName"];
        if (name != nil && [name isEqualToString:appName]) {
            return YES;
        }
    }
    return NO;
}

- (NSString *)currentMusicStateJSON {
    NSMutableString *json;

    if (!_testingMode && _musicReady && ![self _isAppRunningNamed:@"G4 Music"]) {
        _musicReady = NO;
        [_musicState release];
        _musicState = [@"not_running" copy];
        [_musicTitle release];
        _musicTitle = [@"" copy];
        [_musicArtist release];
        _musicArtist = [@"" copy];
        _musicVolume = -1;
        [_musicLocalPlaylists removeAllObjects];
        [_musicSelectedPlaylist release];
        _musicSelectedPlaylist = [@"" copy];
        [_musicLastPlaylist release];
        _musicLastPlaylist = [@"" copy];
        _hasMusicLocalPlaylistsInfo = NO;
    }

    if (!_musicReady) {
        return @"{\"state\":\"not_running\"}";
    }

    json = [NSMutableString stringWithFormat:
        @"{\"state\":\"%@\",\"title\":\"%@\",\"artist\":\"%@\"",
        G4JSONEscapeString(_musicState),
        G4JSONEscapeString(G4TruncateString(_musicTitle, 160)),
        G4JSONEscapeString(G4TruncateString(_musicArtist, 120))];
    if (_musicVolume >= 0 && _musicVolume <= 100) {
        [json appendFormat:@",\"volume\":%ld", (long)_musicVolume];
    }
    if (_hasMusicLocalPlaylistsInfo) {
        NSMutableArray *bounded = [NSMutableArray array];
        NSMutableSet *seenLower = [NSMutableSet set];
        NSUInteger i;

        /* Ensure last-changed and selected playlists are never dropped by truncation. */
        if ([_musicLastPlaylist length] > 0) {
            NSString *t = G4TruncateString(_musicLastPlaylist, G4_IPC_MAX_PLAYLIST_TITLE_CHARS);
            NSString *low = [t lowercaseString];
            if (![seenLower containsObject:low]) {
                [seenLower addObject:low];
                [bounded addObject:t];
            }
        }
        if ([_musicSelectedPlaylist length] > 0 && [bounded count] < G4_IPC_MAX_STATE_PLAYLISTS) {
            NSString *t = G4TruncateString(_musicSelectedPlaylist, G4_IPC_MAX_PLAYLIST_TITLE_CHARS);
            NSString *low = [t lowercaseString];
            if (![seenLower containsObject:low]) {
                [seenLower addObject:low];
                [bounded addObject:t];
            }
        }
        for (i = 0; i < [_musicLocalPlaylists count] && [bounded count] < G4_IPC_MAX_STATE_PLAYLISTS; i++) {
            NSString *t = G4TruncateString([_musicLocalPlaylists objectAtIndex:i],
                                           G4_IPC_MAX_PLAYLIST_TITLE_CHARS);
            NSString *low = [t lowercaseString];
            if ([t length] > 0 && ![seenLower containsObject:low]) {
                [seenLower addObject:low];
                [bounded addObject:t];
            }
        }

        [json appendString:@",\"playlists\":["];
        {
            NSUInteger emitted = 0;
            for (i = 0; i < [bounded count]; i++) {
                NSString *itemEsc = G4JSONEscapeString([bounded objectAtIndex:i]);
                NSString *piece = [NSString stringWithFormat:@"%@\"%@\"",
                    (emitted > 0 ? @"," : @""), itemEsc];
                if ([[json dataUsingEncoding:NSUTF8StringEncoding] length]
                    + [[piece dataUsingEncoding:NSUTF8StringEncoding] length] > 3200) {
                    break;
                }
                [json appendString:piece];
                emitted += 1;
            }
        }
        [json appendString:@"]"];
        if ([_musicSelectedPlaylist length] > 0) {
            [json appendFormat:@",\"selected_playlist\":\"%@\"",
                G4JSONEscapeString(G4TruncateString(_musicSelectedPlaylist, G4_IPC_MAX_PLAYLIST_TITLE_CHARS))];
        }
        if ([_musicLastPlaylist length] > 0) {
            [json appendFormat:@",\"last_playlist\":\"%@\"",
                G4JSONEscapeString(G4TruncateString(_musicLastPlaylist, G4_IPC_MAX_PLAYLIST_TITLE_CHARS))];
        }
    }
    [json appendString:@"}"];
    return json;
}

- (NSDictionary *)_resolvePlaylistAddCommand:(NSDictionary *)cmd errorNoteOut:(NSString **)outErrNote {
    NSString *reqTitle;
    NSString *resolvedTitle = nil;
    NSUInteger i;

    if (outErrNote != NULL) {
        *outErrNote = nil;
    }
    if (!_hasMusicLocalPlaylistsInfo) {
        return cmd;
    }

    reqTitle = [cmd objectForKey:@"title"];
    if (reqTitle != nil && [reqTitle length] > 0) {
        NSUInteger matchCount = 0;
        for (i = 0; i < [_musicLocalPlaylists count]; i++) {
            NSString *cand = [_musicLocalPlaylists objectAtIndex:i];
            if ([cand localizedCaseInsensitiveCompare:reqTitle] == NSOrderedSame) {
                resolvedTitle = cand;
                matchCount += 1;
            }
        }
        if (matchCount == 1 && resolvedTitle != nil) {
            NSMutableDictionary *outCmd = [NSMutableDictionary dictionaryWithDictionary:cmd];
            [outCmd setObject:resolvedTitle forKey:@"title"];
            return outCmd;
        }
        if (matchCount > 1) {
            if (outErrNote != NULL) {
                *outErrNote = [NSString stringWithFormat:
                    @"Multiple local playlists match \"%@\". Please be more specific.", reqTitle];
            }
            return nil;
        }
        if (outErrNote != NULL) {
            if ([_musicLocalPlaylists count] == 0) {
                *outErrNote = @"No local playlist exists yet. Ask to create a playlist first.";
            } else {
                *outErrNote = [NSString stringWithFormat:
                    @"No local playlist named \"%@\" was found on this iMac.", reqTitle];
            }
        }
        return nil;
    }

    /* Unnamed target: last built/changed by chat, else currently selected local
     * playlist, else the sole local playlist if exactly one exists. */
    if ([_musicLastPlaylist length] > 0) {
        for (i = 0; i < [_musicLocalPlaylists count]; i++) {
            NSString *cand = [_musicLocalPlaylists objectAtIndex:i];
            if ([cand localizedCaseInsensitiveCompare:_musicLastPlaylist] == NSOrderedSame) {
                resolvedTitle = cand;
                break;
            }
        }
    }
    if (resolvedTitle == nil && [_musicSelectedPlaylist length] > 0) {
        for (i = 0; i < [_musicLocalPlaylists count]; i++) {
            NSString *cand = [_musicLocalPlaylists objectAtIndex:i];
            if ([cand localizedCaseInsensitiveCompare:_musicSelectedPlaylist] == NSOrderedSame) {
                resolvedTitle = cand;
                break;
            }
        }
    }
    if (resolvedTitle == nil && [_musicLocalPlaylists count] == 1) {
        resolvedTitle = [_musicLocalPlaylists objectAtIndex:0];
    }
    if (resolvedTitle != nil) {
        NSMutableDictionary *outCmd = [NSMutableDictionary dictionaryWithDictionary:cmd];
        [outCmd setObject:resolvedTitle forKey:@"title"];
        return outCmd;
    }

    if (outErrNote != NULL) {
        if ([_musicLocalPlaylists count] == 0) {
            *outErrNote = @"No local playlist to add to. Ask to create a playlist first.";
        } else {
            *outErrNote = @"Not sure which local playlist to add to. Name the playlist or select one in G4 Music.";
        }
    }
    return nil;
}

- (void)_handleMusicStateNotification:(NSNotification *)note {
    if (note == nil) {
        return;
    }
    [self handleMusicStateInfo:[note userInfo]];
}

- (void)_handleVideoStateNotification:(NSNotification *)note {
    if (note == nil) {
        return;
    }
    [self handleVideoStateInfo:[note userInfo]];
}

- (void)handleMusicStateInfo:(NSDictionary *)info {
    BOOL ready = NO;
    id stObj;
    id titleObj;
    id artistObj;
    id localPlObj;
    id selPlObj;
    id lastPlObj;
    int vol = -1;

    if (info == nil || ![info isKindOfClass:[NSDictionary class]]) {
        return;
    }
    ready = [[info objectForKey:@"ready"] boolValue];
    _musicReady = ready;

    if (!ready) {
        [_musicState release];
        _musicState = [@"not_running" copy];
        [_musicTitle release];
        _musicTitle = [@"" copy];
        [_musicArtist release];
        _musicArtist = [@"" copy];
        _musicVolume = -1;
        [_musicLocalPlaylists removeAllObjects];
        [_musicSelectedPlaylist release];
        _musicSelectedPlaylist = [@"" copy];
        [_musicLastPlaylist release];
        _musicLastPlaylist = [@"" copy];
        _hasMusicLocalPlaylistsInfo = NO;
        return;
    }

    stObj = [info objectForKey:@"state"];
    if (stObj != nil && [stObj isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)stObj;
        if ([s isEqualToString:@"stopped"] || [s isEqualToString:@"loading"]
            || [s isEqualToString:@"playing"] || [s isEqualToString:@"paused"]) {
            [_musicState release];
            _musicState = [s copy];
        }
    }

    titleObj = [info objectForKey:@"title"];
    [_musicTitle release];
    _musicTitle = (titleObj != nil && [titleObj isKindOfClass:[NSString class]])
        ? [(NSString *)titleObj copy]
        : [@"" copy];

    artistObj = [info objectForKey:@"artist"];
    [_musicArtist release];
    _musicArtist = (artistObj != nil && [artistObj isKindOfClass:[NSString class]])
        ? [(NSString *)artistObj copy]
        : [@"" copy];

    if (G4IPCExtractVolume([info objectForKey:@"volume"], &vol)) {
        _musicVolume = vol;
    }

    localPlObj = [info objectForKey:@"local_playlists"];
    if (localPlObj != nil && [localPlObj isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)localPlObj;
        NSUInteger i;
        [_musicLocalPlaylists removeAllObjects];
        for (i = 0; i < [arr count] && [_musicLocalPlaylists count] < G4_IPC_MAX_LOCAL_PLAYLISTS_IPC; i++) {
            id entry = [arr objectAtIndex:i];
            if (entry != nil && [entry isKindOfClass:[NSString class]] && [(NSString *)entry length] > 0) {
                [_musicLocalPlaylists addObject:G4TruncateString((NSString *)entry, G4_IPC_MAX_PLAYLIST_TITLE_CHARS)];
            }
        }
        _hasMusicLocalPlaylistsInfo = YES;
    }

    selPlObj = [info objectForKey:@"selected_playlist"];
    if (selPlObj != nil && [selPlObj isKindOfClass:[NSString class]]) {
        [_musicSelectedPlaylist release];
        _musicSelectedPlaylist = [G4TruncateString((NSString *)selPlObj, G4_IPC_MAX_PLAYLIST_TITLE_CHARS) copy];
    } else if (localPlObj != nil) {
        [_musicSelectedPlaylist release];
        _musicSelectedPlaylist = [@"" copy];
    }

    lastPlObj = [info objectForKey:@"last_playlist"];
    if (lastPlObj != nil && [lastPlObj isKindOfClass:[NSString class]]) {
        [_musicLastPlaylist release];
        _musicLastPlaylist = [G4TruncateString((NSString *)lastPlObj, G4_IPC_MAX_PLAYLIST_TITLE_CHARS) copy];
    } else if (localPlObj != nil) {
        [_musicLastPlaylist release];
        _musicLastPlaylist = [@"" copy];
    }

    if (_pendingMusicCommand != nil) {
        NSDictionary *cmd = [_pendingMusicCommand autorelease];
        NSString *mid = [_pendingMusicMindID autorelease];
        NSString *note = nil;

        _pendingMusicCommand = nil;
        _pendingMusicMindID = nil;
        [self _cancelMusicLaunchTimer];

        if ([[cmd objectForKey:@"action"] isEqualToString:@"music_playlist_add"]) {
            NSString *errNote = nil;
            NSDictionary *resolved = [self _resolvePlaylistAddCommand:cmd errorNoteOut:&errNote];
            if (resolved == nil) {
                if (errNote != nil) {
                    [self _notifyNote:errNote forMindID:mid];
                }
                return;
            }
            cmd = resolved;
        }

        [self _postCommand:cmd isVideo:NO];
        note = [G4ChatActionController noteForDispatchedCommand:cmd];
        if (note != nil) {
            [self _notifyNote:note forMindID:mid];
        }
    }
}

- (void)handleVideoStateInfo:(NSDictionary *)info {
    BOOL ready = NO;

    if (info == nil || ![info isKindOfClass:[NSDictionary class]]) {
        return;
    }
    ready = [[info objectForKey:@"ready"] boolValue];
    _videoReady = ready;

    if (ready && _pendingVideoCommand != nil) {
        NSDictionary *cmd = [_pendingVideoCommand autorelease];
        NSString *mid = [_pendingVideoMindID autorelease];
        NSString *note;

        _pendingVideoCommand = nil;
        _pendingVideoMindID = nil;
        [self _cancelVideoLaunchTimer];

        [self _postCommand:cmd isVideo:YES];
        note = [G4ChatActionController noteForDispatchedCommand:cmd];
        if (note != nil) {
            [self _notifyNote:note forMindID:mid];
        }
    }
}

- (BOOL)dispatchServerAction:(NSDictionary *)rawAction
                   forMindID:(NSString *)mindID
              actionsAllowed:(BOOL)allowed
                     noteOut:(NSString **)outNote {
    NSDictionary *cmd;
    NSString *act;
    BOOL isVideo;
    BOOL targetReady;
    NSString *appName;

    if (outNote != NULL) {
        *outNote = nil;
    }

    if (!allowed) {
        if (outNote != NULL) {
            *outNote = @"Action ignored (music and video control is off for this Mind).";
        }
        return NO;
    }

    cmd = [G4ChatActionController validateServerAction:rawAction];
    if (cmd == nil) {
        if (outNote != NULL) {
            *outNote = @"Ignored invalid action.";
        }
        return NO;
    }

    act = [cmd objectForKey:@"action"];
    isVideo = [act isEqualToString:@"video_search"];
    appName = isVideo ? @"G4 Video" : @"G4 Music";
    {
        BOOL appRunning = [self _isAppRunningNamed:appName];
        targetReady = (isVideo ? _videoReady : _musicReady) && appRunning;

        if (targetReady) {
            if (!isVideo && [act isEqualToString:@"music_playlist_add"]) {
                NSString *errNote = nil;
                NSDictionary *resolved = [self _resolvePlaylistAddCommand:cmd errorNoteOut:&errNote];
                if (resolved == nil) {
                    if (outNote != NULL) {
                        *outNote = errNote;
                    }
                    return NO;
                }
                cmd = resolved;
            }
            [self _postCommand:cmd isVideo:isVideo];
            if (outNote != NULL) {
                *outNote = [G4ChatActionController noteForDispatchedCommand:cmd];
            }
            return YES;
        }

        /* Pause/resume/next with G4 Music closed should not start the app for nothing. */
        if (!isVideo && !appRunning
            && ([act isEqualToString:@"music_pause"]
                || [act isEqualToString:@"music_resume"]
                || [act isEqualToString:@"music_next"])) {
            if (outNote != NULL) {
                *outNote = @"G4 Music is not running.";
            }
            return NO;
        }

        /* Queue command and wait for ready notification. */
        if (isVideo) {
            [_pendingVideoCommand release];
            _pendingVideoCommand = [cmd copy];
            [_pendingVideoMindID release];
            _pendingVideoMindID = [mindID copy];
            [self _cancelVideoLaunchTimer];
            _videoLaunchTimer = [[NSTimer scheduledTimerWithTimeInterval:_launchTimeout
                                                                  target:self
                                                                selector:@selector(_videoLaunchTimedOut:)
                                                                userInfo:nil
                                                                 repeats:NO] retain];
        } else {
            [_pendingMusicCommand release];
            _pendingMusicCommand = [cmd copy];
            [_pendingMusicMindID release];
            _pendingMusicMindID = [mindID copy];
            [self _cancelMusicLaunchTimer];
            _musicLaunchTimer = [[NSTimer scheduledTimerWithTimeInterval:_launchTimeout
                                                                  target:self
                                                                selector:@selector(_musicLaunchTimedOut:)
                                                                userInfo:nil
                                                                 repeats:NO] retain];
        }

        /* Always ping first: if the app is already running and we missed its
         * ready broadcast, it answers immediately without a relaunch. */
        [self _sendPingIsVideo:isVideo];
        if (appRunning) {
            if (outNote != NULL) {
                *outNote = [NSString stringWithFormat:@"Connecting to %@...", appName];
            }
        } else {
            [self _launchAppNamed:appName];
            if (outNote != NULL) {
                *outNote = [NSString stringWithFormat:@"Starting %@...", appName];
            }
        }
        return YES;
    }
}

- (void)_sendPingIsVideo:(BOOL)isVideo {
    NSString *pingNote = isVideo ? G4_IPC_VIDEO_PING_NOTE : G4_IPC_MUSIC_PING_NOTE;
    NSString *appName = isVideo ? @"G4 Video" : @"G4 Music";

    if (_testingMode) {
        [_testPingedApps addObject:appName];
        return;
    }
    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:pingNote
                      object:nil
                    userInfo:nil
          deliverImmediately:YES];
}

- (void)_postCommand:(NSDictionary *)cmd isVideo:(BOOL)isVideo {
    NSString *noteName = isVideo ? G4_IPC_VIDEO_COMMAND_NOTE : G4_IPC_MUSIC_COMMAND_NOTE;

    G4LogWrite(@"chat action_dispatch target=%@ action=%@",
        (isVideo ? @"video" : @"music"),
        [cmd objectForKey:@"action"]);

    if (_testingMode) {
        [_testPostedCommands addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            noteName, @"name",
            cmd, @"command",
            nil]];
        return;
    }

    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:noteName
                      object:nil
                    userInfo:cmd
          deliverImmediately:YES];
}

- (void)_launchAppNamed:(NSString *)appName {
    G4LogWrite(@"chat action_launch app=%@", appName);
    if (_testingMode) {
        [_testLaunchedApps addObject:appName];
        return;
    }
    [[NSWorkspace sharedWorkspace] launchApplication:appName];
}

- (void)_cancelMusicLaunchTimer {
    if (_musicLaunchTimer != nil) {
        [_musicLaunchTimer invalidate];
        [_musicLaunchTimer release];
        _musicLaunchTimer = nil;
    }
}

- (void)_cancelVideoLaunchTimer {
    if (_videoLaunchTimer != nil) {
        [_videoLaunchTimer invalidate];
        [_videoLaunchTimer release];
        _videoLaunchTimer = nil;
    }
}

- (void)_musicLaunchTimedOut:(NSTimer *)timer {
    NSString *mid;

    (void)timer;
    [self _cancelMusicLaunchTimer];
    [_pendingMusicCommand release];
    _pendingMusicCommand = nil;
    mid = [_pendingMusicMindID autorelease];
    _pendingMusicMindID = nil;
    [self _notifyNote:@"Could not start G4 Music." forMindID:mid];
}

- (void)_videoLaunchTimedOut:(NSTimer *)timer {
    NSString *mid;

    (void)timer;
    [self _cancelVideoLaunchTimer];
    [_pendingVideoCommand release];
    _pendingVideoCommand = nil;
    mid = [_pendingVideoMindID autorelease];
    _pendingVideoMindID = nil;
    [self _notifyNote:@"Could not start G4 Video." forMindID:mid];
}

- (void)_notifyNote:(NSString *)note forMindID:(NSString *)mindID {
    if (note != nil && _delegate != nil
        && [_delegate respondsToSelector:@selector(actionController:didEmitNote:forMindID:)]) {
        [_delegate actionController:self didEmitNote:note forMindID:mindID];
    }
}

@end
