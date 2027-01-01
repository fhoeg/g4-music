/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "Compat.h"
#import "Api.h"
#import "Player.h"
#import "AppController.h"
#import <QTKit/QTKit.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static int gFailures = 0;

static void Check(BOOL cond, const char *desc) {
    if (cond) {
        printf("  PASS: %s\n", desc);
    } else {
        fprintf(stderr, "  FAIL: %s\n", desc);
        gFailures += 1;
    }
}

static void SpinRunLoop(NSTimeInterval seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0.0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}

static NSDictionary *HttpSyncPlist(NSString *urlStr, NSString *method) {
    NSMutableURLRequest *req = [NSMutableURLRequest
        requestWithURL:[NSURL URLWithString:urlStr]
           cachePolicy:NSURLRequestReloadIgnoringCacheData
       timeoutInterval:5.0];
    [req setHTTPMethod:method];
    NSURLResponse *resp = nil;
    NSError *err = nil;
    NSData *data = [NSURLConnection sendSynchronousRequest:req
                                         returningResponse:&resp
                                                     error:&err];
    if (data == nil) {
        return nil;
    }
    return [NSPropertyListSerialization propertyListFromData:data
                                            mutabilityOption:NSPropertyListImmutable
                                                      format:NULL
                                            errorDescription:NULL];
}

static void ServerReset(NSString *baseURL) {
    HttpSyncPlist([NSString stringWithFormat:@"%@/__test/reset", baseURL], @"POST");
}

static void ServerConfig(NSString *baseURL, NSString *query) {
    HttpSyncPlist([NSString stringWithFormat:@"%@/__test/config?%@", baseURL, query], @"POST");
}

static NSDictionary *ServerStats(NSString *baseURL) {
    return HttpSyncPlist([NSString stringWithFormat:@"%@/__test/stats", baseURL], @"GET");
}

static NSArray *RequestsWithPath(NSDictionary *stats, NSString *path) {
    NSArray *all = [stats objectForKey:@"requests"];
    NSMutableArray *out = [NSMutableArray array];
    NSUInteger i;
    for (i = 0; i < [all count]; i++) {
        NSDictionary *r = [all objectAtIndex:i];
        if ([[r objectForKey:@"path"] isEqualToString:path]) {
            [out addObject:r];
        }
    }
    return out;
}

static NSArray *PrepareRequestsFromStats(NSDictionary *stats) {
    return RequestsWithPath(stats, @"/api/prepare");
}

@interface ErrorCapture : NSObject {
    NSMutableArray *_messages;
    NSMutableArray *_errors;
    NSString *_liveStatus;
    G4ApiResult *_lastResult;
    BOOL _done;
}
- (void)reset;
- (NSArray *)messages;
- (NSArray *)errors;
- (NSString *)liveStatus;
- (G4ApiResult *)lastResult;
- (BOOL)done;
- (void)apiDone:(G4ApiResult *)res;
@end

@implementation ErrorCapture
- (id)init {
    self = [super init];
    if (self != nil) {
        _messages = [[NSMutableArray alloc] init];
        _errors = [[NSMutableArray alloc] init];
        _liveStatus = [@"" copy];
        _lastResult = nil;
        _done = NO;
    }
    return self;
}
- (void)dealloc {
    [_messages release];
    [_errors release];
    [_liveStatus release];
    [_lastResult release];
    [super dealloc];
}
- (void)reset {
    [_messages removeAllObjects];
    [_errors removeAllObjects];
    [_liveStatus release];
    _liveStatus = [@"" copy];
    [_lastResult release];
    _lastResult = nil;
    _done = NO;
}
- (NSArray *)messages { return _messages; }
- (NSArray *)errors { return _errors; }
- (NSString *)liveStatus { return _liveStatus; }
- (G4ApiResult *)lastResult { return _lastResult; }
- (BOOL)done { return _done; }
- (void)apiDone:(G4ApiResult *)res {
    [_lastResult release];
    _lastResult = [res retain];
    _done = YES;
}
- (void)playerDidUpdateState:(G4Player *)player { (void)player; }
- (void)playerDidUpdateProgress:(G4Player *)player { (void)player; }
- (void)player:(G4Player *)player didReportMessage:(NSString *)message isError:(BOOL)isError {
    (void)player;
    [_liveStatus release];
    _liveStatus = [(message != nil ? message : @"") copy];
    if (message != nil && [message length] > 0) {
        [_messages addObject:message];
        if (isError) {
            [_errors addObject:message];
        }
    }
}
@end

static BOOL WaitForPlayerState(G4Player *p, G4PlayerState target, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0.0) {
        if ([p state] == target) {
            return YES;
        }
        SpinRunLoop(0.02);
    }
    return ([p state] == target);
}

static BOOL WaitForCaptureDone(ErrorCapture *cap, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0.0) {
        if ([cap done]) {
            return YES;
        }
        SpinRunLoop(0.02);
    }
    return [cap done];
}

static BOOL WaitForTrackCount(AppController *ctrl, NSInteger expected, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0.0) {
        if ([ctrl listMode] == G4ListModeSongs && (NSInteger)[[ctrl tracks] count] == expected) {
            return YES;
        }
        SpinRunLoop(0.02);
    }
    return ([ctrl listMode] == G4ListModeSongs && (NSInteger)[[ctrl tracks] count] == expected);
}

static BOOL WaitForAlbumCount(AppController *ctrl, NSInteger expected, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0.0) {
        if ([ctrl showingAlbums] && (NSInteger)[[ctrl albums] count] == expected) {
            return YES;
        }
        SpinRunLoop(0.02);
    }
    return ([ctrl showingAlbums] && (NSInteger)[[ctrl albums] count] == expected);
}

static BOOL WaitForArtistCount(AppController *ctrl, NSInteger expected, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0.0) {
        if ([ctrl listMode] == G4ListModeArtists && (NSInteger)[[ctrl artists] count] == expected) {
            return YES;
        }
        SpinRunLoop(0.02);
    }
    return ([ctrl listMode] == G4ListModeArtists && (NSInteger)[[ctrl artists] count] == expected);
}

static BOOL WaitForArtistView(AppController *ctrl, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0.0) {
        if ([ctrl viewingArtist] && [ctrl listMode] == G4ListModeSongs) {
            return YES;
        }
        SpinRunLoop(0.02);
    }
    return ([ctrl viewingArtist] && [ctrl listMode] == G4ListModeSongs);
}

static BOOL WaitForCover(AppController *ctrl, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0.0) {
        if ([ctrl currentCoverImage] != nil) {
            return YES;
        }
        SpinRunLoop(0.02);
    }
    return ([ctrl currentCoverImage] != nil);
}

