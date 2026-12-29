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
        if (![ctrl showingAlbums] && (NSInteger)[[ctrl tracks] count] == expected) {
            return YES;
        }
        SpinRunLoop(0.02);
    }
    return (![ctrl showingAlbums] && (NSInteger)[[ctrl tracks] count] == expected);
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
    ctrl = [[AppController alloc] initWithApi:api player:player];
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
    printf("[10] 0.3.0: A1 cover crop/cache, A2 preview window, A3 column sort, B1-B6 verifier fixes\n");
    /* ------------------------------------------------------------------ */
    {
        /* A1: 16:9 image (red pillarbars left/right, green 90x90 centre square) -> 64x64 pure green */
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
            "A1: G4MakeSquareCroppedImage produces exact 64x64 square");

        NSBitmapImageRep *crep = [NSBitmapImageRep imageRepWithData:[cropped TIFFRepresentation]];
        NSColor *corner = [[crep colorAtX:2 y:([crep pixelsHigh] / 2)]
            colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        NSColor *mid = [[crep colorAtX:([crep pixelsWide] / 2) y:([crep pixelsHigh] / 2)]
            colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        Check(corner != nil && [corner greenComponent] > 0.8 && [corner greenComponent] > ([corner redComponent] * 1.8),
            "A1: 16:9 red pillarbars cropped away (edge pixel is green)");
        Check(mid != nil && [mid greenComponent] > 0.8 && [mid greenComponent] > ([mid redComponent] * 1.8),
            "A1: centre pixel preserved");

        /* Cover box in top bar is square 64x64 */
        NSRect cf = [[ctrl coverView] frame];
        Check(fabs(NSWidth(cf) - NSHeight(cf)) < 0.1 && NSWidth(cf) >= 60.0,
            "A1: top bar cover box is square (>= 60x60)");
    }

    /* A2: Clicking cover opens one reused square preview window following current song */
    ServerReset(baseURL);
    FakeQTKitReset();
    [player setDelegate:ctrl];
    {
        [[ctrl playlistTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:1]
                          byExtendingSelection:NO];
        Check(WaitForTrackCount(ctrl, 3, 4.0), "A2: loaded LM for cover preview test");
        [player playTracks:[ctrl tracks] startingAtIndex:0];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "A2: track 0 playing");
        Check(WaitForCover(ctrl, 3.0), "A2: track 0 cover loaded");

        [ctrl coverClicked:[ctrl coverView]];
        NSWindow *cw1 = [ctrl coverWindow];
        Check(cw1 != nil && [cw1 isVisible], "A2: cover preview window opens on click");
        NSRect cwb = [[cw1 contentView] bounds];
        Check(fabs(NSWidth(cwb) - NSHeight(cwb)) < 0.5 && NSWidth(cwb) <= 600.5,
            "A2: preview window is square and <= 600x600");
        NSScreen *scr = [NSScreen mainScreen];
        if (scr != nil) {
            NSRect vf = [scr visibleFrame];
            Check(NSWidth([cw1 frame]) <= NSWidth(vf) + 1.0
                && NSHeight([cw1 frame]) <= NSHeight(vf) + 1.0,
                "A2: preview window never exceeds screen visible frame");
        }
        Check([[ctrl coverPreviewView] cachedImage] != nil,
            "A2: preview caches scaled square image");

        /* Next song updates the SAME window (reused, follows current song) */
        [player nextTrack];
        Check(WaitForPlayerState(player, G4PlayerStatePlaying, 4.0), "A2: track 1 playing");
        SpinRunLoop(0.2);
        [ctrl coverClicked:[ctrl coverView]];
        Check([ctrl coverWindow] == cw1, "A2: single preview window reused");
        Check([[cw1 title] rangeOfString:@"Echo Drift"].location != NSNotFound,
            "preview window title follows current song");

        /* Closes via performClose: (same action as Cmd-W and close button) */
        [cw1 performClose:nil];
        Check(![cw1 isVisible], "A2: preview window closes with Cmd-W / performClose:");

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
            "B2 (Finding 2): Songs|Albums|Videos control not clipped at min window width");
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
