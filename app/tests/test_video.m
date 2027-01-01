/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

/* macOS behaviour tests for G4 Video.
 * Runs with FakeMPlayer (real Distributed Objects + POSIX shm) and
 * FakePictureView against test_server_proxy.py.
 */

#import "Compat.h"
#import "Api.h"
#import "PictureView.h"
#import "MPlayerTask.h"
#import "VideoPlayer.h"
#import "VideoControls.h"
#import "VideoList.h"
#import "VideoThumbs.h"
#import "VideoAppController.h"
#include <errno.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int gPassed = 0;
static int gFailed = 0;

static void check(BOOL cond, const char *label) {
    if (cond) {
        gPassed += 1;
    } else {
        gFailed += 1;
        fprintf(stderr, "FAIL: %s\n", label);
    }
}

static void pumpRunLoop(NSTimeInterval seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0.0) {
        NSAutoreleasePool *p = [[NSAutoreleasePool alloc] init];
        [[NSRunLoop currentRunLoop]
            runMode:NSDefaultRunLoopMode
         beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        [p release];
    }
}

typedef BOOL (*WaitPredicate)(void *ctx);

static BOOL waitForCondition(NSTimeInterval timeout, WaitPredicate pred, void *ctx) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0.0) {
        if (pred(ctx)) {
            return YES;
        }
        pumpRunLoop(0.025);
    }
    return pred(ctx);
}

static NSDictionary *syncRequestPlist(NSString *method, NSString *urlStr) {
    NSURL *url = [NSURL URLWithString:urlStr];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringCacheData
                                                   timeoutInterval:5.0];
    NSURLResponse *resp = nil;
    NSError *err = nil;
    NSData *data;

    [req setHTTPMethod:method];
    data = [NSURLConnection sendSynchronousRequest:req
                                 returningResponse:&resp
                                             error:&err];
    if (data == nil || [data length] == 0) {
        return nil;
    }
    return [NSPropertyListSerialization propertyListFromData:data
                                            mutabilityOption:NSPropertyListImmutable
                                                      format:NULL
                                            errorDescription:NULL];
}

static void serverReset(NSString *baseURL) {
    syncRequestPlist(@"POST", [NSString stringWithFormat:@"%@/__test/reset", baseURL]);
}

static void serverConfig(NSString *baseURL, NSString *query) {
    syncRequestPlist(@"POST", [NSString stringWithFormat:@"%@/__test/config?%@", baseURL, query]);
}

static NSDictionary *serverStats(NSString *baseURL) {
    return syncRequestPlist(@"GET", [NSString stringWithFormat:@"%@/__test/stats", baseURL]);
}

static NSEvent *makeKeyEvent(NSString *chars, NSUInteger mods, NSWindow *win) {
    return [NSEvent keyEventWithType:NSKeyDown
                            location:NSZeroPoint
                       modifierFlags:mods
                           timestamp:0.0
                        windowNumber:(win != nil ? [win windowNumber] : 0)
                             context:nil
                          characters:chars
         charactersIgnoringModifiers:chars
                           isARepeat:NO
                             keyCode:0];
}

static BOOL predListDone(void *ctx) {
    VideoAppController *c = (VideoAppController *)ctx;
    return ![[c videoList] isLoading];
}

static BOOL predVideosLoaded(void *ctx) {
    VideoAppController *c = (VideoAppController *)ctx;
    return ![[c videoList] isLoading] && [[c videos] count] > 0;
}

static BOOL predVideosCount3(void *ctx) {
    VideoAppController *c = (VideoAppController *)ctx;
    return ![[c videoList] isLoading] && [[c videos] count] == 3;
}

static BOOL predVideosCount20(void *ctx) {
    VideoAppController *c = (VideoAppController *)ctx;
    return ![[c videoList] isLoading] && [[c videos] count] == 20;
}

static BOOL predVideosCount25(void *ctx) {
    VideoAppController *c = (VideoAppController *)ctx;
    return ![[c videoList] isLoading] && [[c videos] count] == 25;
}

static BOOL predVideosCount30(void *ctx) {
    VideoAppController *c = (VideoAppController *)ctx;
    return ![[c videoList] isLoading] && [[c videos] count] == 30;
}

static BOOL predPlayerPlaying(void *ctx) {
    G4VideoPlayer *p = (G4VideoPlayer *)ctx;
    return [p state] == G4VideoStatePlaying
        && [p currentMPlayerTask] != nil
        && [[p currentMPlayerTask] hasFirstFrame];
}

static BOOL predPlayerBuffering(void *ctx) {
    G4VideoPlayer *p = (G4VideoPlayer *)ctx;
    return [p state] == G4VideoStateBuffering;
}

static BOOL predPlayerStopped(void *ctx) {
    G4VideoPlayer *p = (G4VideoPlayer *)ctx;
    return [p state] == G4VideoStateStopped;
}

static BOOL predPausedLongStopped(void *ctx) {
    G4VideoPlayer *p = (G4VideoPlayer *)ctx;
    return [p state] == G4VideoStatePaused && [p isPausedLongStopped];
}

static BOOL predPositionAbove(void *ctx) {
    void **pair = (void **)ctx;
    G4VideoPlayer *p = (G4VideoPlayer *)pair[0];
    double *minPos = (double *)pair[1];
    return [p currentPosition] > *minPos;
}

static BOOL predPlayingID(void *ctx) {
    void **pair = (void **)ctx;
    G4VideoPlayer *p = (G4VideoPlayer *)pair[0];
    NSString *targetID = (NSString *)pair[1];
    return [p state] == G4VideoStatePlaying
        && [[p currentVideoID] isEqualToString:targetID]
        && [p currentMPlayerTask] != nil
        && [[p currentMPlayerTask] hasFirstFrame];
}

static BOOL predStatusContains(void *ctx) {
    void **pair = (void **)ctx;
    VideoAppController *c = (VideoAppController *)pair[0];
    NSString *needle = (NSString *)pair[1];
    NSString *s = [c statusMessage];
    return (s != nil && [s rangeOfString:needle].location != NSNotFound);
}

static BOOL predFSHidden(void *ctx) {
    VideoAppController *c = (VideoAppController *)ctx;
    return [c isFullScreenControlsHidden] && [c isCursorHidden];
}

static BOOL predThumbCached(void *ctx) {
    void **pair = (void **)ctx;
    G4VideoThumbCache *tc = (G4VideoThumbCache *)pair[0];
    NSString *iid = (NSString *)pair[1];
    return [tc cachedImageForID:iid] != nil;
}

static BOOL predThumbQueueDrained(void *ctx) {
    G4VideoThumbCache *tc = (G4VideoThumbCache *)ctx;
    return [tc pendingDecodeCount] == 0;
}

static BOOL isProcessAlive(int pid) {
    if (pid <= 0) {
        return NO;
    }
    if (kill(pid, 0) == 0) {
        return YES;
    }
    return errno != ESRCH;
}

static void writeFlagFile(NSString *path) {
    [[NSFileManager defaultManager] createFileAtPath:path
                                            contents:[NSData dataWithBytes:"1" length:1]
                                          attributes:nil];
}

static void removeFlagFile(NSString *path) {
    [[NSFileManager defaultManager] removeFileAtPath:path handler:nil];
}