static BOOL SaveWindowPNG(NSWindow *win, NSString *pngPath) {
    NSView *view;
    NSRect bounds;
    NSBitmapImageRep *rep;
    NSData *png;

    view = [win contentView];
    if (view == nil) {
        return NO;
    }
    [win display];
    bounds = [view bounds];
    rep = [view bitmapImageRepForCachingDisplayInRect:bounds];
    if (rep == nil) {
        return NO;
    }
    [view cacheDisplayInRect:bounds toBitmapImageRep:rep];
    png = [rep representationUsingType:NSPNGFileType
                            properties:[NSDictionary dictionary]];
    if (png == nil || [png length] == 0) {
        return NO;
    }
    return [png writeToFile:pngPath atomically:YES];
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool;
    NSUserDefaults *defaults;
    NSString *baseURL;
    NSString *logPath;
    NSString *pngPath;
    NSString *closedURL;
    NSString *localPlPath;
    G4Api *api;
    G4Player *player;
    AppController *ctrl;
    ErrorCapture *cap;
    NSDictionary *stats;
    NSArray *prepReqs;

    (void)argc;
    (void)argv;
    pool = [[NSAutoreleasePool alloc] init];

    defaults = [NSUserDefaults standardUserDefaults];
    baseURL = [defaults stringForKey:@"BaseURL"];
    logPath = [defaults stringForKey:@"LogPath"];
    pngPath = [defaults stringForKey:@"WindowPNG"];
    closedURL = [defaults stringForKey:@"ClosedURL"];
    if (baseURL == nil || [baseURL length] == 0) {
        fprintf(stderr, "Usage: test_m1 -BaseURL http://127.0.0.1:<port> -LogPath <path> -WindowPNG <path> -ClosedURL <url>\n");
        return 2;
    }
    if (logPath == nil || [logPath length] == 0) {
        logPath = @"/tmp/g4music-m2-test.log";
    }
    if (pngPath == nil || [pngPath length] == 0) {
        pngPath = @"/tmp/g4music-m2-window.png";
    }
    if (closedURL == nil || [closedURL length] == 0) {
        closedURL = @"http://127.0.0.1:1";
    }

    G4LogInit(logPath, @"test", baseURL);
    [NSApplication sharedApplication];

    api = [[G4Api alloc] initWithBaseURL:baseURL];
    player = [[G4Player alloc] initWithApi:api];
    [player setPollInterval:0.08];
    [player setStallTimeout:0.35];
    localPlPath = [[logPath stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"test-local-playlists.plist"];
    [[NSFileManager defaultManager] removeFileAtPath:localPlPath handler:nil];
    ctrl = [[AppController alloc] initWithApi:api player:player localPlaylistsPath:localPlPath];
    [ctrl buildMenus];
    [ctrl buildUI];

    /* ------------------------------------------------------------------ */
    printf("[1] UI load, cover art, progress, and window PNG screenshot\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    FakeQTKitReset();
    [ctrl loadInitialPlaylists];
    Check(WaitForTrackCount(ctrl, 3, 5.0), "initial playlists and Liked Music tracks loaded");
    Check([[ctrl playlists] count] == 3, "3 playlists loaded with Liked Music first");
    Check([[ctrl playlists] count] > 0
        && [[[[ctrl playlists] objectAtIndex:0] objectForKey:@"id"] isEqualToString:@"LM"],
        "first playlist is LM");

    /* Select second playlist (PLdev001, 6 tracks including umlauts, HTML, missing fields, unplayable) */
    [[ctrl playlistTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:1]
                      byExtendingSelection:NO];
    Check(WaitForTrackCount(ctrl, 6, 5.0), "switching playlist loads 6 tracks");

    /* Play DEVtrack001 via controller's tracks so cover & progress populate in window PNG */
    [player playTracks:[ctrl tracks] startingAtIndex:0];
    Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "DEVtrack001 plays in UI");
    Check(WaitForCover(ctrl, 3.0), "cover art loaded asynchronously for playing track");
    Check([[ctrl progressSlider] isEnabled], "progress slider enabled while playing");
    Check(SaveWindowPNG([ctrl window], pngPath), "rendered M2 window to PNG");

    /* Missing artist, album, cover (DEVspecial1 at row 4) causes no crash */
    [player playTracks:[ctrl tracks] startingAtIndex:4];
    Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "track with missing artist/album plays");
    {
        NSDictionary *sp = [[ctrl tracks] objectAtIndex:4];
        NSString *spTitle = [sp objectForKey:@"title"];
        Check([spTitle rangeOfString:@"<b>Alert</b>"].location != NSNotFound,
            "<b> in track title preserved unchanged (N6)");
        Check([spTitle rangeOfString:[NSString stringWithUTF8String:"\xC3\xA4\xC3\xB6\xC3\xBC\xC3\x9F"]].location != NSNotFound,
            "umlauts in track title preserved unchanged (N6)");
    }
    [player stop];
    Check([ctrl currentCoverImage] == nil, "cover cleared on stop");

    /* ------------------------------------------------------------------ */
    printf("[2] N6 & M2: search (&, +, umlaut, spaces), Songs/Albums/Videos, open album & back\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    {
        NSString *trickyQuery = [NSString stringWithUTF8String:"Rock & Roll + \xC3\xBC test"];
        [ctrl performSearchQuery:trickyQuery kind:@"songs"];
        Check(WaitForTrackCount(ctrl, 3, 4.0), "songs search returned results");
        Check([ctrl hasSearchResults], "Search Results row added to left list");
        Check([[ctrl playlistTable] numberOfRows] == 4, "left list has Search Results + 3 playlists");
        Check([[(id)ctrl tableView:[ctrl playlistTable]
             objectValueForTableColumn:[[[ctrl playlistTable] tableColumns] objectAtIndex:0]
                                   row:0] isEqualToString:@"Search Results"],
            "Search Results is row 0 in left list");

        /* Check the server received the exact decoded query (via direct Api check) */
        cap = [[ErrorCapture alloc] init];
        [api searchWithQuery:trickyQuery kind:@"songs" target:cap action:@selector(apiDone:)];
        Check(WaitForCaptureDone(cap, 3.0), "direct special-char search completed");
        Check([[cap lastResult] ok]
            && [[[[cap lastResult] plist] objectForKey:@"query"] isEqualToString:trickyQuery],
            "search query with &, +, umlaut and spaces arrived unchanged (N6)");
        [cap release];

        /* Videos search */
        [ctrl performSearchQuery:@"Field" kind:@"videos"];
        Check(WaitForTrackCount(ctrl, 1, 4.0), "videos search returned matching track");

        /* Albums search -> double-click opens album -> back to Search Results */
        [ctrl performSearchQuery:@"Test Tapes" kind:@"albums"];
        Check(WaitForAlbumCount(ctrl, 1, 4.0), "albums search lists 1 album");
        Check([ctrl showingAlbums], "right pane switched to album mode");
        [ctrl openAlbumAtRow:0];
        Check(WaitForTrackCount(ctrl, 2, 4.0), "opening album loads its 2 tracks");
        Check(![ctrl showingAlbums], "right pane switched to track mode for opened album");

        /* Return to Search Results without hitting YouTube again */
        ServerReset(baseURL);
        [ctrl showSearchResults];
        Check([ctrl showingAlbums] && [[ctrl albums] count] == 1,
            "returning to Search Results restores cached album list");
        stats = ServerStats(baseURL);
        Check([RequestsWithPath(stats, @"/api/search") count] == 0,
            "returning to Search Results does not re-query YouTube");
    }

    /* ------------------------------------------------------------------ */
    printf("[3] M2: Previous (>3s restarts, <=3s goes to previous), Seeking, Volume persistence\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    FakeQTKitReset();
    {
        /* Volume persistence across player restart */
        [player setVolume:0.35f];
        G4Player *restarted = [[G4Player alloc] initWithApi:api];
        Check(fabs([restarted volume] - 0.35f) < 0.01f, "volume remembered after restart");
        [restarted release];

        /* Zero volume (mute) also remembered */
        [player setVolume:0.0f];
        restarted = [[G4Player alloc] initWithApi:api];
        Check(fabs([restarted volume] - 0.0f) < 0.01f, "mute (0.0) volume remembered after restart");
        [restarted release];
        [player setVolume:0.75f];

        NSMutableArray *q = [NSMutableArray array];
        [q addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"DEVtrack001", @"id", @"Track 1", @"title", [NSNumber numberWithBool:YES], @"playable",
            [NSNumber numberWithInt:657], @"duration", nil]];
        [q addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"DEVtrack002", @"id", @"Track 2", @"title", [NSNumber numberWithBool:YES], @"playable",
            [NSNumber numberWithInt:750], @"duration", nil]];

        [player playTracks:q startingAtIndex:1];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "started at track 2");
        Check(fabs([[player currentMovie] volume] - 0.75f) < 0.01f,
            "QTMovie initialized with remembered volume");

        /* Seeking */
        [player seekToSeconds:125.0];
        Check(fabs([player currentTimeSeconds] - 125.0) < 0.2, "seekToSeconds moved playhead to 125 s");

        /* Previous when > 3 s -> restarts current track at 0 */
        [player previousTrack];
        Check([[player currentTrackID] isEqualToString:@"DEVtrack002"]
            && [player currentTimeSeconds] < 0.5,
            "Previous after >3 s restarts current track at 0:00");

        /* Previous when <= 3 s -> goes to previous song (DEVtrack001) */
        [[player currentMovie] fakeSetCurrentSeconds:1.5];
        [player previousTrack];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "Previous within 3 s plays previous track");
        Check([[player currentTrackID] isEqualToString:@"DEVtrack001"],
            "Previous moved to DEVtrack001");
        [player stop];
    }

    /* ------------------------------------------------------------------ */
    printf("[4] N5: late playlist answer is discarded\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    ServerConfig(baseURL, @"delay_playlist=0.35&delay_playlist_id=PLdev001");
    /* Remember row 0 is Search Results, row 1 is LM, row 2 is PLdev001 */
    [[ctrl playlistTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:2]
                      byExtendingSelection:NO];
    SpinRunLoop(0.03);
    [[ctrl playlistTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:1]
                      byExtendingSelection:NO];
    Check(WaitForTrackCount(ctrl, 3, 2.0), "fast LM loaded first (3 tracks)");
    SpinRunLoop(0.50);
    Check([[ctrl tracks] count] == 3, "late PLdev001 answer was discarded (still 3 tracks)");

    /* ------------------------------------------------------------------ */
    printf("[5] N2 + Finding 4: queue, prefetch, skip unplayable, autorelease movie in didEnd\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    FakeQTKitReset();
    cap = [[ErrorCapture alloc] init];
    [player setDelegate:cap];

    {
        NSMutableArray *q = [NSMutableArray array];
        [q addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"DEVtrack001", @"id", @"Track 1", @"title", [NSNumber numberWithBool:YES], @"playable",
            [NSNumber numberWithInt:657], @"duration", nil]];
        [q addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"DEVunavail1", @"id", @"Unplayable", @"title", [NSNumber numberWithBool:NO], @"playable",
            [NSNumber numberWithInt:180], @"duration", nil]];
        [q addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"DEVtrack002", @"id", @"Track 2", @"title", [NSNumber numberWithBool:YES], @"playable",
            [NSNumber numberWithInt:750], @"duration", nil]];
        [q addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"DEV140track", @"id", @"Track 140", @"title", [NSNumber numberWithBool:YES], @"playable",
            [NSNumber numberWithInt:215], @"duration", nil]];

        [player playTracks:q startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "double-click reaches Playing");
        Check([[player currentTrackID] isEqualToString:@"DEVtrack001"], "playing DEVtrack001");

        stats = ServerStats(baseURL);
        prepReqs = PrepareRequestsFromStats(stats);
        NSUInteger countAtReady = [prepReqs count];
        SpinRunLoop(0.35);
        stats = ServerStats(baseURL);
        prepReqs = PrepareRequestsFromStats(stats);
        Check([prepReqs count] == countAtReady, "no prepare sent after ready");

        NSString *firstBody = [[prepReqs objectAtIndex:0] objectForKey:@"body"];
        Check([firstBody rangeOfString:@"retry=1"].location != NSNotFound,
            "double-click sent retry=1");
        Check([firstBody rangeOfString:@"DEVunavail1"].location == NSNotFound,
            "unplayable track excluded from next=");
        Check([firstBody rangeOfString:@"next=DEVtrack002,DEV140track"].location != NSNotFound,
            "playable next tracks included for prefetch");

        BOOL pollHadRetry = NO;
        NSUInteger k;
        for (k = 1; k < [prepReqs count]; k++) {
            NSString *b = [[prepReqs objectAtIndex:k] objectForKey:@"body"];
            if ([b rangeOfString:@"retry=1"].location != NSNotFound) {
                pollHadRetry = YES;
            }
        }
        Check(!pollHadRetry, "polling prepare never sends retry=1");

        /* Normal song end inside a local autorelease pool -> Finding 4: must NOT dealloc during didEnd */
        ServerReset(baseURL);
        {
            NSAutoreleasePool *inner = [[NSAutoreleasePool alloc] init];
            [[player currentMovie] fakeSetCurrentSeconds:657.0];
            [[player currentMovie] fakeTriggerDidEnd];
            Check(!FakeQTKitDeallocatedDuringDidEnd(),
                "Finding 4: QTMovie autoreleased (not synchronously deallocated) inside didEnd");
            [inner release];
        }
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0),
            "auto-advance reaches Playing");
        Check([[player currentTrackID] isEqualToString:@"DEVtrack002"],
            "auto-advance skipped DEVunavail1 to DEVtrack002");

        stats = ServerStats(baseURL);
        prepReqs = PrepareRequestsFromStats(stats);
        Check([prepReqs count] >= 1, "auto-advance called prepare");
        if ([prepReqs count] >= 1) {
            NSString *advBody = [[prepReqs objectAtIndex:0] objectForKey:@"body"];
            Check([advBody rangeOfString:@"retry=1"].location == NSNotFound,
                "auto-advance does not send retry=1");
        }

        [player nextTrack];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "DEV140track plays");
        Check([player is128Kbps], "itag 140 detected as 128 kbps");
        Check([[player statusSummary] rangeOfString:@"128 kbps"].location != NSNotFound,
            "statusSummary displays 128 kbps for itag 140");
    }

    /* ------------------------------------------------------------------ */
    printf("[6] N2: 10 quick skips never overlap prepare and end on right song\n");
    /* ------------------------------------------------------------------ */
    [player stop];
    ServerReset(baseURL);
    ServerConfig(baseURL, @"delay_prepare=0.15");
    {
        NSMutableArray *longQ = [NSMutableArray array];
        int i;
        for (i = 1; i <= 12; i++) {
            NSString *tid = [NSString stringWithFormat:@"DEVlong%04d", i];
            [longQ addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                tid, @"id", tid, @"title", [NSNumber numberWithBool:YES], @"playable",
                [NSNumber numberWithInt:180], @"duration", nil]];
        }
        [player playTracks:longQ startingAtIndex:0];
        for (i = 0; i < 10; i++) {
            [player nextTrack];
        }
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 5.0),
            "after 10 quick skips, playback starts");
        Check([[player currentTrackID] isEqualToString:@"DEVlong0011"],
            "10 quick skips land on 11th song (DEVlong0011)");

        stats = ServerStats(baseURL);
        int maxConc = [[stats objectForKey:@"max_concurrent_prepare"] intValue];
        Check(maxConc == 1, "max_concurrent_prepare == 1 (never two prepare at once)");
        prepReqs = PrepareRequestsFromStats(stats);
        Check([prepReqs count] <= 6, "intermediate skips were coalesced");
    }
    [player stop];

    /* ------------------------------------------------------------------ */
    printf("[7] N5 + Finding 3: pause while loading (ready AND not_available) starts nothing\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    FakeQTKitReset();
    ServerConfig(baseURL, @"delay_prepare=0.18");
    {
        NSArray *q = [NSArray arrayWithObject:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"DEVtrack001", @"id", @"Cached Track", @"title",
                [NSNumber numberWithBool:YES], @"playable",
                [NSNumber numberWithInt:657], @"duration", nil]];
        [player playTracks:q startingAtIndex:0];
        Check([player state] == G4PlayerStateLoading, "initially Loading");
        [player togglePlayPause];
        Check([player state] == G4PlayerStatePaused, "paused while loading");
        SpinRunLoop(0.35);
        Check([player state] == G4PlayerStatePaused, "stays Paused when ready arrives");
        Check([player currentMovie] == nil && FakeQTKitPlayCount() == 0,
            "pause while loading starts nothing");

        stats = ServerStats(baseURL);
        NSUInteger prePlayPrepares = [PrepareRequestsFromStats(stats) count];
        [player togglePlayPause];
        Check([player state] == G4PlayerStatePlaying && FakeQTKitPlayCount() == 1,
            "pressing Play starts ready movie immediately");
        SpinRunLoop(0.15);
        stats = ServerStats(baseURL);
        Check([PrepareRequestsFromStats(stats) count] == prePlayPrepares,
            "resuming ready track does not send another prepare");
    }
    [player stop];

    /* Finding 3 regression: pause while in-flight prepare returns not_available */
    ServerReset(baseURL);
    FakeQTKitReset();
    ServerConfig(baseURL, @"delay_prepare=0.15");
    {
        NSArray *q = [NSArray arrayWithObjects:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"ERRnotavail", @"id", @"Gone", @"title",
                [NSNumber numberWithBool:YES], @"playable", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"DEVtrack001", @"id", @"Good Next", @"title",
                [NSNumber numberWithBool:YES], @"playable", nil],
            nil];
        [player playTracks:q startingAtIndex:0];
        [player togglePlayPause];
        Check([player state] == G4PlayerStatePaused, "Finding 3: paused while ERRnotavail loading");
        SpinRunLoop(0.45);
        Check([player state] == G4PlayerStatePaused
            && [player currentMovie] == nil
            && FakeQTKitPlayCount() == 0,
            "Finding 3: not_available while paused does NOT start playback of next track");
        Check([[player currentTrackID] isEqualToString:@"DEVtrack001"],
            "Finding 3: queue advanced to DEVtrack001 while staying paused");
    }
    [player stop];

    /* ------------------------------------------------------------------ */
    printf("[8] N5 + Finding 5: early end, deferred load-state seek, and stall resume\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    FakeQTKitReset();
    {
        NSArray *q = [NSArray arrayWithObject:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"DEVtrack001", @"id", @"Track 1", @"title",
                [NSNumber numberWithBool:YES], @"playable",
                [NSNumber numberWithInt:657], @"duration", nil]];
        [player playTracks:q startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "playing before early end");

        [cap reset];
        FakeQTKitReset();
        [[player currentMovie] fakeSetDurationSeconds:657.0];
        [[player currentMovie] fakeSetCurrentSeconds:42.0];
        [[player currentMovie] fakeTriggerDidEnd];
        Check([player state] == G4PlayerStatePaused && [player isInterrupted],
            "early end stops playback and sets interrupted");
        Check([[cap errors] count] >= 1
            && [[[cap errors] lastObject] rangeOfString:@"0:42"].location != NSNotFound,
            "early end reports timestamp 0:42");
        Check([[player currentTrackID] isEqualToString:@"DEVtrack001"],
            "early end does not skip to next song");

        /* Finding 5: simulate async QuickTime 7 load state (Loading -> Playable) on resume */
        FakeQTKitSetInitialLoadState(QTMovieLoadStateLoading);
        [player togglePlayPause];
        Check([player state] == G4PlayerStateLoading,
            "Finding 5: resume waits while QTMovieLoadState < Playable");
        Check([FakeQTKitSeekHistory() count] == 0 && FakeQTKitPlayCount() == 0,
            "Finding 5: no premature seek/play before QTMovieLoadStatePlayable");
        [FakeQTKitLastMovie() fakeSetLoadState:QTMovieLoadStatePlayable];
        Check([player state] == G4PlayerStatePlaying && ![player isInterrupted],
            "Finding 5: Play resumes once QTMovieLoadStatePlayable arrives");
        Check([FakeQTKitSeekHistory() count] >= 1
            && fabs([[FakeQTKitSeekHistory() lastObject] doubleValue] - 42.0) < 0.2,
            "Finding 5: seek applied to 42.0 s after load state became playable");

        /* Stall detection */
        [cap reset];
        FakeQTKitReset();
        [[player currentMovie] fakeSetCurrentSeconds:15.0];
        SpinRunLoop(1.2);
        Check([player state] == G4PlayerStatePaused && [player isInterrupted],
            "stall detected and playback paused");
        Check([[cap errors] count] >= 1
            && [[[cap errors] lastObject] rangeOfString:@"stalled"].location != NSNotFound,
            "stall message shown");
        [player togglePlayPause];
        Check([player state] == G4PlayerStatePlaying, "Play after stall resumes");
        Check([FakeQTKitSeekHistory() count] >= 1
            && fabs([[FakeQTKitSeekHistory() lastObject] doubleValue] - 15.0) < 0.2,
            "Play after stall seeks to 15.0 s");
    }
    [player stop];

    /* ------------------------------------------------------------------ */
    printf("[9] N3 + Finding 2: error codes, visible skip message, 401, 503, stopped server, 3-skip cap\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    {
        /* Finding 2 regression: skipping ERRnotavail keeps live status message visible! */
        NSArray *skipQ = [NSArray arrayWithObjects:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"ERRnotavail", @"id", @"Gone", @"title",
                [NSNumber numberWithBool:YES], @"playable", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"DEVtrack001", @"id", @"Next Good", @"title",
                [NSNumber numberWithBool:YES], @"playable", nil],
            nil];
        [cap reset];
        [player playTracks:skipQ startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0),
            "Finding 2: skipped ERRnotavail and played DEVtrack001");
        Check([[cap liveStatus] rangeOfString:@"not available"].location != NSNotFound,
            "Finding 2: 'not available' skip message stays visible in live status (not cleared)");
        [player stop];

        NSArray *trigIDs = [NSArray arrayWithObjects:
            @"ERRloginreq", @"ERRnotavail", @"ERRpaused00", @"ERRoffline0",
            @"ERRytchange", @"ERRdiskfull", @"ERRinternal", nil];
        NSUInteger i;
        for (i = 0; i < [trigIDs count]; i++) {
            NSString *eid = [trigIDs objectAtIndex:i];
            NSArray *q = [NSArray arrayWithObject:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    eid, @"id", @"Err", @"title",
                    [NSNumber numberWithBool:YES], @"playable", nil]];
            [cap reset];
            [player playTracks:q startingAtIndex:0];
            Check(WaitForPlayerState(player, G4PlayerStateStopped, 3.0),
                [[NSString stringWithFormat:@"trigger %@ stops cleanly", eid] UTF8String]);
            Check([[cap errors] count] >= 1 && [[[cap errors] lastObject] length] > 10,
                [[NSString stringWithFormat:@"trigger %@ shows clear message", eid] UTF8String]);
        }

        [cap reset];
        [api fetchPlaylistWithID:@"bad id!" refresh:NO target:cap action:@selector(apiDone:)];
        Check(WaitForCaptureDone(cap, 3.0), "bad_request completed");
        Check(![[cap lastResult] ok] && [[[cap lastResult] errorCode] isEqualToString:@"bad_request"]
            && [[[cap lastResult] errorMessage] length] > 5,
            "bad_request returns error code and message");

        ServerConfig(baseURL, @"mode=signed_out");
        [ctrl reloadLibrary:nil];
        SpinRunLoop(0.4);
        Check([[ctrl statusMessage] rangeOfString:@"Playlists need a login"].location != NSNotFound,
            "signed-out mode shows friendly playlists-need-login text");
        ServerReset(baseURL);
        [ctrl reloadLibrary:nil];
        SpinRunLoop(0.4);

        ServerConfig(baseURL, @"mode=http_401_empty");
        [cap reset];
        [api fetchPlaylistsRefresh:NO target:cap action:@selector(apiDone:)];
        Check(WaitForCaptureDone(cap, 3.0), "401 empty body completed");
        Check(![[cap lastResult] ok]
            && [[[cap lastResult] errorCode] isEqualToString:@"login_required"]
            && [[[cap lastResult] errorMessage] rangeOfString:@"./setup.sh login"].location != NSNotFound,
            "401 (-1012) shows sign-in-again message");

        ServerConfig(baseURL, @"mode=plain_503");
        [cap reset];
        [api fetchPlaylistsRefresh:NO target:cap action:@selector(apiDone:)];
        Check(WaitForCaptureDone(cap, 3.0), "plain-text 503 completed");
        Check(![[cap lastResult] ok]
            && [[[cap lastResult] errorMessage] rangeOfString:@"503"].location != NSNotFound,
            "plain-text 503 shows clear message");

        ServerReset(baseURL);
        {
            G4Api *deadApi = [[[G4Api alloc] initWithBaseURL:closedURL] autorelease];
            [deadApi setListTimeout:3.0];
            [cap reset];
            [deadApi fetchPlaylistsRefresh:NO target:cap action:@selector(apiDone:)];
            Check(WaitForCaptureDone(cap, 5.0), "stopped server request completed");
            Check(![[cap lastResult] ok]
                && [[[cap lastResult] errorMessage] isEqualToString:[G4Api unreachableMessage]],
                "stopped server shows clear unreachable message");
        }

        ServerReset(baseURL);
        {
            NSMutableArray *unavailQ = [NSMutableArray array];
            int u;
            for (u = 0; u < 4; u++) {
                [unavailQ addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"ERRnotavail", @"id", @"Gone", @"title",
                    [NSNumber numberWithBool:YES], @"playable", nil]];
            }
            [cap reset];
            [player playTracks:unavailQ startingAtIndex:0];
            Check(WaitForPlayerState(player, G4PlayerStateStopped, 4.0),
                "consecutive unavailable songs stop playback");
            stats = ServerStats(baseURL);
            prepReqs = PrepareRequestsFromStats(stats);
            Check([prepReqs count] == 3,
                "stopped after exactly 3 unavailable songs in a row (not 4)");
        }
    }

    /* ------------------------------------------------------------------ */
    printf("[10] Cover crop/cache, preview window, column sort, UI behaviour\n");
    /* ------------------------------------------------------------------ */
    {
        /* 16:9 image (red pillarbars left/right, green 90x90 centre square) -> 64x64 pure green */
        NSImage *wide = [[[NSImage alloc] initWithSize:NSMakeSize(160.0, 90.0)] autorelease];
        [wide lockFocus];
        [[NSColor colorWithCalibratedRed:1.0 green:0.0 blue:0.0 alpha:1.0] set];
        NSRectFill(NSMakeRect(0.0, 0.0, 160.0, 90.0));
        [[NSColor colorWithCalibratedRed:0.0 green:1.0 blue:0.0 alpha:1.0] set];
        NSRectFill(NSMakeRect(35.0, 0.0, 90.0, 90.0));
        [wide unlockFocus];

        NSImage *cropped = G4MakeSquareCroppedImage(wide, 64.0);
        Check(cropped != nil && fabs([cropped size].width - 64.0) < 0.1
            && fabs([cropped size].height - 64.0) < 0.1,
            "cover: G4MakeSquareCroppedImage produces exact 64x64 square");

        NSBitmapImageRep *crep = [NSBitmapImageRep imageRepWithData:[cropped TIFFRepresentation]];
        NSColor *corner = [[crep colorAtX:2 y:([crep pixelsHigh] / 2)]
            colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        NSColor *mid = [[crep colorAtX:([crep pixelsWide] / 2) y:([crep pixelsHigh] / 2)]
            colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        Check(corner != nil && [corner greenComponent] > 0.8 && [corner greenComponent] > ([corner redComponent] * 1.8),
            "cover: 16:9 red pillarbars cropped away (edge pixel is green)");
        Check(mid != nil && [mid greenComponent] > 0.8 && [mid greenComponent] > ([mid redComponent] * 1.8),
            "cover: centre pixel preserved");

        /* Cover box in top bar is square 64x64 */
        NSRect cf = [[ctrl coverView] frame];
        Check(fabs(NSWidth(cf) - NSHeight(cf)) < 0.1 && NSWidth(cf) >= 60.0,
            "cover: top bar cover box is square (>= 60x60)");
    }

    /* Clicking cover opens one reused square preview window following current song */
    ServerReset(baseURL);
    FakeQTKitReset();
    [player setDelegate:ctrl];
    {
        [[ctrl playlistTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:1]
                          byExtendingSelection:NO];
        Check(WaitForTrackCount(ctrl, 3, 4.0), "preview: loaded LM for cover preview test");
        [player playTracks:[ctrl tracks] startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "preview: track 0 playing");
        Check(WaitForCover(ctrl, 3.0), "preview: track 0 cover loaded");

        [ctrl coverClicked:[ctrl coverView]];
        NSWindow *cw1 = [ctrl coverWindow];
        Check(cw1 != nil && [cw1 isVisible], "preview: cover preview window opens on click");
        NSRect cwb = [[cw1 contentView] bounds];
        Check(fabs(NSWidth(cwb) - NSHeight(cwb)) < 0.5 && NSWidth(cwb) <= 600.5,
            "preview: preview window is square and <= 600x600");
        NSScreen *scr = [NSScreen mainScreen];
        if (scr != nil) {
            NSRect vf = [scr visibleFrame];
            Check(NSWidth([cw1 frame]) <= NSWidth(vf) + 1.0
                && NSHeight([cw1 frame]) <= NSHeight(vf) + 1.0,
                "preview: preview window never exceeds screen visible frame");
        }
        Check([[ctrl coverPreviewView] cachedImage] != nil,
            "preview: preview caches scaled square image");

        /* Next song updates the SAME window (reused, follows current song) */
        [player nextTrack];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "preview: track 1 playing");
        SpinRunLoop(0.2);
        [ctrl coverClicked:[ctrl coverView]];
        Check([ctrl coverWindow] == cw1, "preview: single preview window reused");
        Check([[cw1 title] rangeOfString:@"Echo Drift"].location != NSNotFound,
            "preview window title follows current song");

        /* Closes via performClose: (same action as Cmd-W and close button) */
        [cw1 performClose:nil];
        Check(![cw1 isVisible], "preview: preview window closes with Cmd-W / performClose:");

        /* 0.3.1 #1: G4CoverView refuses brushed-metal window drag */
        Check(![[ctrl coverView] mouseDownCanMoveWindow],
            "0.3.1 #1: G4CoverView mouseDownCanMoveWindow returns NO");

        /* 0.3.1 #4: closing preview releases its large images and does not rebuild while closed */
        Check([[ctrl coverPreviewView] sourceImage] == nil
            && [[ctrl coverPreviewView] cachedImage] == nil,
            "0.3.1 #4: closing preview releases source and cached large images");
        [player nextTrack];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "0.3.1 #4: track 2 playing");
        SpinRunLoop(0.15);
        Check([[ctrl coverPreviewView] sourceImage] == nil
            && [[ctrl coverPreviewView] cachedImage] == nil,
            "0.3.1 #4: closed preview does not redraw or cache while closed");
        [ctrl coverClicked:[ctrl coverView]];
        Check([cw1 isVisible] && [[ctrl coverPreviewView] cachedImage] != nil,
            "0.3.1 #4: reopening preview populates cached image");

        /* 0.3.1 #5: Dock click reopens main window even when preview window is visible */
        [[ctrl window] orderOut:nil];
        Check(![[ctrl window] isVisible] && [cw1 isVisible],
            "0.3.1 #5: main window hidden while preview window is visible");
        [(id)ctrl applicationShouldHandleReopen:NSApp hasVisibleWindows:YES];
        Check([[ctrl window] isVisible],
            "0.3.1 #5: Dock reopen restores main window even when hasVisibleWindows is YES");
        [cw1 performClose:nil];
        [player stop];
    }

    /* A3: Column sorting (tracks + albums, numeric Time/Year, case-insensitive, missing last, queue isolation) */
    ServerReset(baseURL);
    FakeQTKitReset();
    {
        /* Load PLdev001 (row 2 since row 0 is Search Results, row 1 is LM, row 2 is PLdev001) */
        [[ctrl playlistTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:2]
                          byExtendingSelection:NO];
        Check(WaitForTrackCount(ctrl, 6, 4.0), "A3: loaded 6 tracks in PLdev001");
        Check([ctrl sortColumnID] == nil, "A3: newly loaded list starts unsorted (server order)");

        /* Start playing row 0 (DEVtrack001, duration 657) before sorting */
        [player playTracks:[ctrl tracks] startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "A3: playing DEVtrack001");

        /* 0.3.1 #2: select DEVtrack003 (row 2) before sorting and verify selection follows it */
        id chosenTrack = [[ctrl tracks] objectAtIndex:2];
        [[ctrl trackTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:2]
                       byExtendingSelection:NO];

        /* Sort by Time (duration) ascending: missing (DEVspecial1) MUST be last */
        [ctrl sortByColumnIdentifier:@"duration"];
        Check([[ctrl sortColumnID] isEqualToString:@"duration"] && [ctrl sortAscending],
            "A3: sorted by duration ascending");
        {
            NSInteger newSel = [[ctrl trackTable] selectedRow];
            Check(newSel >= 0 && [[ctrl tracks] objectAtIndex:(NSUInteger)newSel] == chosenTrack,
                "0.3.1 #2: selection follows same song by identity across sort");
        }
        NSArray *ascTracks = [ctrl tracks];
        Check([[[ascTracks objectAtIndex:0] objectForKey:@"duration"] intValue] == 180,
            "A3: shortest duration (180) first ascending");
        Check([[[ascTracks objectAtIndex:5] objectForKey:@"id"] isEqualToString:@"DEVspecial1"],
            "A3: missing duration sorted LAST ascending");
        Check([[ctrl trackTable] indicatorImageInTableColumn:
            [[ctrl trackTable] tableColumnWithIdentifier:@"duration"]] != nil,
            "A3: header sort indicator set on sorted column");

        /* Click Time again -> descending: longest (750) first, missing STILL last */
        [ctrl sortByColumnIdentifier:@"duration"];
        Check(![ctrl sortAscending], "A3: toggled to descending");
        NSArray *descTracks = [ctrl tracks];
        Check([[[descTracks objectAtIndex:0] objectForKey:@"duration"] intValue] == 750,
            "A3: longest duration (750) first descending");
        Check([[[descTracks objectAtIndex:5] objectForKey:@"id"] isEqualToString:@"DEVspecial1"],
            "A3: missing duration STILL sorted LAST descending");

        /* Playing marker stays on DEVtrack001 even after sorting moved it */
        NSTableColumn *markCol = [[ctrl trackTable] tableColumnWithIdentifier:@"mark"];
        NSInteger foundPlayRow = -1;
        NSUInteger ti;
        for (ti = 0; ti < [descTracks count]; ti++) {
            NSString *m = [(id)ctrl tableView:[ctrl trackTable]
                    objectValueForTableColumn:markCol
                                          row:(NSInteger)ti];
            if ([m isEqualToString:[NSString stringWithUTF8String:"\xE2\x96\xB6"]]) {
                foundPlayRow = (NSInteger)ti;
            }
        }
        Check(foundPlayRow >= 0
            && [[[descTracks objectAtIndex:(NSUInteger)foundPlayRow] objectForKey:@"id"]
                isEqualToString:@"DEVtrack001"],
            "A3: playing marker follows DEVtrack001 after sorting");

        /* Sorting did NOT change active playing queue (next track is still DEVtrack002 from original order) */
        [player nextTrack];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0)
            && [[player currentTrackID] isEqualToString:@"DEVtrack002"],
            "A3: sorting view did not alter active playback queue");

        /* Sort by Artist ascending: case-insensitive, missing (DEVspecial1) last */
        [ctrl sortByColumnIdentifier:@"artist"];
        Check([[[[ctrl tracks] objectAtIndex:0] objectForKey:@"artist"] isEqualToString:@"Demo Artist"],
            "A3: artist sorted case-insensitively ascending");
        Check([[[[ctrl tracks] objectAtIndex:5] objectForKey:@"id"] isEqualToString:@"DEVspecial1"],
            "A3: missing artist sorted LAST");

        /* Clicking non-sortable 'mark' column does nothing */
        [ctrl sortByColumnIdentifier:@"mark"];
        Check([[ctrl sortColumnID] isEqualToString:@"artist"],
            "A3: mark column ignores sort clicks");

        /* Double-click after sorting queues in the shown order (row 0 = DEV140track, row 1 = DEVtrack003) */
        [player playTracks:[ctrl tracks] startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0)
            && [[player currentTrackID] isEqualToString:@"DEV140track"],
            "A3: later double-click starts from sorted order");
        [player nextTrack];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0)
            && [[player currentTrackID] isEqualToString:@"DEVtrack003"],
            "A3: next track follows newly sorted queue order");
        [player stop];

        /* Album sort including Year */
        [ctrl performSearchQuery:@"Test Tapes" kind:@"albums"];
        Check(WaitForAlbumCount(ctrl, 1, 4.0), "A3: album search loaded");
        [ctrl sortByColumnIdentifier:@"album"];
        Check([[ctrl sortColumnID] isEqualToString:@"album"] && [ctrl sortAscending],
            "A3: album Year column sorts without error");
        [ctrl sortByColumnIdentifier:@"duration"];
        Check([[ctrl sortColumnID] isEqualToString:@"album"],
            "A3: empty Time column ignored in album mode");
    }

    /* B1 (Finding 1): progress timer does NOT overwrite slider during user drag */
    ServerReset(baseURL);
    FakeQTKitReset();
    {
        [player playTracks:[NSArray arrayWithObject:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"DEVtrack001", @"id", @"Track 1", @"title",
                [NSNumber numberWithBool:YES], @"playable",
                [NSNumber numberWithInt:657], @"duration", nil]]
           startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "B1: playing for drag test");
        [[ctrl progressSlider] setTrackingForTest:YES];
        [[ctrl progressSlider] setDoubleValue:300.0];
        [[player currentMovie] fakeSetCurrentSeconds:12.0];
        /* Trigger watchdog progress update while tracking is YES */
        [ctrl playerDidUpdateProgress:player];
        Check(fabs([[ctrl progressSlider] doubleValue] - 300.0) < 0.1,
            "B1 (Finding 1): progress update does NOT jump slider while user drags");
        [[ctrl progressSlider] setTrackingForTest:NO];
        [ctrl playerDidUpdateProgress:player];
        Check(fabs([[ctrl progressSlider] doubleValue] - 12.0) < 0.5,
            "B1 (Finding 1): progress update resumes after drag ends");

        /* 0.3.1 #3: seeking while paused updates elapsed/remaining even while tracking is still YES on release */
        [player togglePlayPause];
        Check([player state] == G4PlayerStatePaused, "0.3.1 #3: paused for seek label test");
        [[ctrl progressSlider] setTrackingForTest:YES];
        [[ctrl progressSlider] setDoubleValue:125.0];
        [ctrl progressSliderChanged:[ctrl progressSlider]];
        [[ctrl progressSlider] setTrackingForTest:NO];
        Check([[ctrl elapsedText] isEqualToString:@"2:05"]
            && [[ctrl remainingText] isEqualToString:@"-8:52"],
            "0.3.1 #3: seeking while paused updates elapsed (2:05) and remaining (-8:52)");

        /* 0.3.1 #3: seeking while interrupted also updates elapsed/remaining */
        [player togglePlayPause];
        [[player currentMovie] fakeSetDurationSeconds:657.0];
        [[player currentMovie] fakeSetCurrentSeconds:30.0];
        [[player currentMovie] fakeTriggerDidEnd];
        Check([player isInterrupted], "0.3.1 #3: interrupted for seek label test");
        [[ctrl progressSlider] setTrackingForTest:YES];
        [[ctrl progressSlider] setDoubleValue:90.0];
        [ctrl progressSliderChanged:[ctrl progressSlider]];
        [[ctrl progressSlider] setTrackingForTest:NO];
        Check([[ctrl elapsedText] isEqualToString:@"1:30"]
            && [[ctrl remainingText] isEqualToString:@"-9:27"],
            "0.3.1 #3: seeking while interrupted updates elapsed (1:30) and remaining (-9:27)");
        [player stop];
    }

    /* B2 (Finding 2): left pane stays >= 212 px at minimum window width (640x400) */
    {
        NSWindow *w = [ctrl window];
        [w setContentSize:NSMakeSize(640.0, 400.0)];
        CGFloat lw = NSWidth([[ctrl leftPane] frame]);
        NSRect segFrame = [[ctrl searchKindControl] frame];
        Check(lw >= 211.5, "B2 (Finding 2): left pane stays >= 212 px at min window width");
        Check(NSMaxX(segFrame) <= lw + 0.5,
            "B2 (Finding 2): Songs|Albums|Artists control not clipped at min window width");
        Check([[[ctrl searchKindControl] labelForSegment:0] isEqualToString:@"Songs"]
            && [[[ctrl searchKindControl] labelForSegment:1] isEqualToString:@"Albums"]
            && [[[ctrl searchKindControl] labelForSegment:2] isEqualToString:@"Artists"],
            "C2: search segments are Songs | Albums | Artists");
    }

    /* ------------------------------------------------------------------ */
    printf("[10c] Part C: Artists search, artist view, Top Songs | Albums, Back chain, sorting\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    FakeQTKitReset();
    [player setDelegate:ctrl];
    {
        /* Bar is hidden on regular library playlists */
        [[ctrl playlistTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:1]
                          byExtendingSelection:NO];
        Check(WaitForTrackCount(ctrl, 3, 4.0), "C2: loaded LM playlist");
        Check([[ctrl rightHeaderBar] isHidden], "C2: right header bar hidden on library playlist");

        /* Select 3rd segment (Artists) and search -> shows all 3 fake artists */
        [[ctrl searchKindControl] setSelectedSegment:2];
        [[ctrl searchField] setStringValue:@"all"];
        [ctrl searchSubmitted:[ctrl searchField]];
        Check(WaitForArtistCount(ctrl, 3, 4.0), "C2: Artists search loaded 3 artists");
        Check([ctrl listMode] == G4ListModeArtists && ![ctrl showingAlbums],
            "C2: listMode is G4ListModeArtists and showingAlbums is NO");
        Check([[ctrl rightHeaderBar] isHidden], "C2: right header bar hidden on artist search results");

        /* Sorting in Artists mode (ascending, descending, selection preserved, non-title ignored) */
        id synthArt = [[ctrl artists] objectAtIndex:1];
        [[ctrl trackTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:1]
                       byExtendingSelection:NO];
        [ctrl sortByColumnIdentifier:@"title"];
        Check([[ctrl sortColumnID] isEqualToString:@"title"] && [ctrl sortAscending],
            "C2: Artists mode sorts ascending by Artist name");
        Check([[[[ctrl artists] objectAtIndex:0] objectForKey:@"name"] isEqualToString:@"Antonio Vivaldi"]
            && [[[[ctrl artists] objectAtIndex:1] objectForKey:@"name"] isEqualToString:@"Quiet Artist"]
            && [[[[ctrl artists] objectAtIndex:2] objectForKey:@"name"] isEqualToString:@"Synth Ensemble"],
            "Artists sorted alphabetically ascending");
        {
            NSInteger selAfter = [[ctrl trackTable] selectedRow];
            Check(selAfter >= 0 && [[ctrl artists] objectAtIndex:(NSUInteger)selAfter] == synthArt,
                "C2: Artist selection preserved across sort");
        }
        [ctrl sortByColumnIdentifier:@"title"];
        Check(![ctrl sortAscending]
            && [[[[ctrl artists] objectAtIndex:0] objectForKey:@"name"] isEqualToString:@"Synth Ensemble"],
            "C2: Artists mode toggles to descending");
        [ctrl sortByColumnIdentifier:@"artist"];
        Check([[ctrl sortColumnID] isEqualToString:@"title"] && ![ctrl sortAscending],
            "C2: empty columns ignore sort clicks in Artists mode");

        /* Sort ascending again so row 0 is Antonio Vivaldi, then open artist */
        [ctrl sortByColumnIdentifier:@"title"];
        Check([[[[ctrl artists] objectAtIndex:0] objectForKey:@"name"] isEqualToString:@"Antonio Vivaldi"],
            "Antonio Vivaldi at row 0");
        [ctrl openArtistAtRow:0];
        Check(WaitForArtistView(ctrl, 4.0) && [[ctrl tracks] count] == 3,
            "Antonio Vivaldi Top Songs loaded (3 tracks)");
        Check([ctrl viewingArtist] && [ctrl listMode] == G4ListModeSongs,
            "viewing artist in Top Songs mode");
        Check(![[ctrl rightHeaderBar] isHidden]
            && fabs(NSHeight([[ctrl rightHeaderBar] frame]) - 26.0) < 0.5,
            "26 px right header bar visible on artist page");
        Check([[[ctrl rightHeaderTitleField] stringValue] isEqualToString:@"Antonio Vivaldi"],
            "header bar shows artist name");
        Check(![[ctrl artistTabControl] isHidden]
            && [[ctrl artistTabControl] selectedSegment] == 0
            && [[[ctrl artistTabControl] labelForSegment:0] isEqualToString:@"Top Songs"]
            && [[[ctrl artistTabControl] labelForSegment:1] isEqualToString:@"Albums"],
            "C2: Top Songs | Albums tabs visible and Top Songs selected");

        /* Check right header bar controls fit inside min window size 640x400 */
        {
            NSWindow *w = [ctrl window];
            [w setContentSize:NSMakeSize(640.0, 400.0)];
            NSRect barBounds = [[ctrl rightHeaderBar] bounds];
            NSRect tabFrame = [[ctrl artistTabControl] frame];
            NSRect backFrame = [[ctrl rightBackButton] frame];
            Check(NSMinX(backFrame) >= -0.5 && NSMaxX(tabFrame) <= NSWidth(barBounds) + 0.5
                && NSMinX(tabFrame) > NSMaxX(backFrame) + 20.0,
                "C2: Back and Top Songs | Albums fit cleanly at min window width");
        }

        /* Play a top song from the artist page */
        [player playTracks:[ctrl tracks] startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0)
            && [[player currentTrackID] isEqualToString:@"DEVtrack001"],
            "C3: top song on artist page plays");
        [player stop];

        /* Switch to Albums tab (must NOT hit YouTube again) */
        ServerReset(baseURL);
        [[ctrl artistTabControl] setSelectedSegment:1];
        [ctrl artistTabChanged:[ctrl artistTabControl]];
        Check([ctrl viewingArtist] && [ctrl showingAlbums] && [[ctrl albums] count] == 2,
            "C2: Albums tab shows artist's 2 albums");
        stats = ServerStats(baseURL);
        Check([RequestsWithPath(stats, @"/api/artist") count] == 0,
            "C2: switching Top Songs | Albums does not re-query server");

        /* Open album -> Back -> Back chain (album -> artist -> results) */
        [ctrl openAlbumAtRow:0];
        Check(WaitForTrackCount(ctrl, 2, 4.0), "C2: opened artist album (2 tracks)");
        Check([ctrl viewingOpenedAlbum] && ![ctrl viewingArtist] && [ctrl listMode] == G4ListModeSongs,
            "C2: viewing opened album in track mode");
        Check(![[ctrl rightHeaderBar] isHidden] && [[ctrl artistTabControl] isHidden],
            "C2: Back bar visible and Top Songs|Albums hidden inside opened album");

        /* Play a song inside the opened album */
        [player playTracks:[ctrl tracks] startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0),
            "C3: song in artist's opened album plays");
        [player stop];

        /* First Back: album -> artist (Albums tab, no server call) */
        ServerReset(baseURL);
        [ctrl rightBackClicked:[ctrl rightBackButton]];
        Check([ctrl viewingArtist] && ![ctrl viewingOpenedAlbum]
            && [ctrl showingAlbums] && [[ctrl albums] count] == 2
            && ![[ctrl rightHeaderBar] isHidden] && ![[ctrl artistTabControl] isHidden]
            && [[ctrl artistTabControl] selectedSegment] == 1,
            "C2: first Back returns from album to artist Albums list");
        stats = ServerStats(baseURL);
        Check([RequestsWithPath(stats, @"/api/artist") count] == 0
            && [RequestsWithPath(stats, @"/api/search") count] == 0,
            "C2: Back from album to artist uses cached data (no server call)");

        /* Second Back: artist -> Artists search results (bar hidden, no server call) */
        [ctrl rightBackClicked:[ctrl rightBackButton]];
        Check(![ctrl viewingArtist] && ![ctrl viewingOpenedAlbum]
            && [ctrl listMode] == G4ListModeArtists && [[ctrl artists] count] == 3
            && [[ctrl rightHeaderBar] isHidden],
            "C2: second Back returns from artist to Artists search results and hides bar");
        stats = ServerStats(baseURL);
        Check([RequestsWithPath(stats, @"/api/search") count] == 0,
            "C2: Back from artist to results uses cached data (no server call)");

        /* Clicking Search Results from deep inside an artist's album goes straight to results */
        [ctrl openArtistAtRow:0];
        Check(WaitForArtistView(ctrl, 4.0) && [[ctrl tracks] count] == 3, "C2: reopened artist");
        [[ctrl artistTabControl] setSelectedSegment:1];
        [ctrl artistTabChanged:[ctrl artistTabControl]];
        [ctrl openAlbumAtRow:1];
        Check(WaitForTrackCount(ctrl, 2, 4.0), "C2: opened second album from artist");
        [ctrl showSearchResults];
        Check([ctrl listMode] == G4ListModeArtists && ![ctrl viewingArtist]
            && ![ctrl viewingOpenedAlbum] && [[ctrl rightHeaderBar] isHidden],
            "C2: Search Results goes straight back to Artists results from album");

        /* Part C verifier fix: switching Top Songs | Albums cancels a slow album load */
        ServerReset(baseURL);
        [ctrl openArtistAtRow:0];
        Check(WaitForArtistView(ctrl, 4.0) && [[ctrl tracks] count] == 3,
            "C2-fix: opened artist for slow album cancel test");
        [[ctrl artistTabControl] setSelectedSegment:1];
        [ctrl artistTabChanged:[ctrl artistTabControl]];
        ServerConfig(baseURL, @"delay_playlist=0.35");
        [ctrl openAlbumAtRow:0];
        SpinRunLoop(0.05);
        [[ctrl artistTabControl] setSelectedSegment:0];
        [ctrl artistTabChanged:[ctrl artistTabControl]];
        SpinRunLoop(0.45);
        Check([ctrl viewingArtist] && ![ctrl viewingOpenedAlbum]
            && [ctrl listMode] == G4ListModeSongs && [[ctrl tracks] count] == 3,
            "C2-fix: switching Top Songs | Albums cancelled slow album load");
        ServerReset(baseURL);
    }

    /* ------------------------------------------------------------------ */
    printf("[10d] Playlist IPC, builder, local playlists\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    FakeQTKitReset();
    [player setDelegate:ctrl];
    [[ctrl playlistBuilder] setStepDelay:0.02];
    [[ctrl playlistBuilder] setRetryDelay:0.04];
    {
        /* G4 Music IPC validator accepts exact limits and rejects invalid/music_save */
        NSArray *oneSong = [NSArray arrayWithObject:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"Johann Sebastian Bach", @"artist", @"Brandenburg Concerto No. 3", @"title", nil]];
        NSDictionary *badSave = [NSDictionary dictionaryWithObjectsAndKeys:
            @"music_save", @"action", @"Baroque Strings", @"title", nil];
        NSDictionary *badAngle = [NSDictionary dictionaryWithObjectsAndKeys:
            @"music_playlist", @"action", @"Baroque <Strings>", @"title",
            [NSNumber numberWithInt:60], @"minutes", oneSong, @"songs", nil];
        NSDictionary *badMins = [NSDictionary dictionaryWithObjectsAndKeys:
            @"music_playlist", @"action", @"Baroque Strings", @"title",
            [NSNumber numberWithInt:9], @"minutes", oneSong, @"songs", nil];
        NSDictionary *badEmpty = [NSDictionary dictionaryWithObjectsAndKeys:
            @"music_playlist", @"action", @"Baroque Strings", @"title",
            [NSNumber numberWithInt:60], @"minutes", [NSArray array], @"songs", nil];
        Check(![ctrl handleRemoteCommandDictionary:badSave], "G4Music: rejects music_save");
        Check(![ctrl handleRemoteCommandDictionary:badAngle], "G4Music: rejects < in title");
        Check(![ctrl handleRemoteCommandDictionary:badMins], "G4Music: rejects minutes < 10");
        Check(![ctrl handleRemoteCommandDictionary:badEmpty], "G4Music: rejects empty songs");

        /* Without local playlists, sidebar has no headings (looks as before) */
        {
            NSArray *rows = [ctrl sidebarRows];
            NSUInteger ri;
            BOOL hasHeading = NO;
            for (ri = 0; ri < [rows count]; ri++) {
                if ([[[rows objectAtIndex:ri] objectForKey:@"kind"] isEqualToString:@"heading"]) {
                    hasHeading = YES;
                }
            }
            Check(!hasHeading, "sidebar has no headings when no local playlists exist");
        }

        /* Target range + duplicates + not-found + long song skipped + no autoplay */
        ServerReset(baseURL);
        {
            NSArray *cand = [NSArray arrayWithObjects:
                [NSDictionary dictionaryWithObjectsAndKeys:@"Antonio Vivaldi", @"artist", @"Spring", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Antonio Vivaldi", @"artist", @"Spring (2011 Remaster)", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Antonio Vivaldi", @"artist", @"Midnight Sonata in Blue", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Chamber Ensemble", @"artist", @"Long Suite", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Demo Artist", @"artist", @"Five Minute Tune", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Johann Sebastian Bach", @"artist", @"Brandenburg Concerto No. 3", @"title", nil],
                nil];
            BOOL started = [ctrl handleRemoteCommandDictionary:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"music_playlist", @"action",
                    @"Baroque Strings", @"title",
                    [NSNumber numberWithInt:10], @"minutes",
                    cand, @"songs",
                    nil]];
            Check(started && [[ctrl playlistBuilder] isBuilding] && ![[ctrl buildBox] isHidden],
                "music_playlist IPC starts builder and shows progress box");

            /* Wait until builder finishes */
            {
                NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
                while ([dl timeIntervalSinceNow] > 0.0 && [[ctrl playlistBuilder] isBuilding]) {
                    SpinRunLoop(0.02);
                }
            }
            Check(![[ctrl playlistBuilder] isBuilding] && [[ctrl buildBox] isHidden],
                "builder finished and hid progress box");
            Check([player state] == G4PlayerStateStopped,
                "finished playlist does not start playing by itself");
            Check([[[ctrl localPlaylists] playlists] count] == 1,
                "saved 1 local playlist");
            Check([ctrl viewingLocalPlaylistID] != nil
                && [G4LocalPlaylistStore isLocalPlaylistID:[ctrl viewingLocalPlaylistID]],
                "newly created local playlist is selected");
            /* Kept Spring (324 s) + Five Minute Tune (300 s) = 624 s (in 8:30..15:00);
             * skipped duplicate Spring, invented Midnight Sonata, and 720s Long Suite (>5m over) */
            Check([[ctrl tracks] count] == 2
                && [[[[ctrl tracks] objectAtIndex:0] objectForKey:@"id"] isEqualToString:@"MCHclas0001"]
                && [[[[ctrl tracks] objectAtIndex:1] objectForKey:@"id"] isEqualToString:@"MCHfill0001"],
                "target range met; duplicate, missing, and >5min-over long song skipped");
            stats = ServerStats(baseURL);
            Check([[stats objectForKey:@"max_concurrent_match"] intValue] == 1,
                "max_concurrent_match == 1 (never two lookups at once)");
            /* Check Brandenburg Concerto was not even queried after target range was met */
            Check([RequestsWithPath(stats, @"/api/match") count] == 5,
                "stopped checking once within 90 s of target");
        }

        /* Too few songs -> keeps playlist and says "Only X of 60 minutes found" */
        ServerReset(baseURL);
        {
            NSArray *shortCand = [NSArray arrayWithObjects:
                [NSDictionary dictionaryWithObjectsAndKeys:@"Antonio Vivaldi", @"artist", @"Spring", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Johann Sebastian Bach", @"artist", @"Brandenburg Concerto No. 3", @"title", nil],
                nil];
            Check([ctrl startPlaylistBuildWithTitle:@"Baroque Strings" minutes:60 songs:shortCand],
                "started too-few-songs build (duplicate title -> gets ' 2')");
            {
                NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
                while ([dl timeIntervalSinceNow] > 0.0 && [[ctrl playlistBuilder] isBuilding]) {
                    SpinRunLoop(0.02);
                }
            }
            Check([[[ctrl localPlaylists] playlists] count] == 2,
                "too-few-songs playlist kept");
            Check([[ctrl statusMessage] rangeOfString:@"Only "].location != NSNotFound
                && [[ctrl statusMessage] rangeOfString:@"of 60 minutes found"].location != NSNotFound,
                "too-few-songs status says 'Only X of 60 minutes found'");
            /* Duplicate name gets " 2" */
            {
                NSDictionary *pl2 = [[ctrl localPlaylists] playlistWithID:[ctrl viewingLocalPlaylistID]];
                Check([[pl2 objectForKey:@"title"] isEqualToString:@"Baroque Strings 2"],
                    "duplicate playlist name gets ' 2'");
            }
        }

        /* No songs found -> creates nothing */
        ServerReset(baseURL);
        {
            NSArray *noneCand = [NSArray arrayWithObject:
                [NSDictionary dictionaryWithObjectsAndKeys:@"Antonio Vivaldi", @"artist", @"Midnight Sonata in Blue", @"title", nil]];
            Check([ctrl startPlaylistBuildWithTitle:@"Empty Try" minutes:20 songs:noneCand],
                "started no-songs build");
            {
                NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
                while ([dl timeIntervalSinceNow] > 0.0 && [[ctrl playlistBuilder] isBuilding]) {
                    SpinRunLoop(0.02);
                }
            }
            Check([[[ctrl localPlaylists] playlists] count] == 2,
                "no songs found creates nothing");
        }

        /* Error halfway -> retries once, then keeps what was found and says why */
        ServerReset(baseURL);
        {
            NSArray *errCand = [NSArray arrayWithObjects:
                [NSDictionary dictionaryWithObjectsAndKeys:@"Johann Sebastian Bach", @"artist", @"Brandenburg Concerto No. 3", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Ludwig van Beethoven", @"artist", @"trigger:offline", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Frederic Chopin", @"artist", @"Nocturne Op. 9 No. 2", @"title", nil],
                nil];
            Check([ctrl startPlaylistBuildWithTitle:@"Halfway Error" minutes:30 songs:errCand],
                "started error-halfway build");
            {
                NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
                while ([dl timeIntervalSinceNow] > 0.0 && [[ctrl playlistBuilder] isBuilding]) {
                    SpinRunLoop(0.02);
                }
            }
            Check([[[ctrl localPlaylists] playlists] count] == 3
                && [[ctrl tracks] count] == 1,
                "error halfway keeps 1 found song");
            Check([[ctrl statusMessage] rangeOfString:@"Stopped early"].location != NSNotFound,
                "error halfway explains why it stopped");
            stats = ServerStats(baseURL);
            /* 1 for Brandenburg + 2 (initial + 1 retry) for trigger:offline = 3 match calls */
            Check([RequestsWithPath(stats, @"/api/match") count] == 3,
                "retried failed song exactly once before stopping");
        }

        /* Second request refused, normal search works meanwhile, cancel discards late answer */
        ServerReset(baseURL);
        ServerConfig(baseURL, @"delay_match=0.22");
        {
            NSArray *slowCand = [NSArray arrayWithObjects:
                [NSDictionary dictionaryWithObjectsAndKeys:@"Antonio Vivaldi", @"artist", @"Spring", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Frederic Chopin", @"artist", @"Nocturne Op. 9 No. 2", @"title", nil],
                nil];
            NSUInteger countBefore = [[[ctrl localPlaylists] playlists] count];
            Check([ctrl startPlaylistBuildWithTitle:@"Slow Cancel" minutes:20 songs:slowCand],
                "A3: started slow build");
            Check([[ctrl buildDetailField] stringValue] != nil
                && [[[ctrl buildDetailField] stringValue] rangeOfString:@"of 2 checked"].location != NSNotFound,
                "A3: progress box displays checked/minutes text");
            /* Second request refused while building */
            Check(![ctrl startPlaylistBuildWithTitle:@"Second" minutes:20 songs:slowCand],
                "A3: second build request refused during active build");
            /* Normal search meanwhile succeeds and does NOT cancel build */
            [ctrl performSearchQuery:@"Synth" kind:@"songs"];
            Check(WaitForTrackCount(ctrl, 1, 3.0) && [[ctrl playlistBuilder] isBuilding],
                "A3: normal search works meanwhile without cancelling build");
            /* Cancel with in-flight late answer -> keeps nothing */
            [ctrl cancelPlaylistBuild:nil];
            Check(![[ctrl playlistBuilder] isBuilding] && [[ctrl buildBox] isHidden],
                "A3: cancel reacts at once and hides progress box");
            SpinRunLoop(0.35);
            Check([[[ctrl localPlaylists] playlists] count] == countBefore,
                "A3: cancel with late answer keeps nothing");
        }
        ServerReset(baseURL);

        /* A5: Sidebar headings, rename, delete, remove in sorted list, restart, damaged file, no local- to server */
        {
            NSArray *rows = [ctrl sidebarRows];
            BOOL sawLocalHead = NO;
            BOOL sawYTHead = NO;
            NSInteger localHeadIdx = -1;
            NSInteger firstLocalIdx = -1;
            NSUInteger ri;
            for (ri = 0; ri < [rows count]; ri++) {
                NSDictionary *r = [rows objectAtIndex:ri];
                if ([[r objectForKey:@"kind"] isEqualToString:@"heading"]) {
                    if ([[r objectForKey:@"title"] isEqualToString:@"On this iMac"]) {
                        sawLocalHead = YES;
                        localHeadIdx = (NSInteger)ri;
                    } else if ([[r objectForKey:@"title"] isEqualToString:@"YouTube Music"]) {
                        sawYTHead = YES;
                    }
                } else if (firstLocalIdx < 0 && [[r objectForKey:@"kind"] isEqualToString:@"local"]) {
                    firstLocalIdx = (NSInteger)ri;
                }
            }
            Check(sawLocalHead && sawYTHead,
                "A5: sidebar displays 'On this iMac' and 'YouTube Music' headings");
            Check(localHeadIdx >= 0 && ![(id)ctrl tableView:[ctrl playlistTable] shouldSelectRow:localHeadIdx],
                "A5: heading row is non-selectable");
            Check(firstLocalIdx >= 0
                && [(id)ctrl tableView:[ctrl playlistTable]
                   shouldEditTableColumn:[[[ctrl playlistTable] tableColumns] objectAtIndex:0]
                                     row:firstLocalIdx],
                "A5: local playlist row is editable inline");

            /* Create a 3-song local playlist, select it, play it, sort by duration, remove shortest by song */
            NSArray *threeTracks = [NSArray arrayWithObjects:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"DEVtrack001", @"id", @"Long Track", @"title", @"Artist A", @"artist",
                    [NSNumber numberWithInt:657], @"duration", [NSNumber numberWithBool:YES], @"playable", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"DEVtrack003", @"id", @"Short Track", @"title", @"Artist B", @"artist",
                    [NSNumber numberWithInt:317], @"duration", [NSNumber numberWithBool:YES], @"playable", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"DEVtrack002", @"id", @"Medium Track", @"title", @"Artist C", @"artist",
                    [NSNumber numberWithInt:450], @"duration", [NSNumber numberWithBool:YES], @"playable", nil],
                nil];
            NSDictionary *sortPl = [[ctrl localPlaylists] addPlaylistWithTitle:@"Sort Test"
                                                                        tracks:threeTracks
                                                                  errorMessage:NULL];
            NSString *sortPlID = [sortPl objectForKey:@"id"];
            ServerReset(baseURL);
            [ctrl selectLocalPlaylistWithID:sortPlID];
            /* Start playing DEVtrack001 (index 0 in original order -> next is DEVtrack003) */
            [player playTracks:[ctrl tracks] startingAtIndex:0];
            Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "A5: playing local playlist track");

            /* Sort by duration ascending -> row 0 is now DEVtrack003 (317 s)! */
            [ctrl sortByColumnIdentifier:@"duration"];
            Check([[[[ctrl tracks] objectAtIndex:0] objectForKey:@"id"] isEqualToString:@"DEVtrack003"],
                "A5: sorted local playlist puts shortest track at row 0");
            [[ctrl trackTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:0]
                           byExtendingSelection:NO];
            [ctrl removeSelectedSongFromLocalPlaylist:nil];
            Check([[ctrl tracks] count] == 2
                && ![[[[ctrl tracks] objectAtIndex:0] objectForKey:@"id"] isEqualToString:@"DEVtrack003"]
                && ![[[[ctrl tracks] objectAtIndex:1] objectForKey:@"id"] isEqualToString:@"DEVtrack003"],
                "A5: removed exact song (DEVtrack003) in sorted list");
            /* Active playback queue in player was NOT altered (next track is still DEVtrack003) */
            [player nextTrack];
            Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0)
                && [[player currentTrackID] isEqualToString:@"DEVtrack003"],
                "A5: removing song did not change already-playing queue");
            [player stop];

            /* Rename via sidebar table setObjectValue: */
            NSInteger sortRow = -1;
            rows = [ctrl sidebarRows];
            for (ri = 0; ri < [rows count]; ri++) {
                if ([[[rows objectAtIndex:ri] objectForKey:@"id"] isEqualToString:sortPlID]) {
                    sortRow = (NSInteger)ri;
                    break;
                }
            }
            Check(sortRow >= 0, "A5: found Sort Test row in sidebar");
            [(id)ctrl tableView:[ctrl playlistTable]
                 setObjectValue:@"Renamed Jazz"
                 forTableColumn:[[[ctrl playlistTable] tableColumns] objectAtIndex:0]
                            row:sortRow];
            Check([[[[ctrl localPlaylists] playlistWithID:sortPlID] objectForKey:@"title"]
                isEqualToString:@"Renamed Jazz"],
                "A5: inline rename updated local playlist title");

            /* Reload library while local playlist is selected + direct Api guard -> NO local- ID to server */
            [ctrl reloadLibrary:nil];
            SpinRunLoop(0.25);
            [api fetchPlaylistWithID:sortPlID refresh:NO target:nil action:NULL];
            SpinRunLoop(0.10);
            stats = ServerStats(baseURL);
            {
                NSArray *plReqs = RequestsWithPath(stats, @"/api/playlist");
                BOOL leakedLocal = NO;
                NSUInteger pi;
                for (pi = 0; pi < [plReqs count]; pi++) {
                    NSString *q = [[plReqs objectAtIndex:pi] objectForKey:@"query"];
                    if (q != nil && [q rangeOfString:@"local-"].location != NSNotFound) {
                        leakedLocal = YES;
                    }
                }
                Check(!leakedLocal, "A5: no local- playlist ID ever reached the server");
            }

            /* Survives restart */
            {
                G4LocalPlaylistStore *reloaded = [[[G4LocalPlaylistStore alloc]
                    initWithFilePath:localPlPath] autorelease];
                Check([reloaded load], "A5: local playlists reloaded after restart");
                NSDictionary *foundPl = [reloaded playlistWithID:sortPlID];
                Check(foundPl != nil
                    && [[foundPl objectForKey:@"title"] isEqualToString:@"Renamed Jazz"]
                    && [[reloaded tracksForPlaylistID:sortPlID] count] == 2,
                    "A5: renamed playlist and removed song survived restart");
            }

            /* Delete local playlist (without blocking modal in unit test) */
            Check([ctrl deleteLocalPlaylistID:sortPlID confirm:NO], "A5: deleted local playlist");
            Check([[ctrl localPlaylists] playlistWithID:sortPlID] == nil,
                "A5: deleted playlist removed from store");

            /* Clean up remaining local playlists so subsequent tests see clean sidebar */
            while ([[[ctrl localPlaylists] playlists] count] > 0) {
                NSString *remID = [[[[ctrl localPlaylists] playlists] objectAtIndex:0] objectForKey:@"id"];
                [ctrl deleteLocalPlaylistID:remID confirm:NO];
            }

            /* Damaged file is moved aside and kept (never overwritten) */
            {
                NSString *dmgPath = [[logPath stringByDeletingLastPathComponent]
                    stringByAppendingPathComponent:@"damaged-playlists.plist"];
                NSString *badBytes = @"<<< not valid plist data >>>";
                [[badBytes dataUsingEncoding:NSUTF8StringEncoding] writeToFile:dmgPath atomically:YES];
                G4LocalPlaylistStore *dmgStore = [[[G4LocalPlaylistStore alloc]
                    initWithFilePath:dmgPath] autorelease];
                Check(![dmgStore load], "A5: damaged Playlists.plist detected on load");
                NSString *bak = [dmgStore lastDamagedBackupPath];
                Check(bak != nil && [[NSFileManager defaultManager] fileExistsAtPath:bak],
                    "A5: damaged file moved aside and preserved");
                if (bak != nil) {
                    NSString *keptTxt = [NSString stringWithContentsOfFile:bak
                                                                  encoding:NSUTF8StringEncoding
                                                                     error:NULL];
                    Check([keptTxt isEqualToString:badBytes],
                        "A5: damaged file contents preserved intact");
                }
            }
        }
    }

    /* B3 (Finding 3): search started while playlists are still loading is NOT discarded */
    ServerReset(baseURL);
    ServerConfig(baseURL, @"delay_playlists=0.10&delay_search=0.28");
    {
        [ctrl loadInitialPlaylists];
        SpinRunLoop(0.02);
        [ctrl performSearchQuery:@"Field" kind:@"songs"];
        /* Wait for both playlists (0.10 s) and search (0.28 s) to finish */
        SpinRunLoop(0.55);
        Check([ctrl hasSearchResults]
            && [[ctrl tracks] count] == 1
            && [[[[ctrl tracks] objectAtIndex:0] objectForKey:@"id"] isEqualToString:@"DEVtrack003"],
            "B3 (Finding 3): search while playlists loading is NOT discarded when playlists finish");
    }

    /* B6 (Finding 6): Cmd-R with Search Results selected clears 'Reloading library...' */
    ServerReset(baseURL);
    {
        /* Row 0 is Search Results and currently selected */
        Check([[ctrl playlistTable] selectedRow] == 0, "B6: Search Results selected at row 0");
        [ctrl reloadLibrary:nil];
        SpinRunLoop(0.30);
        Check([[ctrl statusMessage] rangeOfString:@"Reloading"].location == NSNotFound
            && [[ctrl statusMessage] length] > 0,
            "B6 (Finding 6): Cmd-R on Search Results does not leave 'Reloading library...' stuck");
    }

    /* B4 (Finding 4): after prepare error, Play retries failed queue song (not selected row)
       AND failed resume preserves resumeTime */
    ServerReset(baseURL);
    FakeQTKitReset();
    {
        /* Load LM (3 tracks) and select row 2 (DEVtrack003) in table */
        [[ctrl playlistTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:1]
                          byExtendingSelection:NO];
        Check(WaitForTrackCount(ctrl, 3, 4.0), "B4: loaded LM");
        [[ctrl trackTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:2]
                       byExtendingSelection:NO];

        /* Queue DEVtrack001, simulate 503 on prepare -> fails cleanly */
        ServerConfig(baseURL, @"mode=plain_503");
        [player playTracks:[NSArray arrayWithObject:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"DEVtrack001", @"id", @"Track 1", @"title",
                [NSNumber numberWithBool:YES], @"playable",
                [NSNumber numberWithInt:657], @"duration", nil]]
           startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStateStopped, 3.0),
            "B4: prepare 503 stopped player");
        Check([player canRetryCurrentTrack],
            "B4 (Finding 4): player remembers failed track for retry");

        /* Restore server; pressing Play via AppController must retry DEVtrack001, NOT row 2 (DEVtrack003)! */
        ServerReset(baseURL);
        [ctrl playPauseClicked:nil];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0)
            && [[player currentTrackID] isEqualToString:@"DEVtrack001"],
            "B4 (Finding 4): Play retries failed queue song (DEVtrack001), not selected row (DEVtrack003)");

        /* Simulate early end at 55 s, then a failed movie open on first resume attempt */
        [[player currentMovie] fakeSetDurationSeconds:657.0];
        [[player currentMovie] fakeSetCurrentSeconds:55.0];
        [[player currentMovie] fakeTriggerDidEnd];
        Check([player isInterrupted] && fabs([player resumeTime] - 55.0) < 0.2,
            "B4: interrupted at 55 s");

        FakeQTKitReset();
        FakeQTKitSetFailNextOpen(YES);
        [ctrl playPauseClicked:nil];
        Check([player isInterrupted] && fabs([player resumeTime] - 55.0) < 0.2,
            "B4 (Finding 4): failed resume preserves resumeTime 55 s");

        /* Next Play succeeds and seeks to 55 s */
        [ctrl playPauseClicked:nil];
        Check([player state] == G4PlayerStatePlaying
            && [FakeQTKitSeekHistory() count] >= 1
            && fabs([[FakeQTKitSeekHistory() lastObject] doubleValue] - 55.0) < 0.2,
            "B4 (Finding 4): subsequent Play resumes at preserved 55 s");
        [player stop];
    }

    /* ------------------------------------------------------------------ */
    printf("[10b] Step 2 remote IPC command validation and playback state\n");
    /* ------------------------------------------------------------------ */
    {
        NSDictionary *st;
        BOOL handled;

        /* Invalid/spoofed remote commands are ignored cleanly */
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:@"shell_exec", @"action", nil]];
        Check(!handled, "Step 2: G4 Music ignores unknown IPC action");
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_pause", @"action", @"bad", @"extra", nil]];
        Check(!handled, "Step 2: G4 Music ignores extra keys");
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_volume", @"action", [NSNumber numberWithInt:150], @"volume", nil]];
        Check(!handled, "Step 2: G4 Music ignores out-of-range volume");
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_volume", @"action", [NSNumber numberWithBool:YES], @"volume", nil]];
        Check(!handled, "Step 2: G4 Music ignores boolean volume");
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_play", @"action", @"", @"query", nil]];
        Check(!handled, "Step 2: G4 Music ignores empty query");

        /* Valid volume command updates player & state dictionary */
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_volume", @"action", [NSNumber numberWithInt:42], @"volume", nil]];
        Check(handled && fabs([player volume] - 0.42f) < 0.02f,
            "Step 2: valid music_volume sets player volume to 42%");
        st = [ctrl currentPlaybackStateDictionary];
        Check([[st objectForKey:@"state"] isEqualToString:@"stopped"]
              && [[st objectForKey:@"volume"] intValue] == 42,
            "Step 2: playback state dictionary reports stopped + volume 42");

        /* Minor 5: manual search replacing an in-flight music_play clears auto-play */
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_play", @"action", @"Daft Punk", @"query", nil]];
        Check(handled && [[ctrl valueForKey:@"_playFirstOnNextSearch"] boolValue],
            "Step 2: music_play sets _playFirstOnNextSearch");
        [ctrl performSearchQuery:@"manual search" kind:@"songs"];
        Check(![[ctrl valueForKey:@"_playFirstOnNextSearch"] boolValue],
            "Step 2 (Minor 5): manual search clears _playFirstOnNextSearch");

        /* B4: music_save action is rejected by G4 Music IPC validator */
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_save", @"action", @"Cool Jazz", @"title", nil]];
        Check(!handled, "B4: music_save IPC action rejected by G4 Music");
    }

    /* ------------------------------------------------------------------ */
    printf("[10c] Part B: Save to YouTube Music (B1-B4)\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    {
        NSArray *saveTracks = [NSArray arrayWithObjects:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"DEVtrack003", @"id", @"Beta Song", @"title",
                @"Artist B", @"artist", @"Album B", @"album",
                [NSNumber numberWithInt:300], @"duration",
                [NSNumber numberWithBool:YES], @"playable", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"aqz-KE-bpKQ", @"id", @"Alpha Song", @"title",
                @"Artist A", @"artist", @"Album A", @"album",
                [NSNumber numberWithInt:180], @"duration",
                [NSNumber numberWithBool:YES], @"playable", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"DEVtrack002", @"id", @"Gamma Song", @"title",
                @"Artist C", @"artist", @"Album C", @"album",
                [NSNumber numberWithInt:240], @"duration",
                [NSNumber numberWithBool:YES], @"playable", nil],
            nil];
        NSDictionary *savePl = [[ctrl localPlaylists] addPlaylistWithTitle:@"Save Test Jazz"
                                                                    tracks:saveTracks
                                                              errorMessage:NULL];
        NSString *savePlID = [savePl objectForKey:@"id"];
        Check(savePlID != nil, "B1: created local playlist for save tests");
        [ctrl loadInitialPlaylists];
        SpinRunLoop(0.40);

        /* Select the local playlist and verify right header bar + button state */
        [ctrl selectLocalPlaylistWithID:savePlID];
        SpinRunLoop(0.10);
        Check(![[ctrl rightHeaderBar] isHidden], "B1: right header bar shown for local playlist");
        Check(![[ctrl saveToYouTubeButton] isHidden], "B1: Save button visible for local playlist");
        Check([[ctrl saveToYouTubeButton] isEnabled],
            "B1: Save button enabled when signed in and saving is allowed");
        Check([[[ctrl saveToYouTubeButton] title] isEqualToString:@"Save to YouTube Music..."],
            "B1: initial button title is 'Save to YouTube Music...'");

        /* B2 UI gating: disabled when signed_out, save_off, or old_server */
        ServerConfig(baseURL, @"mode=signed_out");
        [ctrl refreshServerStatus];
        SpinRunLoop(0.30);
        Check(![[ctrl saveToYouTubeButton] isEnabled],
            "B2: Save button disabled when Pi is signed out");

        ServerConfig(baseURL, @"mode=save_off");
        [ctrl refreshServerStatus];
        SpinRunLoop(0.30);
        Check(![[ctrl saveToYouTubeButton] isEnabled],
            "B2: Save button disabled when playlist_save = no on Pi");

        ServerConfig(baseURL, @"mode=old_server");
        [ctrl refreshServerStatus];
        SpinRunLoop(0.30);
        Check(![[ctrl saveToYouTubeButton] isEnabled],
            "B2: Save button disabled when Pi runs old server without can_save_playlists");

        /* Restore normal server */
        ServerReset(baseURL);
        [ctrl refreshServerStatus];
        SpinRunLoop(0.30);
        Check([[ctrl saveToYouTubeButton] isEnabled],
            "B1: Save button re-enabled after restoring normal server");

        /* B4: Cancel in confirmation dialog sends NOTHING */
        [ctrl setTestConfirmSaveResult:0];
        [ctrl saveToYouTubeClicked:nil];
        SpinRunLoop(0.25);
        {
            NSDictionary *stats = ServerStats(baseURL);
            NSArray *created = [stats objectForKey:@"created_playlists"];
            Check(created != nil && [created count] == 0,
                "B4: Cancel in save confirmation dialog sends nothing");
            Check([ctrl lastSaveDialogText] != nil
                && [[ctrl lastSaveDialogText] rangeOfString:@"Demo User"].location != NSNotFound
                && [[ctrl lastSaveDialogText] rangeOfString:@"Save Test Jazz"].location != NSNotFound,
                "B1: save confirmation dialog names account and playlist");
        }

        /* B1: Sort visible table by duration (changes on-screen order to 180, 240, 300),
           then confirm save -> server must receive canonical playlist order (DEVtrack003, aqz-KE-bpKQ, DEVtrack002) */
        {
            [ctrl sortByColumnIdentifier:@"duration"];
            Check([[[[ctrl tracks] objectAtIndex:0] objectForKey:@"id"] isEqualToString:@"aqz-KE-bpKQ"],
                "B1: visible track table sorted by duration (aqz-KE-bpKQ first)");

            [ctrl setTestConfirmSaveResult:1];
            [ctrl saveToYouTubeClicked:nil];
            SpinRunLoop(0.50);

            NSDictionary *stats = ServerStats(baseURL);
            NSArray *created = [stats objectForKey:@"created_playlists"];
            Check(created != nil && [created count] == 1,
                "B1: fake client saw exactly one create_playlist call");
            if (created != nil && [created count] == 1) {
                NSDictionary *call = [created objectAtIndex:0];
                NSArray *sentIDs = [call objectForKey:@"video_ids"];
                Check([[call objectForKey:@"privacy_status"] isEqualToString:@"PRIVATE"],
                    "B1: create_playlist called with privacy_status=PRIVATE");
                Check([[call objectForKey:@"title"] isEqualToString:@"Save Test Jazz"],
                    "B1: create_playlist called with exact playlist title");
                Check(sentIDs != nil && [sentIDs count] == 3
                    && [[sentIDs objectAtIndex:0] isEqualToString:@"DEVtrack003"]
                    && [[sentIDs objectAtIndex:1] isEqualToString:@"aqz-KE-bpKQ"]
                    && [[sentIDs objectAtIndex:2] isEqualToString:@"DEVtrack002"],
                    "B1: create_playlist sent IDs in canonical playlist order despite screen sort");
            }

            /* Button becomes 'Save Again...' and YouTube list reloaded with new playlist */
            Check([[[ctrl saveToYouTubeButton] title] isEqualToString:@"Save Again..."],
                "B1: button title changed to 'Save Again...' after save");
            {
                NSArray *ytLists = [ctrl playlists];
                NSUInteger idx;
                BOOL foundNew = NO;
                for (idx = 0; idx < [ytLists count]; idx++) {
                    if ([[[ytLists objectAtIndex:idx] objectForKey:@"title"] isEqualToString:@"Save Test Jazz"]) {
                        foundNew = YES;
                    }
                }
                Check(foundNew, "B1: YouTube playlist list reloaded and shows newly saved playlist");
            }

            /* Second click warns about creating a second playlist (cancel so no extra write) */
            [ctrl setTestConfirmSaveResult:0];
            [ctrl saveToYouTubeClicked:nil];
            SpinRunLoop(0.10);
            Check([ctrl lastSaveDialogText] != nil
                && [[ctrl lastSaveDialogText] rangeOfString:@"second playlist"].location != NSNotFound,
                "B1: Save Again dialog warns that it creates a second playlist");
        }

        /* Partial save: server drops 1 track on read-back -> status says '2 of 3 songs saved' */
        ServerConfig(baseURL, @"mode=save_drop_one");
        [ctrl setTestConfirmSaveResult:1];
        [ctrl saveToYouTubeClicked:nil];
        SpinRunLoop(0.50);
        Check([[ctrl statusMessage] rangeOfString:@"2 of 3 songs saved"].location != NSNotFound,
            "B1: partial save reports '2 of 3 songs saved'");

        /* Part B verifier fix 1: lost connection / timeout during save says to check
           YouTube Music before retrying and marks playlist uncertain so next dialog warns */
        {
            NSDictionary *dropPl = [[ctrl localPlaylists] addPlaylistWithTitle:@"Drop Conn Jazz"
                                                                        tracks:saveTracks
                                                                  errorMessage:NULL];
            NSString *dropID = [dropPl objectForKey:@"id"];
            [ctrl selectLocalPlaylistWithID:dropID];
            ServerConfig(baseURL, @"mode=save_drop_conn");
            [ctrl setTestConfirmSaveResult:1];
            [ctrl saveToYouTubeClicked:nil];
            SpinRunLoop(0.45);
            Check([[ctrl statusMessage] rangeOfString:@"Check YouTube Music"].location != NSNotFound,
                "Part B fix 1: lost connection tells user to check YouTube Music before retrying");
            Check([[ctrl localPlaylists] isPlaylistSaveUncertain:dropID],
                "Part B fix 1: playlist marked save_uncertain after lost connection");
            Check([[[ctrl saveToYouTubeButton] title] isEqualToString:@"Save Again..."],
                "Part B fix 1: button switches to 'Save Again...' after uncertain save");

            /* Next confirmation dialog warns of a possible duplicate (cancel so nothing sent) */
            [ctrl setTestConfirmSaveResult:0];
            [ctrl saveToYouTubeClicked:nil];
            SpinRunLoop(0.10);
            Check([ctrl lastSaveDialogText] != nil
                && [[ctrl lastSaveDialogText] rangeOfString:@"duplicate"].location != NSNotFound,
                "Part B fix 1: next confirmation warns of a possible duplicate after lost connection");

            /* Uncertain flag survives restart */
            {
                G4LocalPlaylistStore *reloaded = [[[G4LocalPlaylistStore alloc]
                    initWithFilePath:localPlPath] autorelease];
                Check([reloaded load] && [reloaded isPlaylistSaveUncertain:dropID],
                    "Part B fix 1: save_uncertain flag persists across restart");
            }
            [ctrl deleteLocalPlaylistID:dropID confirm:NO];
        }

        /* Part B verifier fix 2: save_unknown marks playlist uncertain and warns on next confirmation */
        {
            NSDictionary *unkPl = [[ctrl localPlaylists] addPlaylistWithTitle:@"Unknown Save Jazz"
                                                                       tracks:saveTracks
                                                                 errorMessage:NULL];
            NSString *unkID = [unkPl objectForKey:@"id"];
            [ctrl selectLocalPlaylistWithID:unkID];
            ServerConfig(baseURL, @"mode=save_unknown");
            [ctrl setTestConfirmSaveResult:1];
            [ctrl saveToYouTubeClicked:nil];
            SpinRunLoop(0.45);
            Check([[ctrl statusMessage] rangeOfString:@"Check your playlists"].location != NSNotFound,
                "Part B fix 2: save_unknown tells user to check playlists before saving again");
            Check([[ctrl localPlaylists] isPlaylistSaveUncertain:unkID],
                "Part B fix 2: playlist marked save_uncertain after save_unknown");

            [ctrl setTestConfirmSaveResult:0];
            [ctrl saveToYouTubeClicked:nil];
            SpinRunLoop(0.10);
            Check([ctrl lastSaveDialogText] != nil
                && [[ctrl lastSaveDialogText] rangeOfString:@"duplicate"].location != NSNotFound,
                "Part B fix 2: next confirmation warns of a possible duplicate after save_unknown");

            /* Subsequent real save succeeds and clears save_uncertain */
            ServerReset(baseURL);
            [ctrl setTestConfirmSaveResult:1];
            [ctrl saveToYouTubeClicked:nil];
            SpinRunLoop(0.45);
            Check([[ctrl localPlaylists] isPlaylistSavedToYouTube:unkID]
                && ![[ctrl localPlaylists] isPlaylistSaveUncertain:unkID],
                "Part B fix 2: confirmed save clears save_uncertain flag");
            [ctrl deleteLocalPlaylistID:unkID confirm:NO];
        }

        [ctrl setTestConfirmSaveResult:-1];
        [ctrl deleteLocalPlaylistID:savePlID confirm:NO];
    }

    /* ------------------------------------------------------------------ */
    printf("[10d] Part A verifier fixes (pending nav, 50-limit, damaged/failed save, rename during build)\n");
    /* ------------------------------------------------------------------ */
    ServerReset(baseURL);
    FakeQTKitReset();
    {
        /* Fix 1: finishing build must NOT cancel in-flight chat music_play or switch views */
        NSArray *quickSong = [NSArray arrayWithObject:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"Antonio Vivaldi", @"artist", @"Spring", @"title", nil]];
        ServerConfig(baseURL, @"delay_match=0.05&delay_search=0.40");
        Check([ctrl startPlaylistBuildWithTitle:@"Pending Play Mix"
                                        minutes:10
                                          songs:quickSong],
            "Fix 1: started fast playlist build");
        SpinRunLoop(0.01);
        /* Trigger chat music_play while build is running (search takes 0.40s, build finishes in ~0.05s) */
        Check([ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_play", @"action", @"Synth", @"query", nil]],
            "Fix 1: triggered chat music_play during build");
        /* Wait long enough for build to finish (0.05s) while search (0.40s) is STILL in flight */
        SpinRunLoop(0.18);
        Check(![[ctrl playlistBuilder] isBuilding],
            "Fix 1: playlist build finished while chat music_play search is still in flight");
        Check([ctrl viewingLocalPlaylistID] == nil
            && [[ctrl valueForKey:@"_playFirstOnNextSearch"] boolValue],
            "Fix 1: finishing build did NOT switch view or cancel pending chat music_play");
        /* Wait for search to complete -> music_play plays the track! */
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 3.0),
            "Fix 1: chat music_play completed and started playback after build finished");
        [player stop];
        {
            /* Verify the built playlist was still saved in On this iMac */
            NSArray *locals = [[ctrl localPlaylists] playlists];
            BOOL foundPendingMix = NO;
            NSUInteger li;
            for (li = 0; li < [locals count]; li++) {
                if ([[[locals objectAtIndex:li] objectForKey:@"title"] isEqualToString:@"Pending Play Mix"]) {
                    foundPendingMix = YES;
                }
            }
            Check(foundPendingMix, "Fix 1: finished build was still saved to local playlists");
        }

        /* Fix 6c: inline renaming during a build must NOT be cut off when build finishes */
        ServerReset(baseURL);
        {
            NSString *existingID = [[[[ctrl localPlaylists] playlists] objectAtIndex:0] objectForKey:@"id"];
            NSInteger editRow = -1;
            NSArray *srows = [ctrl sidebarRows];
            NSUInteger ri;
            for (ri = 0; ri < [srows count]; ri++) {
                if ([[[srows objectAtIndex:ri] objectForKey:@"id"] isEqualToString:existingID]) {
                    editRow = (NSInteger)ri;
                    break;
                }
            }
            Check(editRow >= 0, "Fix 6c: found existing local playlist row to edit");
            [[ctrl window] makeKeyAndOrderFront:nil];
            [[ctrl playlistTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)editRow]
                              byExtendingSelection:NO];
            [[ctrl playlistTable] editColumn:0 row:editRow withEvent:nil select:YES];
            Check([[ctrl playlistTable] editedRow] == editRow,
                "Fix 6c: inline rename editor is active");

            ServerConfig(baseURL, @"delay_match=0.05");
            Check([ctrl startPlaylistBuildWithTitle:@"Build During Rename"
                                            minutes:10
                                              songs:quickSong],
                "Fix 6c: started build while inline rename is active");
            SpinRunLoop(0.25);
            Check(![[ctrl playlistBuilder] isBuilding],
                "Fix 6c: build completed during inline rename");
            Check([[ctrl playlistTable] editedRow] == editRow,
                "Fix 6c: inline rename was NOT cut off when build finished");

            /* End editing and trigger controlTextDidEndEditing: -> deferred sidebar refresh runs */
            [[ctrl window] makeFirstResponder:[ctrl window]];
            SpinRunLoop(0.10);
            Check([[ctrl playlistTable] editedRow] == -1,
                "Fix 6c: inline rename ended cleanly");
            {
                NSArray *afterRows = [ctrl sidebarRows];
                BOOL sawBuilt = NO;
                for (ri = 0; ri < [afterRows count]; ri++) {
                    if ([[[afterRows objectAtIndex:ri] objectForKey:@"title"] isEqualToString:@"Build During Rename"]) {
                        sawBuilt = YES;
                    }
                }
                Check(sawBuilt,
                    "Fix 6c: newly built playlist appeared in sidebar once rename ended");
            }
        }

        /* Clean up local playlists on main ctrl */
        while ([[[ctrl localPlaylists] playlists] count] > 0) {
            NSString *remID = [[[[ctrl localPlaylists] playlists] objectAtIndex:0] objectForKey:@"id"];
            [ctrl deleteLocalPlaylistID:remID confirm:NO];
        }

        /* Fix 5: 50-playlist limit checked BEFORE starting a build (zero /api/match calls) */
        ServerReset(baseURL);
        {
            NSString *fullPath = [[logPath stringByDeletingLastPathComponent]
                stringByAppendingPathComponent:@"full50-playlists.plist"];
            G4Api *api50 = [[[G4Api alloc] initWithBaseURL:baseURL] autorelease];
            G4Player *player50 = [[[G4Player alloc] initWithApi:api50] autorelease];
            AppController *ctrl50 = [[[AppController alloc] initWithApi:api50
                                                                 player:player50
                                                     localPlaylistsPath:fullPath] autorelease];
            [ctrl50 buildUI];
            NSArray *oneTr = [NSArray arrayWithObject:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"aqz-KE-bpKQ", @"id", @"Track", @"title",
                    [NSNumber numberWithInt:180], @"duration",
                    [NSNumber numberWithBool:YES], @"playable", nil]];
            int fi;
            for (fi = 0; fi < G4_LOCAL_PLAYLIST_MAX_COUNT; fi++) {
                [[ctrl50 localPlaylists] addPlaylistWithTitle:[NSString stringWithFormat:@"List %d", fi + 1]
                                                       tracks:oneTr
                                                 errorMessage:NULL];
            }
            Check([[[ctrl50 localPlaylists] playlists] count] == G4_LOCAL_PLAYLIST_MAX_COUNT,
                "Fix 5: store filled to 50 local playlists");
            Check(![ctrl50 startPlaylistBuildWithTitle:@"Overflow 51"
                                               minutes:10
                                                 songs:quickSong],
                "Fix 5: build refused immediately at 50-playlist limit");
            Check(![[ctrl50 playlistBuilder] isBuilding]
                && [[ctrl50 statusMessage] rangeOfString:@"50"].location != NSNotFound,
                "Fix 5: status explains 50-playlist limit");
            SpinRunLoop(0.10);
            {
                NSDictionary *stats = ServerStats(baseURL);
                NSArray *matchReqs = RequestsWithPath(stats, @"/api/match");
                Check([matchReqs count] == 0,
                    "Fix 5: zero /api/match requests sent when already at 50 playlists");
            }
        }

        /* Fix 6a & 6b: never overwrite unmovable damaged file + surface failed saves */
        {
            NSFileManager *fm = [NSFileManager defaultManager];
            NSString *roDir = [[logPath stringByDeletingLastPathComponent]
                stringByAppendingPathComponent:@"ro-damaged-dir"];
            NSString *roPlist = [roDir stringByAppendingPathComponent:@"Playlists.plist"];
            NSString *origDamaged = @"<<< keep these damaged bytes >>>";
            [fm createDirectoryAtPath:roDir attributes:[NSDictionary dictionary]];
            [[origDamaged dataUsingEncoding:NSUTF8StringEncoding] writeToFile:roPlist atomically:YES];
            /* Make directory read-only so moving the damaged file aside fails */
            [fm changeFileAttributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0555]
                                                                 forKey:NSFilePosixPermissions]
                              atPath:roDir];

            G4Api *apiRo = [[[G4Api alloc] initWithBaseURL:baseURL] autorelease];
            G4Player *playerRo = [[[G4Player alloc] initWithApi:apiRo] autorelease];
            AppController *ctrlRo = [[[AppController alloc] initWithApi:apiRo
                                                                 player:playerRo
                                                     localPlaylistsPath:roPlist] autorelease];
            [ctrlRo buildUI];
            Check([[ctrlRo localPlaylists] hasUnmovedDamagedFile],
                "Fix 6a: detected damaged file that could not be moved aside");
            Check([[ctrlRo localPlaylists] lastDamagedBackupPath] == nil,
                "Fix 6a: no backup path recorded when move failed");

            /* Restore dir permissions now: store must STILL refuse to overwrite the unmoved damaged file! */
            [fm changeFileAttributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0755]
                                                                 forKey:NSFilePosixPermissions]
                              atPath:roDir];
            {
                NSString *saveErr = nil;
                NSArray *oneTr = [NSArray arrayWithObject:
                    [NSDictionary dictionaryWithObjectsAndKeys:
                        @"aqz-KE-bpKQ", @"id", @"Track", @"title",
                        [NSNumber numberWithInt:180], @"duration",
                        [NSNumber numberWithBool:YES], @"playable", nil]];
                NSDictionary *res = [[ctrlRo localPlaylists] addPlaylistWithTitle:@"Should Fail"
                                                                           tracks:oneTr
                                                                     errorMessage:&saveErr];
                Check(res == nil && saveErr != nil,
                    "Fix 6a: addPlaylist refuses save when damaged file could not be moved");
                Check(![ctrlRo startPlaylistBuildWithTitle:@"Blocked By Damaged"
                                                   minutes:10
                                                     songs:quickSong],
                    "Fix 6a: build refused when damaged file could not be backed up");
                NSString *stillOnDisk = [NSString stringWithContentsOfFile:roPlist
                                                                  encoding:NSUTF8StringEncoding
                                                                     error:NULL];
                Check([stillOnDisk isEqualToString:origDamaged],
                    "Fix 6a: damaged file on disk was NEVER overwritten");
            }

            /* Fix 6b: surface failed saves and roll back in-memory state on rename/delete/remove */
            NSString *roMutDir = [[logPath stringByDeletingLastPathComponent]
                stringByAppendingPathComponent:@"ro-mut-dir"];
            NSString *roMutPlist = [roMutDir stringByAppendingPathComponent:@"Playlists.plist"];
            [fm createDirectoryAtPath:roMutDir attributes:[NSDictionary dictionary]];
            G4Api *apiMut = [[[G4Api alloc] initWithBaseURL:baseURL] autorelease];
            G4Player *playerMut = [[[G4Player alloc] initWithApi:apiMut] autorelease];
            AppController *ctrlMut = [[[AppController alloc] initWithApi:apiMut
                                                                  player:playerMut
                                                      localPlaylistsPath:roMutPlist] autorelease];
            [ctrlMut buildUI];
            NSArray *twoTr = [NSArray arrayWithObjects:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"aqz-KE-bpKQ", @"id", @"Track One", @"title",
                    [NSNumber numberWithInt:180], @"duration",
                    [NSNumber numberWithBool:YES], @"playable", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"DEVtrack002", @"id", @"Track Two", @"title",
                    [NSNumber numberWithInt:200], @"duration",
                    [NSNumber numberWithBool:YES], @"playable", nil],
                nil];
            NSDictionary *mutPl = [[ctrlMut localPlaylists] addPlaylistWithTitle:@"Original Name"
                                                                          tracks:twoTr
                                                                    errorMessage:NULL];
            NSString *mutID = [mutPl objectForKey:@"id"];
            [ctrlMut selectLocalPlaylistWithID:mutID];

            /* Lock directory read-only so atomic write fails */
            [fm changeFileAttributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0555]
                                                                 forKey:NSFilePosixPermissions]
                              atPath:roMutDir];
            Check([ctrlMut renameLocalPlaylistID:mutID toTitle:@"Failed Rename"] == nil,
                "Fix 6b: rename fails when disk save fails");
            Check([[[[ctrlMut localPlaylists] playlistWithID:mutID] objectForKey:@"title"]
                isEqualToString:@"Original Name"],
                "Fix 6b: failed rename rolled back in-memory title");
            Check([[ctrlMut statusMessage] rangeOfString:@"save"].location != NSNotFound
                || [[ctrlMut statusMessage] rangeOfString:@"Could not"].location != NSNotFound,
                "Fix 6b: failed rename surfaced error in status bar");

            Check(![ctrlMut removeTrackFromCurrentLocalPlaylist:[[ctrlMut tracks] objectAtIndex:0]],
                "Fix 6b: remove track fails when disk save fails");
            Check([[[ctrlMut localPlaylists] tracksForPlaylistID:mutID] count] == 2
                && [[ctrlMut tracks] count] == 2,
                "Fix 6b: failed track removal rolled back in-memory tracks");

            Check(![ctrlMut deleteLocalPlaylistID:mutID confirm:NO],
                "Fix 6b: delete fails when disk save fails");
            Check([[ctrlMut localPlaylists] playlistWithID:mutID] != nil,
                "Fix 6b: failed delete rolled back in-memory playlist");

            /* Restore perms so temp dir cleanup succeeds */
            [fm changeFileAttributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0755]
                                                                 forKey:NSFilePosixPermissions]
                              atPath:roMutDir];
        }

        /* ------------------------------------------------------------------ */
        printf("[10c] music_playlist_add: append, dedup, defaults, YouTube notice, limits\n");
        /* ------------------------------------------------------------------ */
        ServerReset(baseURL);
        {
            /* Ensure clean local playlists slate */
            while ([[[ctrl localPlaylists] playlists] count] > 0) {
                NSString *rid = [[[[ctrl localPlaylists] playlists] objectAtIndex:0] objectForKey:@"id"];
                [ctrl deleteLocalPlaylistID:rid confirm:NO];
            }
            NSArray *addCand = [NSArray arrayWithObjects:
                [NSDictionary dictionaryWithObjectsAndKeys:@"Antonio Vivaldi", @"artist", @"Spring", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Johann Sebastian Bach", @"artist", @"Brandenburg Concerto No. 3", @"title", nil],
                [NSDictionary dictionaryWithObjectsAndKeys:@"Frederic Chopin", @"artist", @"Nocturne Op. 9 No. 2", @"title", nil],
                nil];

            /* Invalid IPC payloads rejected */
            Check(![ctrl handleRemoteCommandDictionary:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"music_playlist_add", @"action", [NSArray array], @"songs", nil]],
                "music_playlist_add IPC rejects empty songs");
            Check(![ctrl handleRemoteCommandDictionary:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"music_playlist_add", @"action", [NSNumber numberWithInt:4], @"minutes", addCand, @"songs", nil]],
                "music_playlist_add IPC rejects minutes < 5");
            Check(![ctrl handleRemoteCommandDictionary:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"music_playlist_add", @"action", @"Bad <Name>", @"title", addCand, @"songs", nil]],
                "music_playlist_add IPC rejects < in title");
            Check(![ctrl handleRemoteCommandDictionary:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"music_playlist_add", @"action", @"extra", @"bad", addCand, @"songs", nil]],
                "music_playlist_add IPC rejects extra key");

            /* With no local playlists, unnamed or named add NEVER silently creates a new playlist */
            Check(![ctrl startPlaylistAddWithTitle:nil hasMinutes:NO minutes:0 songs:addCand],
                "music_playlist_add refuses when no local playlist exists");
            Check(![ctrl startPlaylistAddWithTitle:@"Missing List" hasMinutes:NO minutes:0 songs:addCand],
                "music_playlist_add refuses unknown playlist name");
            Check([[[ctrl localPlaylists] playlists] count] == 0,
                "failed music_playlist_add never creates a new playlist");

            /* Build a local playlist via chat (sets lastChatLocalPlaylistID) */
            {
                NSArray *initCand = [NSArray arrayWithObject:
                    [NSDictionary dictionaryWithObjectsAndKeys:@"Antonio Vivaldi", @"artist", @"Spring", @"title", nil]];
                Check([ctrl startPlaylistBuildWithTitle:@"Add Target Mix" minutes:10 songs:initCand],
                    "created initial playlist for append tests");
                {
                    NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
                    while ([dl timeIntervalSinceNow] > 0.0 && [[ctrl playlistBuilder] isBuilding]) {
                        SpinRunLoop(0.02);
                    }
                }
            }
            Check([[[ctrl localPlaylists] playlists] count] == 1, "1 local playlist created");
            NSString *firstPID = [[[[ctrl localPlaylists] playlists] objectAtIndex:0] objectForKey:@"id"];
            Check([[ctrl lastChatLocalPlaylistID] isEqualToString:firstPID],
                "chat build records lastChatLocalPlaylistID");

            /* State dictionary reports local_playlists, selected_playlist, last_playlist */
            {
                NSDictionary *st = [ctrl currentPlaybackStateDictionary];
                NSArray *lp = [st objectForKey:@"local_playlists"];
                Check([lp isKindOfClass:[NSArray class]] && [lp count] == 1
                      && [[lp objectAtIndex:0] isEqualToString:@"Add Target Mix"],
                    "playback state includes local_playlists");
                Check([[st objectForKey:@"selected_playlist"] isEqualToString:@"Add Target Mix"],
                    "playback state includes selected_playlist");
                Check([[st objectForKey:@"last_playlist"] isEqualToString:@"Add Target Mix"],
                    "playback state includes last_playlist");
            }

            /* Unnamed music_playlist_add via IPC appends to last-chat playlist and skips duplicate Spring */
            ServerReset(baseURL);
            Check([ctrl handleRemoteCommandDictionary:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"music_playlist_add", @"action",
                    addCand, @"songs",
                    nil]],
                "music_playlist_add IPC starts append build");
            {
                NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
                while ([dl timeIntervalSinceNow] > 0.0 && [[ctrl playlistBuilder] isBuilding]) {
                    SpinRunLoop(0.02);
                }
            }
            Check([[[ctrl localPlaylists] playlists] count] == 1,
                "music_playlist_add appended to existing playlist without creating a second one");
            Check([[[ctrl localPlaylists] tracksForPlaylistID:firstPID] count] == 3,
                "duplicate Spring skipped; Brandenburg + Nocturne appended (total 3 tracks)");

            /* Appending to a playlist ALREADY saved to YouTube says so in status and keeps Save Again... */
            [[ctrl localPlaylists] markPlaylistID:firstPID savedYouTubeID:@"PLexistingYT123"];
            [ctrl selectLocalPlaylistWithID:firstPID];
            ServerReset(baseURL);
            {
                NSArray *moreCand = [NSArray arrayWithObject:
                    [NSDictionary dictionaryWithObjectsAndKeys:@"Demo Artist", @"artist", @"Five Minute Tune", @"title", nil]];
                Check([ctrl handleRemoteCommandDictionary:
                    [NSDictionary dictionaryWithObjectsAndKeys:
                        @"music_playlist_add", @"action",
                        @"add target mix", @"title",
                        [NSNumber numberWithInt:5], @"minutes",
                        moreCand, @"songs",
                        nil]],
                    "named case-insensitive music_playlist_add with minutes=5 started");
                {
                    NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
                    while ([dl timeIntervalSinceNow] > 0.0 && [[ctrl playlistBuilder] isBuilding]) {
                        SpinRunLoop(0.02);
                    }
                }
            }
            Check([[[ctrl localPlaylists] tracksForPlaylistID:firstPID] count] == 4,
                "appended 4th track to already-saved local playlist");
            Check([[ctrl localPlaylists] isPlaylistSavedToYouTube:firstPID],
                "already-saved YouTube flag preserved after append");
            Check([[ctrl statusMessage] rangeOfString:@"YouTube copy not updated"].location != NSNotFound,
                "status line states YouTube copy is not updated");
            Check([[[ctrl saveToYouTubeButton] title] isEqualToString:@"Save Again..."],
                "Save button still offers Save Again... for a new copy");

            /* Fallback to selected local playlist when last-chat playlist is deleted */
            {
                NSDictionary *secondPl = [[ctrl localPlaylists] addPlaylistWithTitle:@"Selected Local"
                    tracks:[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
                        @"MCHclas0001", @"id", @"Spring", @"title", @"Antonio Vivaldi", @"artist",
                        [NSNumber numberWithInt:324], @"duration", nil]]
                    errorMessage:NULL];
                NSString *secondPID = [secondPl objectForKey:@"id"];
                Check([ctrl deleteLocalPlaylistID:firstPID confirm:NO], "deleted first playlist");
                Check([ctrl lastChatLocalPlaylistID] == nil, "deleting last-chat playlist clears tracker");
                [ctrl selectLocalPlaylistWithID:secondPID];
                ServerReset(baseURL);
                Check([ctrl startPlaylistAddWithTitle:nil hasMinutes:NO minutes:0 songs:[NSArray arrayWithObject:
                    [NSDictionary dictionaryWithObjectsAndKeys:@"Frederic Chopin", @"artist", @"Nocturne Op. 9 No. 2", @"title", nil]]],
                    "unnamed add falls back to selected local playlist");
                {
                    NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
                    while ([dl timeIntervalSinceNow] > 0.0 && [[ctrl playlistBuilder] isBuilding]) {
                        SpinRunLoop(0.02);
                    }
                }
                Check([[[ctrl localPlaylists] tracksForPlaylistID:secondPID] count] == 2,
                    "appended to selected local playlist");

                /* Restart G4 Music: lastChatLocalPlaylistID persists across restart and unnamed add targets it */
                {
                    AppController *ctrlRestart = [[AppController alloc] initWithApi:api
                                                                             player:player
                                                                 localPlaylistsPath:localPlPath];
                    [[ctrlRestart playlistBuilder] setStepDelay:0.02];
                    [[ctrlRestart playlistBuilder] setRetryDelay:0.04];
                    Check([[ctrlRestart lastChatLocalPlaylistID] isEqualToString:secondPID],
                        "lastChatLocalPlaylistID persists across G4 Music restart");
                    Check([[[ctrlRestart currentPlaybackStateDictionary] objectForKey:@"last_playlist"]
                           isEqualToString:@"Selected Local"],
                        "restarted G4 Music reports persisted last_playlist in IPC state");

                    /* Add a second local playlist so there are 2 and nothing is selected;
                     * unnamed add still uses persisted lastChatLocalPlaylistID! */
                    [[ctrlRestart localPlaylists] addPlaylistWithTitle:@"Other Local"
                        tracks:[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
                            @"MCHclas0001", @"id", @"Spring", @"title", @"Antonio Vivaldi", @"artist",
                            [NSNumber numberWithInt:324], @"duration", nil]]
                        errorMessage:NULL];
                    ServerReset(baseURL);
                    Check([ctrlRestart startPlaylistAddWithTitle:nil hasMinutes:NO minutes:0 songs:[NSArray arrayWithObject:
                        [NSDictionary dictionaryWithObjectsAndKeys:@"Johann Sebastian Bach", @"artist", @"Brandenburg Concerto No. 3", @"title", nil]]],
                        "unnamed add after restart uses persisted lastChatLocalPlaylistID");
                    {
                        NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
                        while ([dl timeIntervalSinceNow] > 0.0 && [[ctrlRestart playlistBuilder] isBuilding]) {
                            SpinRunLoop(0.02);
                        }
                    }
                    Check([[[ctrlRestart localPlaylists] tracksForPlaylistID:secondPID] count] == 3,
                        "restarted unnamed add appended to persisted last-chat playlist");

                    /* Delete persisted last-chat playlist -> 1 local playlist remains, none selected,
                     * no last-chat ID -> unnamed add uses the sole local playlist! */
                    Check([ctrlRestart deleteLocalPlaylistID:secondPID confirm:NO],
                        "deleted persisted last-chat playlist");
                    Check([ctrlRestart lastChatLocalPlaylistID] == nil
                          && [ctrlRestart viewingLocalPlaylistID] == nil
                          && [[[ctrlRestart localPlaylists] playlists] count] == 1,
                        "1 local playlist remains with no last-chat and no selection");
                    {
                        NSString *solePID = [[[[ctrlRestart localPlaylists] playlists] objectAtIndex:0] objectForKey:@"id"];
                        ServerReset(baseURL);
                        Check([ctrlRestart startPlaylistAddWithTitle:nil hasMinutes:NO minutes:0 songs:[NSArray arrayWithObject:
                            [NSDictionary dictionaryWithObjectsAndKeys:@"Frederic Chopin", @"artist", @"Nocturne Op. 9 No. 2", @"title", nil]]],
                            "unnamed add with no last/selected uses sole local playlist");
                        {
                            NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
                            while ([dl timeIntervalSinceNow] > 0.0 && [[ctrlRestart playlistBuilder] isBuilding]) {
                                SpinRunLoop(0.02);
                            }
                        }
                        Check([[[ctrlRestart localPlaylists] tracksForPlaylistID:solePID] count] == 2,
                            "appended to sole local playlist");
                    }
                    [ctrlRestart release];
                    [player setDelegate:ctrl];
                    /* Reload ctrl's store from disk so cleanup stays in sync */
                    [[ctrl localPlaylists] load];
                }
            }

            /* 100-song cap enforced on LocalPlaylists appendTracks and startPlaylistAdd */
            {
                NSMutableArray *t100 = [NSMutableArray arrayWithCapacity:100];
                int ti;
                for (ti = 0; ti < 100; ti++) {
                    [t100 addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                        [NSString stringWithFormat:@"CAPtrk%05d", ti], @"id",
                        [NSString stringWithFormat:@"Track %d", ti], @"title",
                        @"Cap Artist", @"artist",
                        [NSNumber numberWithInt:180], @"duration",
                        nil]];
                }
                NSDictionary *fullPl = [[ctrl localPlaylists] addPlaylistWithTitle:@"Full 100 List"
                                                                            tracks:t100
                                                                      errorMessage:NULL];
                Check(fullPl != nil, "created 100-track playlist");
                Check(![ctrl startPlaylistAddWithTitle:@"Full 100 List" hasMinutes:NO minutes:0 songs:addCand],
                    "startPlaylistAdd refuses playlist already at 100-song limit");
            }

            /* Clean up test playlists */
            while ([[[ctrl localPlaylists] playlists] count] > 0) {
                NSString *rid = [[[[ctrl localPlaylists] playlists] objectAtIndex:0] objectForKey:@"id"];
                [ctrl deleteLocalPlaylistID:rid confirm:NO];
            }
        }
    }

    /* ------------------------------------------------------------------ */
    printf("[11] app log contains no titles, playlist names, or search texts\n");
    /* ------------------------------------------------------------------ */
    {
        NSString *logText = [NSString stringWithContentsOfFile:logPath
                                                      encoding:NSUTF8StringEncoding
                                                         error:NULL];
        Check(logText != nil && [logText length] > 50, "G4Music.log written and non-empty");
        if (logText != nil) {
            NSArray *forbidden = [NSArray arrayWithObjects:
                @"Demo Signal One",
                @"Echo Drift",
                @"Analog Pulse",
                @"Synth Ensemble",
                @"Field Recording",
                @"Liked Music",
                @"Electronic",
                @"Alert",
                @"Rock & Roll",
                @"Test Tapes",
                @"Antonio Vivaldi",
                @"Quiet Artist",
                @"The Four Seasons",
                @"Spring",
                @"Baroque Strings",
                @"Brandenburg Concerto",
                @"Nocturne",
                @"Long Suite",
                @"Midnight Sonata",
                @"Renamed Jazz",
                @"Save Test Jazz",
                @"Demo User",
                @"Pending Play Mix",
                @"Build During Rename",
                @"Original Name",
                @"Failed Rename",
                @"Drop Conn Jazz",
                @"Unknown Save Jazz",
                @"Add Target Mix",
                @"Selected Local",
                @"Other Local",
                @"Full 100 List",
                @"Missing List",
                nil];
            NSUInteger i;
            BOOL leaked = NO;
            for (i = 0; i < [forbidden count]; i++) {
                if ([logText rangeOfString:[forbidden objectAtIndex:i]].location != NSNotFound) {
                    fprintf(stderr, "  LEAK in log: %s\n", [[forbidden objectAtIndex:i] UTF8String]);
                    leaked = YES;
                }
            }
            Check(!leaked, "G4Music.log contains no titles, artists, playlist names, or search text");
        }
    }

    [cap release];
    [ctrl release];
    [player release];
    [api release];
    [pool release];

    if (gFailures > 0) {
        fprintf(stderr, "APP TESTS FAILED (%d failure(s))\n", gFailures);
        return 1;
    }
    printf("APP TESTS OK\n");
    return 0;
}