static BOOL writeWindowPNG(NSWindow *win, NSString *outPath) {
    NSView *content;
    NSRect bounds;
    NSBitmapImageRep *rep;
    NSData *png;

    if (win == nil || outPath == nil || [outPath length] == 0) {
        return NO;
    }
    content = [win contentView];
    if (content == nil) {
        return NO;
    }
    [win display];
    bounds = [content bounds];
    rep = [content bitmapImageRepForCachingDisplayInRect:bounds];
    if (rep == nil) {
        return NO;
    }
    [content cacheDisplayInRect:bounds toBitmapImageRep:rep];
    png = [rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]];
    if (png == nil || [png length] == 0) {
        return NO;
    }
    return [png writeToFile:outPath atomically:YES];
}

static BOOL noVisibleSiblingsOverlap(NSView *container) {
    NSArray *subs = [container subviews];
    NSUInteger i;
    NSUInteger j;
    NSUInteger count = [subs count];

    for (i = 0; i < count; i++) {
        NSView *a = [subs objectAtIndex:i];
        NSRect ra;
        if ([a isHidden]) {
            continue;
        }
        ra = [a frame];
        for (j = i + 1; j < count; j++) {
            NSView *b = [subs objectAtIndex:j];
            NSRect rb;
            NSRect inter;
            if ([b isHidden]) {
                continue;
            }
            rb = [b frame];
            inter = NSIntersectionRect(ra, rb);
            if (NSWidth(inter) > 1.0 && NSHeight(inter) > 1.0) {
                return NO;
            }
        }
    }
    return YES;
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool;
    NSUserDefaults *defaults;
    NSString *baseURL;
    NSString *logPath;
    NSString *pngPath;
    NSString *closedURL;
    NSString *mplayerPath;
    NSString *tmpDir;
    NSString *cmdLogPath;
    NSString *stallFlagPath;
    NSString *earlyFlagPath;
    G4Api *api;
    G4VideoPlayer *player;
    VideoAppController *ctrl;
    NSDictionary *stats;
    NSArray *reqs;
    NSUInteger i;

    (void)argc;
    (void)argv;
    pool = [[NSAutoreleasePool alloc] init];

    defaults = [NSUserDefaults standardUserDefaults];
    baseURL = [defaults stringForKey:@"BaseURL"];
    logPath = [defaults stringForKey:@"LogPath"];
    pngPath = [defaults stringForKey:@"WindowPNG"];
    closedURL = [defaults stringForKey:@"ClosedURL"];
    mplayerPath = [defaults stringForKey:@"MPlayerPath"];
    tmpDir = [defaults stringForKey:@"TmpDir"];
    if (tmpDir == nil || [tmpDir length] == 0) {
        tmpDir = @"/tmp";
    }

    if (baseURL == nil || [baseURL length] == 0 || mplayerPath == nil || [mplayerPath length] == 0) {
        fprintf(stderr, "Usage: test_video -BaseURL <url> -LogPath <path> -WindowPNG <path> -ClosedURL <url> -MPlayerPath <bin>\n");
        [pool release];
        return 2;
    }

    cmdLogPath = [tmpDir stringByAppendingPathComponent:@"mplayer-cmds.log"];
    stallFlagPath = [tmpDir stringByAppendingPathComponent:@"mplayer-stall.flag"];
    earlyFlagPath = [tmpDir stringByAppendingPathComponent:@"mplayer-early.flag"];
    removeFlagFile(cmdLogPath);
    removeFlagFile(stallFlagPath);
    removeFlagFile(earlyFlagPath);

    setenv("FAKE_MPLAYER_CMD_LOG", [cmdLogPath UTF8String], 1);
    setenv("FAKE_MPLAYER_STALL_FILE", [stallFlagPath UTF8String], 1);
    setenv("FAKE_MPLAYER_EARLY_FILE", [earlyFlagPath UTF8String], 1);

    G4LogInitWithAppName(@"G4 Video", logPath, @"0.5-test", baseURL);
    [NSApplication sharedApplication];
    if ([NSApp respondsToSelector:@selector(setAppearance:)]) {
        id aqua = [NSClassFromString(@"NSAppearance")
            performSelector:@selector(appearanceNamed:)
                 withObject:@"NSAppearanceNameAqua"];
        if (aqua != nil) {
            [NSApp performSelector:@selector(setAppearance:) withObject:aqua];
        }
    }

    /* Start from clean volume default (25) */
    [defaults removeObjectForKey:@"VideoVolume"];

    api = [[G4Api alloc] initWithBaseURL:baseURL];
    [api setListTimeout:10.0];
    [api setPrepareTimeout:10.0];
    [api setStreamTimeout:10.0];

    player = [[G4VideoPlayer alloc] initWithApi:api];
    [player setMPlayerPath:mplayerPath];
    [player setMonitorInterval:0.08];
    [player setActivityInterval:0.20];
    [player setStallTimeout:0.25];
    [player setLongPauseTimeout:0.60];
    [player setQuitTimeout:1.0];

    ctrl = [[VideoAppController alloc] initWithApi:api player:player];
    [ctrl setJumpCoalesceInterval:0.15];
    [ctrl setFullScreenHideDelay:0.20];
    [ctrl setTestPointerOverFSControls:0];
    [ctrl setPerfLogInterval:0.15];
    [[ctrl videoList] setRequestTimeout:10.0];
    [[ctrl thumbCache] setDecodeInterval:0.005];
    [[ctrl thumbCache] setRequestTimeout:10.0];
    [ctrl buildMenus];
    [ctrl buildUI];
    [[ctrl window] makeKeyAndOrderFront:nil];

    /* 1. U7: Layout geometry, brushed metal, PictureView, controls, tooltips, no overlap */
    {
        NSRect wf = [[ctrl window] frame];
        NSRect cb = [[[ctrl window] contentView] bounds];
        NSRect pvFrame = [[ctrl pictureView] frame];
        NSSize minC = [[ctrl window] contentMinSize];

        check(([[ctrl window] styleMask] & NSTexturedBackgroundWindowMask) != 0,
              "U7: window uses brushed metal style");
        check(NSWidth(cb) == 1012.0 && NSHeight(cb) == 540.0,
              "U7: content size is 1012 x 540");
        check(minC.width == 780.0 && minC.height == 480.0,
              "U7: minimum content size is 780 x 480");
        check(NSWidth(wf) <= 1024.0 && NSHeight(wf) <= 768.0,
              "U7: window fits within 1024 x 768");
        check(fabs(NSWidth(pvFrame) - 640.0) <= 4.0 && fabs(NSHeight(pvFrame) - 360.0) <= 2.0,
              "U7: PictureView is 640 x 360 at default size");
        check(![[ctrl pictureView] mouseDownCanMoveWindow],
              "U7: PictureView refuses to move window");
        check([ctrl back10Button] != nil && [ctrl playPauseButton] != nil
              && [ctrl fwd10Button] != nil && [ctrl fullScreenButton] != nil,
              "U7: top bar transport and full-screen buttons created");
        check([[ctrl back10Button] toolTip] != nil
              && [[ctrl playPauseButton] toolTip] != nil
              && [[ctrl fwd10Button] toolTip] != nil
              && [[ctrl fullScreenButton] toolTip] != nil
              && [[ctrl showChannelButton] toolTip] != nil,
              "U7: buttons have tooltips");
        check([ctrl searchField] != nil && [ctrl searchKindControl] != nil,
              "U7: search field and Videos/Channels switch created");
        check([[ctrl searchKindControl] segmentCount] == 2,
              "U7: search switch has 2 segments (Videos | Channels)");
        check([[ctrl volumeSlider] maxValue] == 25.0 && [player volume] == 25.0f,
              "U7: volume slider ends at 25 with default 25");
        check([[ctrl resultsTable] numberOfColumns] == 1,
              "U7: results table uses single custom two-line column");
        check([[[[ctrl resultsTable] tableColumnWithIdentifier:@"item"] dataCell]
                isKindOfClass:[G4VideoItemCell class]],
              "U7: table column uses G4VideoItemCell");
        check(noVisibleSiblingsOverlap([ctrl leftPane]), "U7: left pane has no overlaps");
        check(noVisibleSiblingsOverlap([ctrl rightPane]), "U7: right pane has no overlaps");
        check(noVisibleSiblingsOverlap([[ctrl window] contentView]), "U7: root content has no overlaps");
    }

    /* 2. Search YouTube: no cached key, special chars preserved, late answer discarded, focus rules */
    serverReset(baseURL);
    [ctrl performSearchWithQuery:@"Retro Mac & <Clip> \xC3\xBC"];
    check(waitForCondition(5.0, predVideosLoaded, ctrl), "youtube search populates results");
    check([[ctrl videos] count] == 3, "live and no-duration entries excluded");
    check([[ctrl window] firstResponder] == [ctrl resultsTable],
          "focus moves to list when search text unchanged");
    {
        NSDictionary *first = [[ctrl videos] objectAtIndex:0];
        NSDictionary *second = [[ctrl videos] objectAtIndex:1];
        check([first objectForKey:@"cached"] == nil, "cached key absent from video search");
        check([[second objectForKey:@"title"] rangeOfString:@"<Clips>"].location != NSNotFound,
              "title with <Clips> arrives intact");
    }

    /* If user edits search text while search is in flight, focus must NOT be stolen! */
    serverReset(baseURL);
    serverConfig(baseURL, @"delay_search=0.20");
    [[ctrl window] makeFirstResponder:[ctrl searchField]];
    [ctrl performSearchWithQuery:@"Big Buck"];
    pumpRunLoop(0.04);
    [[ctrl searchField] setStringValue:@"Big Buck edited"];
    check(waitForCondition(3.0, predListDone, ctrl), "delayed search finished");
    check([[ctrl window] firstResponder] != [ctrl resultsTable],
          "focus NOT stolen when search text changed mid-flight");

    /* Late answer of old search must be discarded (U8) */
    serverReset(baseURL);
    serverConfig(baseURL, @"delay_search=0.30");
    [ctrl performSearchWithQuery:@"Big Buck"];
    pumpRunLoop(0.05);
    serverConfig(baseURL, @"delay_search=0.0");
    [ctrl performSearchWithQuery:@"Short Clip"];
    pumpRunLoop(0.45);
    check([[ctrl videos] count] == 1
          && [[[[ctrl videos] objectAtIndex:0] objectForKey:@"id"] isEqualToString:@"VIDdemo0003"],
          "U8: late search answer does not replace newer search");

    /* 3. Double-click -> Preparing... -> POST /api/stream -> FakeMPlayer DO + shm -> Playing */
    serverReset(baseURL);
    [ctrl performSearchWithQuery:@"all_videos_query"];
    check(waitForCondition(5.0, predVideosCount3, ctrl), "search returns all 3 videos");
    [ctrl playRowAtIndex:0]; /* VIDdemo0001: 635 s, 426x240 */
    check([player state] == G4VideoStatePreparing, "starts in Preparing state");
    check([[ctrl statusMessage] rangeOfString:@"Preparing"].location != NSNotFound,
          "status shows Preparing before first picture");
    check(waitForCondition(5.0, predPlayerPlaying, player),
          "FakeMPlayer connects via DO+shm and renders first frame");
    check([[player currentVideoID] isEqualToString:@"VIDdemo0001"], "playing VIDdemo0001");
    check([[ctrl pictureView] renderCount] >= 1, "PictureView rendered frame");
    check([[[ctrl nowTitleField] stringValue] isEqualToString:@"Big Buck Bunny 240p Demo"],
          "LCD title shows playing video title");
    check([[[ctrl nowSubField] stringValue] rangeOfString:@"Blender Foundation - Playing"].location != NSNotFound,
          "LCD subtitle shows channel and Playing");
    check([[[ctrl detailTitleField] stringValue] isEqualToString:@"Big Buck Bunny 240p Demo"],
          "detail area shows title below picture");
    check([[ctrl showChannelButton] isEnabled],
          "Show Channel button enabled when channel_id present");

    /* Wait for ANS_TIME_POSITION and perf log tick */
    {
        double minP = 0.1;
        void *pair[2] = { player, &minP };
        check(waitForCondition(3.0, predPositionAbove, pair),
              "ANS_TIME_POSITION updates currentPosition");
        pumpRunLoop(0.22);
    }

    /* 4. U8: Browse Show More, switch Videos/Channels, open channel, Back (list & scroll),
     *    unplayable >3h video, Show Channel button — ALL while VIDdemo0001 keeps playing! */
    {
        int playingPid = [[player currentMPlayerTask] processIdentifier];

        /* Paginated search + Show More dedup + M3 thumbnails (1 batch per page) */
        serverReset(baseURL);
        [[ctrl thumbCache] resetStats];
        [ctrl performSearchWithQuery:@"paged_videos" channels:NO];
        check(waitForCondition(5.0, predVideosCount20, ctrl), "U8: paged search loads 20 items");
        check([[ctrl videoList] hasMore], "U8: hasMore is YES on page 1");
        check([[ctrl resultsTable] numberOfRows] == 21, "U8: 21st row is Show More");
        {
            void *p1[2] = { [ctrl thumbCache], @"VIDpage0020" };
            NSImage *im;
            check(waitForCondition(5.0, predThumbCached, p1),
                  "M3: page 1 video thumbnails fetched and decoded lazily");
            check([[ctrl thumbCache] requestCount] == 1,
                  "M3: page 1 fetched all 20 video thumbs in ONE /api/thumbs request");
            im = [[ctrl thumbCache] cachedImageForID:@"VIDpage0001"];
            check(im != nil && [im size].width == 48.0 && [im size].height == 36.0,
                  "M3: cached video thumbnail is pre-scaled to 48x36");
        }
        [ctrl activateRowAtIndex:20];
        check(waitForCondition(5.0, predVideosCount25, ctrl),
              "U8: Show More appends page 2 and drops duplicate VIDpage0001");
        check(![[ctrl videoList] hasMore], "U8: hasMore becomes NO on last page");
        {
            void *p2[2] = { [ctrl thumbCache], @"VIDpage0025" };
            check(waitForCondition(5.0, predThumbCached, p2),
                  "M3: Show More fetches thumbnails for newly appended page");
            check([[ctrl thumbCache] requestCount] == 2,
                  "M3: Show More sent exactly ONE extra /api/thumbs request");
        }

        /* S1: starting a new search clears old items/hasMore and table immediately */
        serverConfig(baseURL, @"delay_search=0.25");
        [[ctrl searchField] setStringValue:@"computerphile"];
        [[ctrl searchKindControl] setSelectedSegment:1];
        [ctrl searchKindChanged:[ctrl searchKindControl]];
        check([[ctrl videoList] itemCount] == 0 && ![[ctrl videoList] hasMore]
              && [[ctrl resultsTable] numberOfRows] == 0,
              "S1: searchWithQuery clears old items, hasMore, and table immediately");
        serverConfig(baseURL, @"delay_search=0.0");
        check(waitForCondition(5.0, predVideosLoaded, ctrl), "U8: channel search returns results");
        check([[ctrl videoList] isShowingChannels], "U8: list is in channel search mode");

        /* S1: opening a channel saves Back snapshot then clears items/hasMore immediately */
        [[ctrl resultsTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:0]
                         byExtendingSelection:NO];
        serverConfig(baseURL, @"delay_channel=0.25");
        [ctrl activateSelectedRow:nil];
        check([[ctrl videoList] isInChannel] && [[ctrl videoList] canGoBack],
              "S1: opening channel immediately enables Back");
        check([[ctrl videoList] itemCount] == 0 && ![[ctrl videoList] hasMore]
              && [[ctrl resultsTable] numberOfRows] == 0,
              "S1: openChannelID clears old channel-search rows immediately");
        /* Back mid-flight cancels in-flight channel load and restores saved list! */
        [ctrl goBack:nil];
        check([[ctrl videoList] isShowingChannels] && [[ctrl videoList] itemCount] > 0,
              "S1: Back restores saved channel search list after immediate clear");
        serverConfig(baseURL, @"delay_channel=0.0");
        pumpRunLoop(0.30);
        check([[ctrl videoList] isShowingChannels],
              "S1: cancelled channel response does not overwrite Back list");

        /* Now open Computerphile channel cleanly */
        {
            void *cp[2] = { [ctrl thumbCache], @"UCdemoComputerphile00001" };
            NSImage *av;
            check(waitForCondition(5.0, predThumbCached, cp),
                  "M3: channel search fetched and decoded channel avatars");
            av = [[ctrl thumbCache] cachedImageForID:@"UCdemoComputerphile00001"];
            check(av != nil && [av size].width == 36.0 && [av size].height == 36.0,
                  "M3: cached channel avatar is pre-scaled 36x36 square");
        }
        [[ctrl resultsTable] selectRowIndexes:[NSIndexSet indexSetWithIndex:0]
                         byExtendingSelection:NO];
        [ctrl activateSelectedRow:nil];
        check(waitForCondition(5.0, predVideosCount30, ctrl),
              "U8: opening Computerphile channel loads 30 videos");
        {
            void *cpv[2] = { [ctrl thumbCache], @"VIDcp000001" };
            check(waitForCondition(5.0, predThumbCached, cpv),
                  "M3: channel video thumbnails decoded before PNG snapshot");
            waitForCondition(2.0, predThumbQueueDrained, [ctrl thumbCache]);
        }
        check([[ctrl videoList] isInChannel] && [[ctrl videoList] canGoBack],
              "U8: channel header and Back enabled");
        check([[[ctrl channelTitleField] stringValue] isEqualToString:@"Computerphile"],
              "U8: channel header displays Computerphile");
        check(![[ctrl channelHeaderBar] isHidden], "U8: channel header visible");
        check(noVisibleSiblingsOverlap([ctrl leftPane]),
              "U7: left pane with channel header has no overlaps");

        /* Render window PNGs at 1012x540 and 780x480 while playing + viewing channel (U7) */
        check(writeWindowPNG([ctrl window], pngPath), "U7: render 1012x540 video window PNG");
        {
            NSString *pngDir = [pngPath stringByDeletingLastPathComponent];
            NSString *minPng = [pngDir stringByAppendingPathComponent:@"video-window-min.png"];
            NSRect origFrame = [[ctrl window] frame];
            [[ctrl window] setContentSize:NSMakeSize(780.0, 480.0)];
            pumpRunLoop(0.05);
            check(noVisibleSiblingsOverlap([ctrl leftPane])
                  && noVisibleSiblingsOverlap([ctrl rightPane])
                  && noVisibleSiblingsOverlap([[ctrl window] contentView]),
                  "U7: no overlaps at minimum 780x480 size");
            check(writeWindowPNG([ctrl window], minPng), "U7: render 780x480 video window PNG");
            [[ctrl window] setFrame:origFrame display:YES];
        }

        /* Row 2 in Computerphile is 4-hour video (playable=NO): must refuse without stopping playback */
        [ctrl activateRowAtIndex:2];
        check([[ctrl statusMessage] rangeOfString:@"3 hours"].location != NSNotFound,
              "U8: unplayable >3h row refuses playback with clear message");
        check(isProcessAlive(playingPid) && [[player currentVideoID] isEqualToString:@"VIDdemo0001"],
              "U8: unplayable row click leaves playing video untouched");

        /* Back button restores channel search list and selection with ZERO new thumb fetches */
        {
            NSInteger reqsBeforeBack = [[ctrl thumbCache] requestCount];
            [ctrl goBack:nil];
            check([[ctrl videoList] isShowingChannels] && ![[ctrl videoList] isInChannel],
                  "U8: Back restores previous channel search mode");
            check([[ctrl resultsTable] selectedRow] == 0, "U8: Back restores selected row");
            check([[ctrl thumbCache] requestCount] == reqsBeforeBack,
                  "M3: Back reuses cached channel avatars with zero network requests");
        }

        /* Show Channel button opens Blender Foundation channel for playing video */
        [ctrl showChannelClicked:nil];
        check(waitForCondition(5.0, predVideosLoaded, ctrl),
              "U8: Show Channel button opens playing video's channel");
        check([[[ctrl videoList] channelID] isEqualToString:@"UCdemoBlender00000000001"],
              "U8: Show Channel opened Blender Foundation");

        /* Playing video kept playing uninterrupted through ALL navigation! */
        check(isProcessAlive(playingPid) && [player state] == G4VideoStatePlaying
              && [[player currentVideoID] isEqualToString:@"VIDdemo0001"],
              "U8: playing video continued uninterrupted through search/channel/Show More/Back");
    }

    /* 5. U9: Five quick Right-Arrow presses cause ONE stream request at +50 s! */
    {
        unichar rightCh = NSRightArrowFunctionKey;
        NSString *rightStr = [NSString stringWithCharacters:&rightCh length:1];
        double basePos;
        int streamReqsBefore = 0;
        int streamReqsAfter = 0;
        double sentStart = -1.0;

        serverReset(baseURL);
        [[ctrl window] makeFirstResponder:[ctrl resultsTable]];
        basePos = [player currentPosition];
        for (i = 0; i < 5; i++) {
            BOOL handled = [ctrl handleKeyEvent:makeKeyEvent(rightStr, 0, [ctrl window])];
            check(handled, "U9: Right arrow handled when not typing");
        }
        /* Wait for coalesced jump timer (0.15 s) + stream start */
        pumpRunLoop(0.35);
        check(waitForCondition(5.0, predPlayerPlaying, player),
              "U9: coalesced jump resumed playback");

        stats = serverStats(baseURL);
        reqs = [stats objectForKey:@"requests"];
        for (i = 0; i < [reqs count]; i++) {
            NSDictionary *r = [reqs objectAtIndex:i];
            if ([[r objectForKey:@"path"] isEqualToString:@"/api/stream"]) {
                NSString *b = [r objectForKey:@"body"];
                NSRange sr = [b rangeOfString:@"start="];
                streamReqsAfter += 1;
                if (sr.length > 0) {
                    sentStart = [[b substringFromIndex:NSMaxRange(sr)] doubleValue];
                }
            }
        }
        check(streamReqsAfter - streamReqsBefore == 1,
              "U9: 5 quick Right-Arrow presses caused exactly ONE POST /api/stream");
        check(fabs(sentStart - (basePos + 50.0)) < 2.0,
              "U9: coalesced jump target is at +50 s");
    }

    /* 6. U9: Keys while typing go to text; Cmd-Up/Down volume; F / Cmd-Return / Esc full screen */
    {
        unichar leftCh = NSLeftArrowFunctionKey;
        unichar rightCh = NSRightArrowFunctionKey;
        unichar upCh = NSUpArrowFunctionKey;
        unichar downCh = NSDownArrowFunctionKey;
        NSString *leftStr = [NSString stringWithCharacters:&leftCh length:1];
        NSString *rightStr = [NSString stringWithCharacters:&rightCh length:1];
        NSString *upStr = [NSString stringWithCharacters:&upCh length:1];
        NSString *downStr = [NSString stringWithCharacters:&downCh length:1];
        float volBefore;

        /* Focus search field so firstResponder is NSText field editor */
        [ctrl focusSearch:nil];
        check([[[ctrl window] firstResponder] isKindOfClass:[NSText class]],
              "U9: Cmd-F focuses search field text editor");
        check(![ctrl handleKeyEvent:makeKeyEvent(@" ", 0, [ctrl window])],
              "U9: Space goes to search text while typing");
        check(![ctrl handleKeyEvent:makeKeyEvent(@"f", 0, [ctrl window])],
              "U9: f goes to search text while typing");
        check(![ctrl handleKeyEvent:makeKeyEvent(leftStr, 0, [ctrl window])],
              "U9: Left arrow goes to search text while typing");
        check(![ctrl handleKeyEvent:makeKeyEvent(rightStr, 0, [ctrl window])],
              "U9: Right arrow goes to search text while typing");

        /* Cmd-Down / Cmd-Up work even while typing */
        volBefore = [player volume];
        check([ctrl handleKeyEvent:makeKeyEvent(downStr, NSCommandKeyMask, [ctrl window])],
              "U9: Cmd-Down lowers volume");
        check([player volume] < volBefore, "U9: volume decreased");
        check([ctrl handleKeyEvent:makeKeyEvent(upStr, NSCommandKeyMask, [ctrl window])],
              "U9: Cmd-Up raises volume");
        check(fabs([player volume] - volBefore) < 0.01f, "U9: volume restored");

        /* Return focus to table -> F enters full screen, Up/Down adjust volume in FS, Esc exits */
        [[ctrl window] makeFirstResponder:[ctrl resultsTable]];
        check([ctrl handleKeyEvent:makeKeyEvent(@"f", 0, [ctrl window])],
              "U9: F toggles into full screen");
        check([ctrl isFullScreen], "U9: full screen active");
        {
            NSRect pvFS = [[ctrl pictureView] frame];
            NSRect barFS = [[ctrl fsControlBar] frame];
            NSRect inter = NSIntersectionRect(pvFS, barFS);
            NSString *pngDir = [pngPath stringByDeletingLastPathComponent];
            NSString *fsPng = [pngDir stringByAppendingPathComponent:@"video-window-fs.png"];
            NSInteger drawsBefore = [[ctrl pictureView] drawRectFrameCount];

            check(NSHeight(barFS) == 56.0, "U7: full-screen control strip is 56 pt");
            check(NSMinY(pvFS) == 56.0, "U7: full-screen picture starts 56 pt above bottom");
            check(NSWidth(inter) <= 0.0 || NSHeight(inter) <= 0.0,
                  "U7: full-screen controls never overlap picture");
            check(noVisibleSiblingsOverlap([ctrl fsControlBar]),
                  "U7: full-screen bar controls do not overlap");
            check(writeWindowPNG([ctrl fullScreenWindow], fsPng),
                  "U7: render full-screen PNG");
            check([[ctrl pictureView] drawRectFrameCount] > drawsBefore,
                  "U7: full-screen PNG rendered PictureView frame");
        }

        /* Minor: FS controls do NOT hide while dragging progress, dragging volume,
         * or while pointer is over the control bar. */
        [[ctrl fsSeekSlider] setTrackingForTest:YES];
        pumpRunLoop(0.30);
        check(![ctrl isFullScreenControlsHidden] && ![ctrl isCursorHidden],
              "Minor: FS controls stay visible during seek slider drag");
        [[ctrl fsSeekSlider] setTrackingForTest:NO];

        [[ctrl fsVolumeSlider] setTrackingForTest:YES];
        pumpRunLoop(0.30);
        check(![ctrl isFullScreenControlsHidden] && ![ctrl isCursorHidden],
              "Minor: FS controls stay visible during volume slider drag");
        [[ctrl fsVolumeSlider] setTrackingForTest:NO];

        [ctrl setTestPointerOverFSControls:1];
        pumpRunLoop(0.30);
        check(![ctrl isFullScreenControlsHidden] && ![ctrl isCursorHidden],
              "Minor: FS controls stay visible while pointer is over controls");
        [ctrl setTestPointerOverFSControls:0];

        /* Auto-hide full screen controls & cursor after delay, then mouse movement restores */
        check(waitForCondition(1.5, predFSHidden, ctrl),
              "U9: full-screen controls and cursor auto-hide after idle delay");
        [ctrl fullScreenWindowDidDetectMouseActivity:[ctrl fullScreenWindow]];
        check(![ctrl isFullScreenControlsHidden] && ![ctrl isCursorHidden],
              "U9: mouse movement restores full-screen controls and cursor");

        /* Plain Up/Down arrows change volume in full screen */
        volBefore = [player volume];
        check([ctrl handleKeyEvent:makeKeyEvent(downStr, 0, [ctrl fullScreenWindow])],
              "U9: Down arrow adjusts volume in full screen");
        check([player volume] < volBefore, "U9: FS volume decreased");

        /* Clicking the full-screen exit button itself exits cleanly (autoreleased window) */
        {
            NSAutoreleasePool *clickPool = [[NSAutoreleasePool alloc] init];
            [[ctrl fsExitButton] performClick:nil];
            check(![ctrl isFullScreen] && [ctrl fullScreenWindow] == nil,
                  "clicking fsExitButton exits full screen safely");
            [clickPool release];
        }
        check(![ctrl isFullScreen] && ![ctrl isCursorHidden],
              "autorelease pool drain after fsExitButton click succeeds");

        /* Re-enter full screen and verify Esc exits */
        check([ctrl handleKeyEvent:makeKeyEvent(@"f", 0, [ctrl window])],
              "U9: F re-enters full screen for Esc test");
        check([ctrl handleKeyEvent:makeKeyEvent(@"\x1b", 0, [ctrl fullScreenWindow])],
              "U9: Esc exits full screen");
        check(![ctrl isFullScreen] && ![ctrl isCursorHidden],
              "U9: exited full screen with cursor visible");
    }

    /* 6b. Minor: playing marker cleared when a video ends in full screen */
    {
        id cellVal;

        serverReset(baseURL);
        [ctrl performSearchWithQuery:@"all_videos_query" channels:NO];
        check(waitForCondition(5.0, predVideosCount3, ctrl), "Minor: loaded 3 videos for FS end test");
        [ctrl playRowAtIndex:0];
        check(waitForCondition(5.0, predPlayerPlaying, player), "Minor: row 0 playing before FS");
        [ctrl enterFullScreen];
        [ctrl resetRedrawCounters];
        [player stop];
        check([ctrl rowRedrawCount] == 0,
              "Minor: stopping in full screen does not redraw hidden window table");
        [ctrl exitFullScreen];
        check([ctrl rowRedrawCount] == 1,
              "Minor: exiting full screen redraws former playing row to clear marker");
        cellVal = [(id)ctrl tableView:[ctrl resultsTable]
            objectValueForTableColumn:[[ctrl resultsTable] tableColumnWithIdentifier:@"item"]
                                  row:0];
        check(![[cellVal objectForKey:@"isPlaying"] boolValue],
              "Minor: playing marker is cleared after video ends in full screen");

        /* Minor: selected row in unfocused list draws dark readable text (not white-on-gray) */
        {
            NSTableView *tv = [ctrl resultsTable];
            NSRect rowRect;
            NSBitmapImageRep *rep;
            NSInteger x;
            NSInteger y;
            NSInteger darkPixels = 0;

            [ctrl focusSearch:nil];
            [tv selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            {
                void *v0[2] = { [ctrl thumbCache], @"VIDdemo0001" };
                check(waitForCondition(5.0, predThumbCached, v0),
                      "M3: VIDdemo0001 thumbnail cached for orientation check");
            }
            rowRect = [tv rectOfRow:0];
            rep = [tv bitmapImageRepForCachingDisplayInRect:rowRect];
            [tv cacheDisplayInRect:rowRect toBitmapImageRep:rep];
            for (y = 5; y < 20 && y < [rep pixelsHigh]; y++) {
                for (x = 70; x < 210 && x < [rep pixelsWide]; x++) {
                    NSColor *c = [rep colorAtX:x y:y];
                    if (c != nil && [c brightnessComponent] < 0.35) {
                        darkPixels += 1;
                    }
                }
            }
            check(darkPixels > 20,
                  "Minor: selected row in unfocused list renders dark readable text");

            /* M3: verify thumbnail rendered right-side-up in flipped NSTableView
             * (top half red, bottom half blue) and corrupt JPEG returns nil safely. */
            {
                NSInteger scale = ([rep pixelsWide] > (NSInteger)NSWidth(rowRect) + 10) ? 2 : 1;
                NSColor *topC = [rep colorAtX:(40 * scale) y:(10 * scale)];
                NSColor *botC = [rep colorAtX:(40 * scale) y:(30 * scale)];
                NSData *corrupt = [NSData dataWithBytes:"not-a-jpeg" length:10];
                check(topC != nil && [topC redComponent] > [topC blueComponent] + 0.3,
                      "M3: thumbnail top half is red (right-side-up in flipped NSTableView)");
                check(botC != nil && [botC blueComponent] > [botC redComponent] + 0.3,
                      "M3: thumbnail bottom half is blue (right-side-up in flipped NSTableView)");
                check(G4VideoMakeScaledThumbnail(corrupt, NSMakeSize(48.0, 36.0), NO) == nil,
                      "M3: corrupt JPEG returns nil safely without raising");
            }
        }

        /* M3: verify paused thumb decoding in full screen and zero extra decodes on position update */
        {
            NSInteger decBefore = [[ctrl thumbCache] decodeCount];
            [ctrl videoPlayer:player didUpdatePosition:20.0 duration:635.0];
            check([[ctrl thumbCache] decodeCount] == decBefore,
                  "M3: position update triggers zero thumbnail decodes");
            [ctrl enterFullScreen];
            check([[ctrl thumbCache] isPaused], "M3: thumb cache pauses in full screen");
            [ctrl exitFullScreen];
            check(![[ctrl thumbCache] isPaused], "M3: thumb cache resumes on exit full screen");
        }

        /* Restart row 0 for subsequent tests */
        [ctrl playRowAtIndex:0];
        check(waitForCondition(5.0, predPlayerPlaying, player), "Minor: restarted row 0");
    }

    /* 7. U10: Minimal redraw counters on position updates & state changes */
    {
        serverReset(baseURL);
        [ctrl performSearchWithQuery:@"all_videos_query" channels:NO];
        check(waitForCondition(5.0, predVideosCount3, ctrl), "U10: 3 videos loaded");
        [[ctrl window] display];

        [ctrl resetRedrawCounters];
        [G4VideoItemCell resetDrawCount];

        /* Same-second position update -> zero text sets, zero table/row redraws! */
        [ctrl videoPlayer:player didUpdatePosition:12.1 duration:635.0];
        [ctrl resetRedrawCounters];
        [G4VideoItemCell resetDrawCount];
        [ctrl videoPlayer:player didUpdatePosition:12.2 duration:635.0];
        check([ctrl textSetCount] == 0,
              "U10: unchanged-second position update sets no text");
        check([ctrl tableReloadCount] == 0 && [ctrl rowRedrawCount] == 0
              && [G4VideoItemCell drawCount] == 0,
              "U10: position update redraws no table rows");

        /* Next-second position update -> still zero table/row redraws! */
        [ctrl videoPlayer:player didUpdatePosition:13.0 duration:635.0];
        check([ctrl tableReloadCount] == 0 && [ctrl rowRedrawCount] == 0
              && [G4VideoItemCell drawCount] == 0,
              "U10: advancing second redraws no table rows");
        check([ctrl textSetCount] == 2,
              "U10: advancing second updates only elapsed and remaining labels");

        /* State change (switching playing video) redraws at most 2 rows, never full reloadData */
        [ctrl resetRedrawCounters];
        [ctrl playRowAtIndex:1];
        check([ctrl tableReloadCount] == 0,
              "U10: playing-video state change never reloads whole table");
        check([ctrl rowRedrawCount] <= 2,
              "U10: playing-video state change redraws at most 2 affected rows");
        check(waitForCondition(5.0, predPlayerPlaying, player), "U10: second video playing");
    }

    /* 8. U11: Deliberately raising cell draws empty row, logs once, window stays visible */
    {
        NSTableColumn *col = [[ctrl resultsTable] tableColumnWithIdentifier:@"item"];
        G4VideoItemCell *cell = (G4VideoItemCell *)[col dataCell];
        NSTableView *tv = [ctrl resultsTable];
        NSRect tb = [tv bounds];
        NSBitmapImageRep *rep1;
        NSBitmapImageRep *rep2;

        [G4VideoItemCell resetExceptionLogState];
        [cell setRaiseForTest:YES];
        rep1 = [tv bitmapImageRepForCachingDisplayInRect:tb];
        [tv cacheDisplayInRect:tb toBitmapImageRep:rep1];
        rep2 = [tv bitmapImageRepForCachingDisplayInRect:tb];
        [tv cacheDisplayInRect:tb toBitmapImageRep:rep2];
        check([G4VideoItemCell exceptionLogCount] == 1,
              "U11: raising cell caught and logged exactly once across multiple draws");
        check([[ctrl window] isVisible],
              "U11: window remains visible after cell drawing exception");
        [cell setRaiseForTest:NO];
    }

    /* 9. Jump via seek slider: drag previews without restarting, release jumps */
    {
        int oldPid = [[player currentMPlayerTask] processIdentifier];
        [[ctrl seekSlider] setTrackingForTest:YES];
        [[ctrl seekSlider] setDoubleValue:123.0];
        [ctrl seekSliderChanged:[ctrl seekSlider]];
        check([[[ctrl elapsedField] stringValue] isEqualToString:@"2:03"],
              "dragging seek slider previews elapsed time");
        check([[player currentMPlayerTask] processIdentifier] == oldPid,
              "dragging seek slider does not restart MPlayer before release");
        [[ctrl seekSlider] setTrackingForTest:NO];
        [ctrl seekSliderReleased:[ctrl seekSlider]];
        check(waitForCondition(5.0, predPlayerPlaying, player),
              "releasing seek slider starts new MPlayer at target time");
        check(!isProcessAlive(oldPid), "old MPlayer terminated after jump");
        check([player streamStart] == 120.0, "streamStart matches server real start 120.0");
    }

    /* 10. Pause, volume while paused, long pause, stall, early end (core P9 checks) */
    {
        [ctrl handleSpaceKey];
        check([player state] == G4VideoStatePaused, "Space pauses playback");
        /* A slow machine may still deliver a query queued before the pause. */
        pumpRunLoop(0.12);
        removeFlagFile(cmdLogPath);
        pumpRunLoop(0.16);
        [[ctrl volumeSlider] setDoubleValue:15.0];
        [ctrl volumeSliderChanged:[ctrl volumeSlider]];
        pumpRunLoop(0.06);
        {
            NSString *cmds = [NSString stringWithContentsOfFile:cmdLogPath
                                                       encoding:NSUTF8StringEncoding
                                                          error:NULL];
            check(cmds != nil && [cmds rangeOfString:@"get_time_pos"].location == NSNotFound,
                  "no get_time_pos sent while paused");
            check(cmds != nil && [cmds rangeOfString:@"pausing_keep_force volume 15 1"].location != NSNotFound,
                  "volume while paused sends pausing_keep_force volume 15 1");
        }
        check([defaults floatForKey:@"VideoVolume"] == 15.0f,
              "volume remembered in NSUserDefaults");

        /* Resume before long pause, then test long pause */
        [ctrl handleSpaceKey];
        check([player state] == G4VideoStatePlaying, "Space resumes playback");
        pumpRunLoop(0.25);
        check([player activityWakeCount] >= 2, "UpdateSystemActivity fires while playing");

        {
            int pausedPid = [[player currentMPlayerTask] processIdentifier];
            double posBeforePause = [player currentPosition];
            [ctrl handleSpaceKey];
            check(waitForCondition(2.0, predPausedLongStopped, player),
                  "long pause ends MPlayer after timeout");
            check(!isProcessAlive(pausedPid), "MPlayer process ended on long pause");
            check([player savedResumePosition] >= posBeforePause - 0.1,
                  "long pause remembered playback position");
            [ctrl handleSpaceKey];
            check(waitForCondition(5.0, predPlayerPlaying, player),
                  "Play after long pause restarts MPlayer");
        }
    }

    /* Stall & recovery */
    {
        writeFlagFile(stallFlagPath);
        check(waitForCondition(2.0, predPlayerBuffering, player),
              "stall transitions to Loading more state");
        removeFlagFile(stallFlagPath);
        check(waitForCondition(2.0, predPlayerPlaying, player),
              "resuming frames returns to Playing state");
    }

    /* Early end restarts once then errors */
    {
        writeFlagFile(earlyFlagPath);
        [ctrl playRowAtIndex:0];
        check(waitForCondition(6.0, predPlayerStopped, player),
              "repeated early end stops playback");
        check([player restartCount] == 1, "early end restarted once");
        removeFlagFile(earlyFlagPath);
    }

    /* New choice while preparing & late POST /api/stream answer discarded */
    {
        serverReset(baseURL);
        serverConfig(baseURL, @"delay_stream=0.35");
        [ctrl playRowAtIndex:0]; /* VIDdemo0001 (slow prepare) */
        pumpRunLoop(0.06);
        serverConfig(baseURL, @"delay_stream=0.0");
        [ctrl playRowAtIndex:2]; /* VIDdemo0003 (replaces immediately) */
        {
            void *pair[2] = { player, @"VIDdemo0003" };
            check(waitForCondition(5.0, predPlayingID, pair),
                  "new choice while preparing plays VIDdemo0003");
        }
        pumpRunLoop(0.45);
        check([[player currentVideoID] isEqualToString:@"VIDdemo0003"],
              "late POST /api/stream answer never replaces newer choice");
    }

    /* Error triggers (including 3 hours!) + plain 503 + stopped server */
    {
        const char *triggerIDs[] = {
            "ERRnotavail", "ERRvidlogin", "ERRvidlong0", "ERRvidlive0",
            "ERRpaused00", "ERRoffline0", "ERRytchange", "ERRinternal"
        };
        const char *expectedWords[] = {
            "not available", "needs a login", "3 hours", "Live streams",
            "paused", "cannot reach", "g4-update", "internal error"
        };
        int count = (int)(sizeof(triggerIDs) / sizeof(triggerIDs[0]));
        int idx;

        serverReset(baseURL);
        for (idx = 0; idx < count; idx++) {
            NSString *tid = [NSString stringWithUTF8String:triggerIDs[idx]];
            NSString *word = [NSString stringWithUTF8String:expectedWords[idx]];
            NSDictionary *fakeVid = [NSDictionary dictionaryWithObjectsAndKeys:
                tid, @"id", @"Trigger Video", @"title", nil];
            void *pair[2];

            [player playVideo:fakeVid];
            check(waitForCondition(3.0, predPlayerStopped, player), triggerIDs[idx]);
            pair[0] = ctrl;
            pair[1] = word;
            check(waitForCondition(1.0, predStatusContains, pair), expectedWords[idx]);
        }
    }

    serverReset(baseURL);
    serverConfig(baseURL, @"mode=plain_503");
    [ctrl performSearchWithQuery:@"test503" channels:NO];
    {
        void *pair[2] = { ctrl, @"503" };
        check(waitForCondition(3.0, predStatusContains, pair),
              "plain-text 503 shows clear status message");
    }
    serverReset(baseURL);

    if (closedURL != nil && [closedURL length] > 0) {
        [api setBaseURL:closedURL];
        [ctrl performSearchWithQuery:@"stopped_server_query" channels:NO];
        {
            void *pair[2] = { ctrl, @"does not answer" };
            check(waitForCondition(4.0, predStatusContains, pair),
                  "stopped server shows clear unreachable message");
        }
        [api setBaseURL:baseURL];
    }

    /* 11. Stop cleans up MPlayer */
    {
        int finalPid;
        [ctrl performSearchWithQuery:@"all_videos_query" channels:NO];
        check(waitForCondition(5.0, predVideosCount3, ctrl), "reloaded for stop check");
        [ctrl playRowAtIndex:0];
        check(waitForCondition(5.0, predPlayerPlaying, player), "restarted before stop check");
        finalPid = [[player currentMPlayerTask] processIdentifier];
        [player stop];
        check(!isProcessAlive(finalPid), "no MPlayer remains after stop");
    }

    /* 11b. Remote IPC command validation (ignores invalid/spoofed commands) */
    {
        BOOL handled;

        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_play", @"action", @"Bach", @"query", nil]];
        check(!handled, "G4 Video ignores non-video_search action");
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"video_search", @"action", @"ok", @"query", @"bad", @"extra", nil]];
        check(!handled, "G4 Video ignores extra keys");
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"video_search", @"action", @"   ", @"query", nil]];
        check(!handled, "G4 Video ignores blank query");
        handled = [ctrl handleRemoteCommandDictionary:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"video_search", @"action", @"Retro Mac", @"query", nil]];
        check(handled, "G4 Video accepts valid video_search command");
        /* this query has a different number of results in the fake server */
        check(waitForCondition(5.0, predVideosCount3, ctrl)
              || ([[ctrl videos] count] > 0 && ![[ctrl videoList] isLoading]),
              "valid video_search populates video results");
    }

    /* 12. U17: Log contains perf measurement line + IDs and NO titles or search texts */
    {
        NSString *logText = [NSString stringWithContentsOfFile:logPath
                                                      encoding:NSUTF8StringEncoding
                                                         error:NULL];
        check(logText != nil && [logText length] > 0, "G4Video.log written");
        check([logText rangeOfString:@"=== G4 Video"].location != NSNotFound,
              "log header names G4 Video");
        check([logText rangeOfString:@"perf idle="].location != NSNotFound
              && [logText rangeOfString:@"draw_ms="].location != NSNotFound
              && [logText rangeOfString:@"pic="].location != NSNotFound,
              "U17: 30s perf measurement line logged");
        check([logText rangeOfString:@"VIDdemo0001"].location != NSNotFound,
              "log contains video ID");
        check([logText rangeOfString:@"Big Buck Bunny"].location == NSNotFound,
              "U17: log contains no video titles");
        check([logText rangeOfString:@"Retro Mac"].location == NSNotFound,
              "U17: log contains no search text");
        check([logText rangeOfString:@"computerphile"].location == NSNotFound,
              "U17: log contains no channel search text");
        check([logText rangeOfString:@"stopped_server_query"].location == NSNotFound,
              "U17: log contains no search query text");
    }

    /* 13. S7 & S8: On-demand MPlayer search order, prompt, async install, error, cancel */
    {
        NSString *supportDir = [tmpDir stringByAppendingPathComponent:@"MPSupportTest"];
        NSString *installedBin = [supportDir stringByAppendingPathComponent:
            @"mplayer.app/Contents/MacOS/mplayer"];
        NSString *okScript = [tmpDir stringByAppendingPathComponent:@"fake_get_ok.sh"];
        NSString *errScript = [tmpDir stringByAppendingPathComponent:@"fake_get_err.sh"];
        NSString *slowScript = [tmpDir stringByAppendingPathComponent:@"fake_get_slow.sh"];
        NSString *savedOverride = [[defaults stringForKey:@"MPlayerPath"] copy];

        /* S8: When MPlayer is already set/bundled, controller never prompts */
        check([ctrl hasUsableMPlayer], "S8: existing MPlayer detected as usable");
        check([ctrl mplayerPromptCount] == 0, "S8: zero prompts when MPlayer already present");

        /* Ignore CLI -MPlayerPath override and point MPlayerSupportDir to empty test dir */
        [MPlayerTask setIgnoreDefaultsMPlayerPath:YES];
        [defaults setObject:supportDir forKey:@"MPlayerSupportDir"];
        [player setMPlayerPath:nil];
        check(![ctrl hasUsableMPlayer], "S7: missing MPlayer detected when override & support empty");
        check([MPlayerTask defaultMPlayerPath] == nil, "S7: defaultMPlayerPath nil when missing");

        /* "Not Now" declines cleanly without installing */
        [ctrl setTestMPlayerPromptChoice:0];
        [ctrl playRowAtIndex:0];
        check([ctrl mplayerPromptCount] == 1, "S7: playing without MPlayer prompts user");
        check(![ctrl isGettingMPlayer], "S7: Not Now does not start download");

        /* Write imitation helper scripts for error, cancel, and success */
        [[NSString stringWithFormat:
            @"#!/bin/sh\n"
            @"echo 'STAGE downloading'\n"
            @"echo 'ERROR PI_UNREACHABLE Could not reach the Raspberry Pi.'\n"
            @"exit 1\n"]
            writeToFile:errScript atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [[NSString stringWithFormat:
            @"#!/bin/sh\n"
            @"echo 'STAGE downloading'\n"
            @"sleep 5 &\n"
            @"wait $!\n"
            @"exit 1\n"]
            writeToFile:slowScript atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [[NSString stringWithFormat:
            @"#!/bin/sh\n"
            @"dest=\"$2\"\n"
            @"echo 'STAGE downloading'\n"
            @"echo 'STAGE verifying'\n"
            @"mkdir -p \"$dest/mplayer.app/Contents/MacOS\"\n"
            @"cp \"%@\" \"$dest/mplayer.app/Contents/MacOS/mplayer\"\n"
            @"chmod 0755 \"$dest/mplayer.app/Contents/MacOS/mplayer\"\n"
            @"echo \"OK $dest/mplayer.app/Contents/MacOS/mplayer\"\n"
            @"exit 0\n",
            mplayerPath]
            writeToFile:okScript atomically:YES encoding:NSUTF8StringEncoding error:NULL];

        /* Error scenario (Pi unreachable) */
        [defaults setObject:errScript forKey:@"GetMPlayerScript"];
        [ctrl setTestMPlayerPromptChoice:1];
        [ctrl promptForMPlayerWithPendingVideo:nil];
        {
            NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:3.0];
            while ([dl timeIntervalSinceNow] > 0.0 && [ctrl isGettingMPlayer]) {
                pumpRunLoop(0.02);
            }
        }
        check(![ctrl isGettingMPlayer], "S7: error finishes cleanly");
        check([[ctrl lastMPlayerErrorCode] isEqualToString:@"PI_UNREACHABLE"],
              "S7: error code captured (PI_UNREACHABLE)");
        check([[ctrl statusMessage] rangeOfString:@"Raspberry Pi"].location != NSNotFound,
              "S7: error status shown in window");

        /* Cancel scenario (async: does not freeze main window, cancels cleanly) */
        [defaults setObject:slowScript forKey:@"GetMPlayerScript"];
        [ctrl promptForMPlayerWithPendingVideo:nil];
        check([ctrl isGettingMPlayer], "S7: slow download runs asynchronously");
        check([ctrl mplayerProgressWindow] != nil && [[ctrl mplayerProgressWindow] isVisible],
              "S7: progress window visible during download");
        pumpRunLoop(0.15);
        [ctrl cancelGettingMPlayer:nil];
        check(![ctrl isGettingMPlayer], "S7: cancel stops installer immediately");
        check([ctrl mplayerProgressWindow] == nil, "S7: progress window closed on cancel");

        /* Success scenario: installs into Application Support and defaultMPlayerPath finds it */
        [defaults setObject:okScript forKey:@"GetMPlayerScript"];
        [ctrl promptForMPlayerWithPendingVideo:nil];
        {
            NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:3.0];
            while ([dl timeIntervalSinceNow] > 0.0 && [ctrl isGettingMPlayer]) {
                pumpRunLoop(0.02);
            }
        }
        check(![ctrl isGettingMPlayer], "S7: install finished");
        check([[MPlayerTask defaultMPlayerPath] isEqualToString:installedBin],
              "S7: defaultMPlayerPath finds installed Application Support mplayer.app");
        check([ctrl hasUsableMPlayer], "S7: controller recognizes newly installed MPlayer");

        /* Restore defaults */
        [MPlayerTask setIgnoreDefaultsMPlayerPath:NO];
        [defaults removeObjectForKey:@"GetMPlayerScript"];
        [defaults removeObjectForKey:@"MPlayerSupportDir"];
        if (savedOverride != nil) {
            [savedOverride release];
        }
        [ctrl setTestMPlayerPromptChoice:-1];
    }

    [player stop];
    [ctrl release];
    [player release];
    [api release];
    [pool release];

    printf("test_video: %d passed, %d failed\n", gPassed, gFailed);
    return (gFailed == 0 ? 0 : 1);
}
