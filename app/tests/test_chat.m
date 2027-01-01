/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Offline macOS unit tests for G4 Chat (Minds, marbles, glossy
 * bubbles, shared low-rate marble timer, Mind editor, and 0.1.1 regressions).
 */

#import "Compat.h"
#import "Api.h"
#import "ChatMarble.h"
#import "ChatSound.h"
#import "ChatBubbleView.h"
#import "ChatPopupPanel.h"
#import "ChatWindowController.h"
#import "MindEditorController.h"
#import "ChatActions.h"
#import "ChatAppController.h"
#include <math.h>
#include <stdio.h>

/* Keeps what a chat window hands over when the user sends. */
@interface SubmitRecorder : NSObject { @public NSString *got; } @end
@implementation SubmitRecorder
- (void)chatWindow:(id)win didSubmitText:(NSString *)text {
    (void)win;
    got = [text copy];
}
@end

/* Captures Mind editor delegate submissions. */
@interface EditorSubmitRecorder : NSObject {
    @public NSDictionary *fields;
    @public NSString *editingID;
    @public NSString *deletedID;
}
@end
@implementation EditorSubmitRecorder
- (void)dealloc {
    [fields release];
    [editingID release];
    [deletedID release];
    [super dealloc];
}
- (void)mindEditor:(G4MindEditorController *)editor
   didSubmitFields:(NSDictionary *)submitted
     editingMindID:(NSString *)mindID {
    (void)editor;
    [fields release];
    fields = [submitted copy];
    [editingID release];
    editingID = [mindID copy];
}
- (void)mindEditor:(G4MindEditorController *)editor
    didRequestDeleteMindID:(NSString *)mindID {
    (void)editor;
    [deletedID release];
    deletedID = [mindID copy];
}
@end

static int gFailures = 0;

static void check(BOOL cond, const char *desc) {
    if (!cond) {
        fprintf(stderr, "FAIL: %s\n", desc);
        gFailures += 1;
    }
}

@interface TestPopupReceiver : NSObject {
    NSString *_clickedBuddy;
}
- (NSString *)clickedBuddy;
@end

@implementation TestPopupReceiver
- (id)init {
    self = [super init];
    if (self != nil) {
        _clickedBuddy = nil;
    }
    return self;
}
- (void)dealloc {
    [_clickedBuddy release];
    [super dealloc];
}
- (NSString *)clickedBuddy { return _clickedBuddy; }
- (void)chatPopupDidClickBuddyID:(NSString *)buddyID {
    [_clickedBuddy release];
    _clickedBuddy = [buddyID copy];
}
@end

static void testMarbleCacheLazyAndDrawing(NSString *marblesDir) {
    G4MarbleCache *cache = [G4MarbleCache sharedCache];
    NSImage *strip;
    NSImage *dormant1;
    NSImage *dormant2;
    NSWindow *win;
    G4MarbleView *mv;
    NSBitmapImageRep *rep;

    check([[G4MarbleCache allMarbleIDs] count] == 24, "24 marble IDs defined");
    check([G4MarbleCache isValidMarbleID:@"blue0"], "blue0 is valid selectable marble");
    check([G4MarbleCache isValidMarbleID:@"blue2"], "blue2 is valid marble");
    check([G4MarbleCache isValidMarbleID:@"silver2"], "silver2 is valid marble");
    check(![G4MarbleCache isValidMarbleID:@"../evil"], "path traversal marble rejected");
    check([[G4MarbleCache defaultMarbleForMindID:@"g4"] isEqualToString:@"blue2"], "G4 defaults to blue2");
    check([[G4MarbleCache defaultMarbleForMindID:@"dj"] isEqualToString:@"amber2"], "DJ defaults to amber2");
    check([[G4MarbleCache defaultMarbleForMindID:@"translator"] isEqualToString:@"green2"], "Translator defaults to green2");
    check([[G4MarbleCache defaultMarbleForMindID:@"unknown"] isEqualToString:@"blue2"], "unknown Mind defaults to blue2");

    if (marblesDir != nil && [marblesDir length] > 0) {
        [cache setMarblesDirectory:marblesDir];
        check([cache loadedStripCount] == 0, "lazy load starts with 0 strips loaded");

        strip = [cache stripForMarbleID:@"blue2"];
        check(strip != nil, "blue2 PNG strip loads from marbles dir");
        check([cache loadedStripCount] == 1, "only requested blue2 strip loaded");
        check(fabs([strip size].width - 1344.0) < 1.0 && fabs([strip size].height - 56.0) < 1.0,
              "blue2 strip dimensions are 1344x56");

        dormant1 = [cache dormantImageForMarbleID:@"blue2"];
        dormant2 = [cache dormantImageForMarbleID:@"blue2"];
        check(dormant1 != nil && dormant1 == dormant2, "dormant greyscale frame computed once and cached");
        check(fabs([dormant1 size].width - 56.0) < 1.0 && fabs([dormant1 size].height - 56.0) < 1.0,
              "dormant image is 56x56");
        check([cache loadedStripCount] == 1, "dormant computation did not load other strips");
    }

    /* Exercise G4MarbleView drawing (both coloured and dormant) and default fallback */
    win = [[NSWindow alloc] initWithContentRect:NSMakeRect(40.0, 40.0, 64.0, 64.0)
                                      styleMask:NSTitledWindowMask
                                        backing:NSBackingStoreBuffered
                                          defer:NO];
    mv = [[[G4MarbleView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 56.0, 56.0)] autorelease];
    check([[mv marbleID] isEqualToString:@"blue2"], "G4MarbleView defaults to blue2");
    [mv setMarbleID:@"invalid_marble"];
    check([[mv marbleID] isEqualToString:@"blue2"], "G4MarbleView invalid fallback is blue2");
    [mv setMarbleID:@"blue2"];
    [mv setFrameIndex:5];
    [mv setDormant:NO];
    [win setContentView:mv];
    [win display];
    rep = [mv bitmapImageRepForCachingDisplayInRect:[mv bounds]];
    if (rep != nil) {
        [mv cacheDisplayInRect:[mv bounds] toBitmapImageRep:rep];
    }
    check(rep != nil, "G4MarbleView renders coloured frame without raising");

    [mv setDormant:YES];
    [win display];
    [win release];
}

static void testBubbleViewAndCGShadingDraw(NSString *pngPath) {
    NSWindow *win;
    G4ChatBubbleView *view;
    NSString *umlaut;
    NSBitmapImageRep *rep;
    NSData *png;
    NSString *hit;
    CGFloat midY;

    win = [[NSWindow alloc] initWithContentRect:NSMakeRect(100.0, 100.0, 440.0, 360.0)
                                      styleMask:NSTitledWindowMask
                                        backing:NSBackingStoreBuffered
                                          defer:NO];
    view = [[[G4ChatBubbleView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 440.0, 360.0)] autorelease];
    [view setMarbleID:[[NSUserDefaults standardUserDefaults] stringForKey:@"BubbleMarble"] != nil
        ? [[NSUserDefaults standardUserDefaults] stringForKey:@"BubbleMarble"] : @"blue2"];
    [win setContentView:view];

    umlaut = [NSString stringWithUTF8String:"Gr\xC3\xBC\xC3\x9F""e aus M\xC3\xBCnchen! \xC3\x84\xC3\x96\xC3\x9C"];
    [view appendMessageWithRole:@"user" text:umlaut];
    [view appendMessageWithRole:@"system" text:@"New conversation"];
    [view appendMessageWithRole:@"assistant" text:@"Hello there! Here is a clean plain-text reply."];
    [view setThinking:YES searching:YES];
    [view setThinkingMarbleFrame:7];
    [view relayoutForWidth:440.0];

    check([[view messages] count] == 3, "bubble view holds 3 messages");
    check(!NSIsEmptyRect([view thinkingMarbleRect]), "thinking marble rect computed");

    /* Hit-test right-aligned user bubble at top-right */
    hit = [view bubbleTextAtPoint:NSMakePoint(400.0, 24.0)];
    check(hit != nil && [hit isEqualToString:umlaut], "hit-test returns user umlaut message");

    /* Exercise full glossy CGShading + marble drawRect: into an offscreen bitmap */
    [win display];
    rep = [view bitmapImageRepForCachingDisplayInRect:[view bounds]];
    if (rep != nil) {
        [view cacheDisplayInRect:[view bounds] toBitmapImageRep:rep];
    }

    check(rep != nil, "offscreen bitmap rendered via glossy CGShading + marble without raising");
    if (rep != nil && pngPath != nil) {
        png = [rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]];
        check(png != nil && [png length] > 1000, "PNG output > 1000 bytes");
        if (png != nil) {
            [png writeToFile:pngPath atomically:YES];
        }
    }

    /* Advance thinking marble frame & test streaming bubble */
    [view setThinking:YES searching:NO];
    [view setThinkingMarbleFrame:12];
    [view setStreamingText:@"Streaming chunk..."];
    hit = nil;
    for (midY = 10.0; midY < NSHeight([view frame]); midY += 8.0) {
        NSString *cand = [view bubbleTextAtPoint:NSMakePoint(90.0, midY)];
        if (cand != nil && [cand isEqualToString:@"Streaming chunk..."]) {
            hit = cand;
            break;
        }
    }
    check(hit != nil, "streaming bubble hit-test OK");

    [win release];
}

static void testMindEditorController(void) {
    EditorSubmitRecorder *rec = [[EditorSubmitRecorder alloc] init];
    G4MindEditorController *editor = [[G4MindEditorController alloc] initWithDelegate:rec];
    NSDictionary *existing;

    check([editor window] != nil, "Mind editor window created");
    check(![[editor window] isReleasedWhenClosed], "Mind editor has releasedWhenClosed=NO");

    /* New Mind mode + validation rejects blank name; actions defaults OFF */
    [editor openForNewMind];
    check(![editor actionsAllowed], "New Mind actions checkbox defaults OFF");
    [editor setNameText:@""];
    [editor setInstructionsText:@"Be terse."];
    [editor saveClicked:nil];
    check(rec->fields == nil, "blank Mind name rejected by inline validation");

    /* Valid New Mind submission with actions enabled */
    [editor setNameText:@"Poet"];
    [editor setShortDescriptionText:@"Short poems"];
    [editor setInstructionsText:@"Write haiku."];
    [editor setSelectedMarble:@"violet2"];
    [editor setWebSearchAllowed:YES];
    [editor setActionsAllowed:YES];
    [editor saveClicked:nil];
    check(rec->fields != nil, "valid New Mind submits fields to delegate");
    check(rec->editingID == nil, "New Mind submits nil editingMindID");
    check([[rec->fields objectForKey:@"marble"] isEqualToString:@"violet2"], "marble passed through");
    check([[rec->fields objectForKey:@"web_search"] boolValue], "web_search checkbox passed through");
    check([[rec->fields objectForKey:@"actions"] boolValue], "actions checkbox passed through");

    /* Edit mode loads actions=NO cleanly */
    existing = [NSDictionary dictionaryWithObjectsAndKeys:
        @"m_1234abcd", @"id",
        @"Poet", @"name",
        @"Short poems", @"status",
        @"Write haiku.", @"instructions",
        @"gold1", @"marble",
        [NSNumber numberWithBool:NO], @"actions",
        [NSArray array], @"tools",
        nil];
    [editor openForEditingMind:existing];
    check(![editor actionsAllowed], "editor loads actions=NO from existing Mind");
    check([[editor editingMindID] isEqualToString:@"m_1234abcd"], "editor tracks editingMindID");
    check([[editor selectedMarble] isEqualToString:@"gold1"], "editor loads existing marble");
    [editor deleteClicked:nil];
    check([rec->deletedID isEqualToString:@"m_1234abcd"], "delete button notifies delegate with mind ID");

    [editor closeEditor];
    [editor release];
    [rec release];
}

static void testPopupAndSounds(void) {
    G4ChatPopupPanel *popup;
    TestPopupReceiver *recv;
    G4ChatSound *snd;

    popup = [[G4ChatPopupPanel alloc] init];
    recv = [[TestPopupReceiver alloc] init];
    [popup setDelegate:recv];
    [popup showForBuddyID:@"dj" buddyName:@"DJ" firstLine:@"First line\nSecond line"];
    check([[popup currentBuddyID] isEqualToString:@"dj"], "popup stores Mind ID");
    [popup handleClick];
    check([[recv clickedBuddy] isEqualToString:@"dj"], "popup click notifies delegate");
    [popup release];
    [recv release];

    snd = [[G4ChatSound alloc] init];
    [snd setEnabled:NO];
    check(![snd isEnabled], "sounds toggle off");
    [snd setEnabled:YES];
    check([snd isEnabled], "sounds toggle on");
    [snd release];
}

static void testControllerMindsTimerAndRegressions(NSString *logPath) {
    G4Api *api;
    G4ChatAppController *appCtrl;
    G4ChatWindowController *winCtrl;
    NSString *secret;
    NSString *logText;
    NSArray *sampleMinds;
    G4ApiResult *mindsRes;

    api = [[G4Api alloc] initWithBaseURL:@"http://127.0.0.1:9"];
    appCtrl = [[G4ChatAppController alloc] initWithApi:api];
    check([appCtrl mindsWindow] != nil, "Minds window created");
    check([[[appCtrl mindsWindow] title] isEqualToString:@"Minds"], "Minds window titled 'Minds'");
    check(![[appCtrl mindsWindow] isReleasedWhenClosed],
          "Minds window has releasedWhenClosed=NO");
    check([appCtrl mindEditor] == nil, "Mind editor created lazily (not at startup)");
    check(![appCtrl isMarbleTimerRunning], "marble timer stopped when all Minds dormant");

    [[appCtrl mindsWindow] close];
    [appCtrl showMindsWindow:nil];
    check([appCtrl totalUnreadCount] == 0, "initial unread == 0");

    /* Minds window must NOT contain a messages-left-today progress indicator or counter */
    {
        NSArray *subs = [[[appCtrl mindsWindow] contentView] subviews];
        NSUInteger si;
        BOOL hasProgressBar = NO;
        for (si = 0; si < [subs count]; si++) {
            if ([[subs objectAtIndex:si] isKindOfClass:[NSProgressIndicator class]]) {
                hasProgressBar = YES;
            }
        }
        check(!hasProgressBar, "Minds window has no messages-left-today progress bar");
    }

    /* Status updates online/offline status + boot_id restart resets _lastSeq */
    {
        NSDictionary *p1 = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            @"boot-aaa", @"boot_id",
            [NSNumber numberWithInt:12], @"turns_today",
            [NSNumber numberWithInt:150], @"daily_limit",
            [NSNumber numberWithInt:42], @"seq",
            [NSArray array], @"active_buddies",
            nil];
        G4ApiResult *r1 = [[[G4ApiResult alloc] initWithOk:YES httpStatus:200 generation:0
                                                     plist:p1 rawData:nil errorCode:nil
                                              errorMessage:nil requestKind:@"chat_status"
                                                 contextID:@""] autorelease];
        [appCtrl handleStatusResultForTesting:r1];
        check([appCtrl lastSeq] == 42, "lastSeq updated to 42 on first status");
        check([[appCtrl statusLabelText] length] == 0,
              "Minds window shows no quota/messages-left label when online");

        G4ApiResult *rOff = [[[G4ApiResult alloc] initWithOk:NO httpStatus:0 generation:0
                                                       plist:nil rawData:nil errorCode:@"offline"
                                                errorMessage:@"Offline" requestKind:@"chat_status"
                                                   contextID:@""] autorelease];
        [appCtrl handleStatusResultForTesting:rOff];
        check([[appCtrl statusLabelText] rangeOfString:@"Offline"].location != NSNotFound,
              "Minds window shows Offline status when unreachable");

        NSDictionary *p2 = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            @"boot-bbb", @"boot_id",
            [NSNumber numberWithInt:12], @"turns_today",
            [NSNumber numberWithInt:150], @"daily_limit",
            [NSNumber numberWithInt:0], @"seq",
            [NSArray array], @"active_buddies",
            nil];
        G4ApiResult *r2 = [[[G4ApiResult alloc] initWithOk:YES httpStatus:200 generation:0
                                                     plist:p2 rawData:nil errorCode:nil
                                              errorMessage:nil requestKind:@"chat_status"
                                                 contextID:@""] autorelease];
        [appCtrl handleStatusResultForTesting:r2];
        check([appCtrl lastSeq] == 0, "lastSeq reset to 0 after server restart boot_id change");
        check([[appCtrl statusLabelText] length] == 0, "Offline status hidden again when online");
    }

    /* Load Minds list and verify shared marble timer rates:
     * dormant -> stopped, open -> 6 fps (when Minds visible), working -> 15 fps, hidden -> stopped */
    sampleMinds = [NSArray arrayWithObjects:
        [NSDictionary dictionaryWithObjectsAndKeys:
            @"g4", @"id", @"G4", @"name", @"General assistant", @"status",
            @"blue2", @"marble", [NSNumber numberWithBool:YES], @"builtin", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:
            @"dj", @"id", @"DJ", @"name", @"Music helper", @"status",
            @"amber2", @"marble", [NSNumber numberWithBool:YES], @"builtin", nil],
        nil];
    mindsRes = [[[G4ApiResult alloc] initWithOk:YES httpStatus:200 generation:0
                                          plist:[NSDictionary dictionaryWithObjectsAndKeys:
                                                    [NSNumber numberWithBool:YES], @"ok",
                                                    sampleMinds, @"buddies", nil]
                                        rawData:nil errorCode:nil errorMessage:nil
                                    requestKind:@"chat_buddies" contextID:@""] autorelease];
    [appCtrl handleBuddiesResultForTesting:mindsRes];
    check([[appCtrl buddies] count] == 2, "Minds loaded into app controller");
    check(![appCtrl isMarbleTimerRunning], "timer stays off while all Minds are dormant");

    /* Draw Minds list view (flat panel rows + New Mind row) */
    [[appCtrl mindsWindow] display];

    /* Open G4 chat window -> slow 6 fps timer (for Minds window row) */
    [appCtrl openChatForBuddyID:@"g4"];
    check([appCtrl isMarbleTimerRunning], "timer starts when a Mind window opens with Minds window visible");
    check(fabs([appCtrl marbleTimerInterval] - (1.0 / 6.0)) < 0.02, "open Mind runs at ~6 fps");

    /* Working state -> fast 15 fps timer; no header marble in chat window */
    {
        G4ChatWindowController *g4win = [appCtrl chatWindowForBuddyID:@"g4"];
        NSArray *winSubs = [[[g4win window] contentView] subviews];
        NSUInteger wi;
        BOOL hasHeaderMarble = NO;

        for (wi = 0; wi < [winSubs count]; wi++) {
            if ([[winSubs objectAtIndex:wi] isKindOfClass:[G4MarbleView class]]) {
                hasHeaderMarble = YES;
            }
        }
        check(g4win != nil, "G4 chat window created");
        check(!hasHeaderMarble, "chat window has no marble in title/header area");
        check([[g4win marbleID] isEqualToString:@"blue2"], "G4 window uses blue2 marble");

        /* Closing Minds window while chat window is open & idle stops marble timer (no header marble!) */
        [[appCtrl mindsWindow] orderOut:nil];
        [appCtrl reconcileMarbleTimerForTesting];
        check(![appCtrl isMarbleTimerRunning],
              "timer stops when Minds window hidden and chat window is idle");

        /* Thinking in visible chat window starts fast 15 fps timer even with Minds window hidden */
        [g4win beginThinking];
        [appCtrl reconcileMarbleTimerForTesting];
        check([appCtrl isMarbleTimerRunning], "timer running while working");
        check(fabs([appCtrl marbleTimerInterval] - (1.0 / 15.0)) < 0.02, "working Mind runs at ~15 fps");

        /* Hiding the app stops the timer immediately (no background drawing) */
        [appCtrl simulateAppHiddenForTesting:YES];
        check(![appCtrl isMarbleTimerRunning], "timer stops when app is hidden");
        [appCtrl simulateAppHiddenForTesting:NO];
        check([appCtrl isMarbleTimerRunning], "timer resumes when app unhides");

        /* Closing the chat window and ending thinking returns to dormant -> timer stops */
        [g4win handleDoneWithText:@"All set." stopped:NO];
        [[g4win window] orderOut:nil];
        [appCtrl showMindsWindow:nil];
        [appCtrl reconcileMarbleTimerForTesting];
        check(![appCtrl isMarbleTimerRunning], "timer stops when all Mind windows closed and idle");
    }

    /* Stale-action guard in G4ChatAppController: orphan action event when Mind
     * is NOT thinking and had no `done` in the batch is ignored completely! */
    {
        G4ChatActionController *ac = [appCtrl actionController];
        NSDictionary *staleEv;
        NSDictionary *waitPl;
        G4ApiResult *waitRes;

        [ac setTestingMode:YES];
        [ac handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            @"playing", @"state",
            @"Track", @"title",
            @"Artist", @"artist",
            [NSNumber numberWithInt:50], @"volume",
            nil]];
        [ac clearTestRecords];

        staleEv = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithInt:99], @"seq",
            @"dj", @"buddy",
            @"action", @"type",
            [NSNumber numberWithInt:1], @"turn_gen",
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_next", @"do", nil], @"action",
            nil];
        waitPl = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            @"boot-bbb", @"boot_id",
            [NSNumber numberWithInt:99], @"seq",
            [NSArray arrayWithObject:staleEv], @"events",
            nil];
        waitRes = [[[G4ApiResult alloc] initWithOk:YES httpStatus:200 generation:1
                                             plist:waitPl rawData:nil errorCode:nil
                                      errorMessage:nil requestKind:@"chat_wait"
                                         contextID:@""] autorelease];
        [appCtrl handleWaitResultForTesting:waitRes];
        check([[ac testPostedCommands] count] == 0,
              "stale orphan action from earlier turn is ignored by ChatAppController");
    }

    /* Standalone chat window lifecycle + 0.1.1 send regression + metadata update */
    winCtrl = [[G4ChatWindowController alloc]
        initWithBuddyID:@"g4_test_unit"
                   name:@"G4"
                 status:@"General assistant"
                 marble:@"teal1"
                  voice:@""
               delegate:nil];
    check(winCtrl != nil && [winCtrl window] != nil, "chat window created");
    check(![[winCtrl window] isReleasedWhenClosed],
          "chat window has releasedWhenClosed=NO");
    [[winCtrl window] close];
    [winCtrl showWindowAndFocus];
    check(![winCtrl speakEnabled], "speak answers off by default");

    [winCtrl updateMindMetadataWithName:@"Renamed Mind" status:@"New desc" marble:@"red2" voice:@""];
    check([[winCtrl buddyName] isEqualToString:@"Renamed Mind"], "metadata update changes name");
    check([[winCtrl marbleID] isEqualToString:@"red2"], "metadata update changes marble");

    secret = @"TOP_SECRET_CHAT_MESSAGE_12345";
    [winCtrl appendUserMessage:secret];
    [winCtrl beginThinking];
    check([winCtrl isThinking], "window enters thinking state");
    [winCtrl handleSearching];
    [winCtrl handleDeltaText:@"Reply part 1 "];
    [winCtrl handleDoneWithText:@"Reply part 1 complete" stopped:NO];
    check(![winCtrl isThinking], "window exits thinking state on done");
    check([[[winCtrl bubbleView] messages] count] == 2, "user + assistant bubbles recorded");

    /* Reset / Start Over clears bubbles */
    [winCtrl clearHistory];
    check([[[winCtrl bubbleView] messages] count] == 0, "clearHistory empties bubbles");

    /* Typed text must reach the delegate, although the field is cleared. */
    {
        SubmitRecorder *rec = [[SubmitRecorder alloc] init];
        NSTextView *input = [winCtrl valueForKey:@"_inputView"];
        [winCtrl setValue:rec forKey:@"_delegate"];
        [input setString:@"hello there"];
        [winCtrl performSelector:@selector(sendClicked:) withObject:nil];
        check(rec->got != nil && [rec->got isEqualToString:@"hello there"],
              "typed text reaches the delegate after the field is cleared");
        check([[input string] length] == 0, "input field cleared after sending");
        [winCtrl setValue:nil forKey:@"_delegate"];
        [rec release];
    }

    /* Offline state disables send without freezing */
    [winCtrl setOnline:NO];

    /* Verify no chat text leaked into G4Chat.log */
    G4LogWrite(@"chat send mind=g4 chars=29");
    logText = [NSString stringWithContentsOfFile:logPath];
    check(logText != nil && [logText rangeOfString:secret].location == NSNotFound,
          "no chat text in app log");

    [winCtrl release];
    [appCtrl release];
    [api release];
}

@interface ActionNoteRecorder : NSObject {
    @public NSMutableArray *notes;
}
@end
@implementation ActionNoteRecorder
- (id)init {
    self = [super init];
    if (self != nil) {
        notes = [[NSMutableArray alloc] init];
    }
    return self;
}
- (void)dealloc {
    [notes release];
    [super dealloc];
}
- (void)actionController:(G4ChatActionController *)ctrl
             didEmitNote:(NSString *)note
               forMindID:(NSString *)mindID {
    (void)ctrl;
    if (note != nil && mindID != nil) {
        [notes addObject:[NSString stringWithFormat:@"%@:%@", mindID, note]];
    }
}
@end

static void testStep2ActionsAndIPCValidation(void) {
    ActionNoteRecorder *noteRec = [[ActionNoteRecorder alloc] init];
    G4ChatActionController *actCtrl = [[G4ChatActionController alloc] initWithDelegate:noteRec];
    NSString *note = nil;
    NSString *longQuery;
    NSMutableString *ms;
    NSInteger k;
    BOOL ok;
    NSString *outAct = nil;
    NSString *outQ = nil;
    int outVol = 0;

    [actCtrl setTestingMode:YES];

    /* 1. Client-side raw ACTION stripping (including ACTION{...} & **ACTION**) preserves prose */
    check([[G4ChatActionController stripRawActionLines:
            @"Sure!\nACTION {\"do\":\"music_play\",\"query\":\"Daft Punk\"}"]
            isEqualToString:@"Sure!"],
          "stripRawActionLines removes raw ACTION line");
    check([[G4ChatActionController stripRawActionLines:
            @"Pausing.\nACTION{\"do\":\"music_pause\"}\n**ACTION** {\"do\":\"music_next\"}"]
            isEqualToString:@"Pausing."],
          "stripRawActionLines removes ACTION{...} without space and **ACTION**");
    check([[G4ChatActionController stripRawActionLines:
            @"Action movies are great."]
            isEqualToString:@"Action movies are great."],
          "stripRawActionLines preserves normal prose");

    /* 2. All 7 valid actions pass validateServerAction */
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_play", @"do", @"Daft Punk", @"query", nil]] != nil,
          "music_play valid");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_search", @"do", @"Miles Davis", @"query", nil]] != nil,
          "music_search valid");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_pause", @"do", nil]] != nil,
          "music_pause valid");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_resume", @"do", nil]] != nil,
          "music_resume valid");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_next", @"do", nil]] != nil,
          "music_next valid");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_volume", @"do", [NSNumber numberWithInt:60], @"volume", nil]] != nil,
          "music_volume valid");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"video_search", @"do", @"iMac G4", @"query", nil]] != nil,
          "video_search valid");

    /* 3. Invalid actions (unknown, extra field, wrong type, query > 200, control char) rejected */
    ms = [NSMutableString string];
    for (k = 0; k < 201; k++) {
        [ms appendString:@"a"];
    }
    longQuery = ms;
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:@"shell_exec", @"do", nil]] == nil,
          "unknown action rejected");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_pause", @"do", @"bad", @"extra", nil]] == nil,
          "extra field rejected");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_volume", @"do", [NSNumber numberWithBool:YES], @"volume", nil]] == nil,
          "boolean volume rejected");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_volume", @"do", [NSNumber numberWithDouble:50.5], @"volume", nil]] == nil,
          "float volume rejected");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_volume", @"do", [NSNumber numberWithInt:101], @"volume", nil]] == nil,
          "out-of-range volume rejected");
    check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_play", @"do", longQuery, @"query", nil]] == nil,
          "overlong >200 query rejected");

    /* 4. Receiver-side G4IPC validators reject spoofed notifications too */
    check(!G4IPCValidateMusicCommand(
            [NSDictionary dictionaryWithObjectsAndKeys:@"video_search", @"action", @"x", @"query", nil],
            &outAct, &outQ, &outVol),
          "Music IPC rejects video_search");
    check(!G4IPCValidateVideoCommand(
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_play", @"action", @"x", @"query", nil],
            &outQ),
          "Video IPC rejects music_play");
    check(!G4IPCValidateVideoCommand(
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"video_search", @"action", @"ok", @"query", @"bad", @"extra", nil],
            &outQ),
          "Video IPC rejects extra keys");

    /* 5. Action from Mind without permission is refused */
    ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_pause", @"do", nil]
                             forMindID:@"translator"
                        actionsAllowed:NO
                               noteOut:&note];
    check(!ok && [[actCtrl testPostedCommands] count] == 0, "disallowed Mind cannot dispatch");
    check(note != nil && [note rangeOfString:@"off for this Mind"].location != NSNotFound,
          "disallowed Mind emits grey note");

    /* 5b. Minor 3: pause/resume with G4 Music closed does NOT launch G4 Music */
    [actCtrl clearTestRecords];
    ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_pause", @"do", nil]
                             forMindID:@"dj"
                        actionsAllowed:YES
                               noteOut:&note];
    check(!ok && [[actCtrl testLaunchedApps] count] == 0
          && [[actCtrl testPostedCommands] count] == 0,
          "music_pause with G4 Music closed does not launch app");
    check(note != nil && [note rangeOfString:@"not running"].location != NSNotFound,
          "music_pause closed shows not running note");

    ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_resume", @"do", nil]
                             forMindID:@"dj"
                        actionsAllowed:YES
                               noteOut:&note];
    check(!ok && [[actCtrl testLaunchedApps] count] == 0,
          "music_resume with G4 Music closed does not launch app");

    /* 5c. Minor 4: running app whose ready was missed is PINGED, not relaunched */
    [actCtrl clearTestRecords];
    [actCtrl setTestingAppRunning:YES forVideo:NO];
    ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_pause", @"do", nil]
                             forMindID:@"dj"
                        actionsAllowed:YES
                               noteOut:&note];
    check(ok && [[actCtrl testLaunchedApps] count] == 0
          && [[actCtrl testPingedApps] count] == 1
          && [[[actCtrl testPingedApps] objectAtIndex:0] isEqualToString:@"G4 Music"],
          "running app with missed ready is pinged without relaunching");
    [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ready",
        @"playing", @"state",
        @"Song", @"title",
        @"Artist", @"artist",
        [NSNumber numberWithInt:50], @"volume",
        nil]];
    check([[actCtrl testPostedCommands] count] == 1,
          "queued pause dispatches immediately when pinged app replies ready");

    /* Reset back to closed for launch-on-demand test */
    [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ready", nil]];
    [actCtrl setTestingAppRunning:NO forVideo:NO];
    [actCtrl clearTestRecords];
    [noteRec->notes removeAllObjects];

    /* 6. Target app closed -> launches app, queues command, dispatches on ready */
    check([[actCtrl currentMusicStateJSON] isEqualToString:@"{\"state\":\"not_running\"}"],
          "initial music state is not_running");
    ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_play", @"do", @"Daft Punk", @"query", nil]
                             forMindID:@"dj"
                        actionsAllowed:YES
                               noteOut:&note];
    check(ok, "music_play accepted when G4 Music closed");
    check([[actCtrl testLaunchedApps] count] == 1
          && [[[actCtrl testLaunchedApps] objectAtIndex:0] isEqualToString:@"G4 Music"],
          "launches G4 Music when not running");
    check([[actCtrl testPostedCommands] count] == 0, "waits for ready before posting command");
    check(note != nil && [note rangeOfString:@"Starting G4 Music"].location != NSNotFound,
          "shows Starting G4 Music note");

    /* G4 Music reports ready + playing state -> queued command dispatches immediately */
    [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ready",
        @"stopped", @"state",
        @"", @"title",
        @"", @"artist",
        [NSNumber numberWithInt:80], @"volume",
        nil]];
    check([[actCtrl testPostedCommands] count] == 1, "queued music_play posted on ready");
    check([noteRec->notes count] == 1
          && [[noteRec->notes objectAtIndex:0] rangeOfString:@"Loading in G4 Music"].location != NSNotFound,
          "music_play emits loading note after ready");

    /* Playback state updates populate currentMusicStateJSON for "what's playing?" */
    [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ready",
        @"playing", @"state",
        @"Around the World", @"title",
        @"Daft Punk", @"artist",
        [NSNumber numberWithInt:75], @"volume",
        nil]];
    {
        NSString *stJSON = [actCtrl currentMusicStateJSON];
        check([stJSON rangeOfString:@"Around the World"].location != NSNotFound
              && [stJSON rangeOfString:@"Daft Punk"].location != NSNotFound
              && [stJSON rangeOfString:@"\"volume\":75"].location != NSNotFound,
              "currentMusicStateJSON contains title, artist, and volume");
    }

    /* 7. Target app already running -> dispatches immediately without relaunching */
    [actCtrl clearTestRecords];
    ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_pause", @"do", nil]
                             forMindID:@"dj"
                        actionsAllowed:YES
                               noteOut:&note];
    check(ok && [[actCtrl testLaunchedApps] count] == 0 && [[actCtrl testPostedCommands] count] == 1,
          "dispatches immediately when G4 Music is already ready");

    /* 8. Video search launches G4 Video when closed and dispatches on video ready */
    [actCtrl clearTestRecords];
    ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"video_search", @"do", @"Tiger Demo", @"query", nil]
                             forMindID:@"g4"
                        actionsAllowed:YES
                               noteOut:&note];
    check(ok && [[actCtrl testLaunchedApps] count] == 1
          && [[[actCtrl testLaunchedApps] objectAtIndex:0] isEqualToString:@"G4 Video"],
          "launches G4 Video when closed");
    [actCtrl handleVideoStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ready", nil]];
    check([[actCtrl testPostedCommands] count] == 1, "queued video_search posted on G4 Video ready");

    /* 9. Part A (A1): music_playlist validation limits, rejections, multi-line strip & launch */
    {
        NSMutableString *t60 = [NSMutableString string];
        NSMutableString *a80 = [NSMutableString string];
        NSMutableString *s120 = [NSMutableString string];
        NSMutableArray *songs40 = [NSMutableArray array];
        int idx;
        NSDictionary *okMin;
        NSDictionary *okMax;
        NSDictionary *oneSong = [NSDictionary dictionaryWithObjectsAndKeys:
            @"Paul Desmond", @"artist", @"Take Ten", @"title", nil];
        NSArray *oneList = [NSArray arrayWithObject:oneSong];

        for (idx = 0; idx < 60; idx++) { [t60 appendString:@"T"]; }
        for (idx = 0; idx < 80; idx++) { [a80 appendString:@"A"]; }
        for (idx = 0; idx < 120; idx++) { [s120 appendString:@"S"]; }
        [songs40 addObject:[NSDictionary dictionaryWithObjectsAndKeys:a80, @"artist", s120, @"title", nil]];
        for (idx = 1; idx < 40; idx++) {
            [songs40 addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"Art", @"artist", [NSString stringWithFormat:@"Song %d", idx], @"title", nil]];
        }

        okMin = [G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do",
                @"J", @"title",
                [NSNumber numberWithInt:10], @"minutes",
                [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"A", @"artist", @"T", @"title", nil]], @"songs",
                nil]];
        check(okMin != nil && [[okMin objectForKey:@"action"] isEqualToString:@"music_playlist"]
              && [[okMin objectForKey:@"minutes"] intValue] == 10,
              "A1 ChatActions: music_playlist min limits accepted");

        okMax = [G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do",
                t60, @"title",
                [NSNumber numberWithInt:120], @"minutes",
                songs40, @"songs",
                nil]];
        check(okMax != nil && [[okMax objectForKey:@"songs"] count] == 40,
              "A1 ChatActions: music_playlist max limits accepted");

        /* Reject one above, wrong types, extra fields, <, >, control chars, empty, music_save */
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", [t60 stringByAppendingString:@"X"], @"title",
                [NSNumber numberWithInt:60], @"minutes", oneList, @"songs", nil]] == nil,
              "A1 ChatActions: rejects 61-char title");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Jazz <Cool>", @"title",
                [NSNumber numberWithInt:60], @"minutes", oneList, @"songs", nil]] == nil,
              "A1 ChatActions: rejects < in title");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Jazz > Cool", @"title",
                [NSNumber numberWithInt:60], @"minutes", oneList, @"songs", nil]] == nil,
              "A1 ChatActions: rejects > in title");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Jazz\x07", @"title",
                [NSNumber numberWithInt:60], @"minutes", oneList, @"songs", nil]] == nil,
              "A1 ChatActions: rejects control char in title");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Cool", @"title",
                [NSNumber numberWithInt:9], @"minutes", oneList, @"songs", nil]] == nil,
              "A1 ChatActions: rejects minutes < 10");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Cool", @"title",
                [NSNumber numberWithInt:121], @"minutes", oneList, @"songs", nil]] == nil,
              "A1 ChatActions: rejects minutes > 120");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Cool", @"title",
                [NSNumber numberWithBool:YES], @"minutes", oneList, @"songs", nil]] == nil,
              "A1 ChatActions: rejects boolean minutes");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Cool", @"title",
                [NSNumber numberWithDouble:30.5], @"minutes", oneList, @"songs", nil]] == nil,
              "A1 ChatActions: rejects float minutes");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Cool", @"title",
                [NSNumber numberWithInt:60], @"minutes", [NSArray array], @"songs", nil]] == nil,
              "A1 ChatActions: rejects empty songs list");
        {
            NSMutableArray *songs41 = [NSMutableArray arrayWithArray:songs40];
            [songs41 addObject:oneSong];
            check([G4ChatActionController validateServerAction:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"music_playlist", @"do", @"Cool", @"title",
                    [NSNumber numberWithInt:60], @"minutes", songs41, @"songs", nil]] == nil,
                  "A1 ChatActions: rejects 41 songs");
        }
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Cool", @"title",
                [NSNumber numberWithInt:60], @"minutes",
                [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
                    [a80 stringByAppendingString:@"X"], @"artist", @"Song", @"title", nil]], @"songs", nil]] == nil,
              "A1 ChatActions: rejects 81-char artist");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Cool", @"title",
                [NSNumber numberWithInt:60], @"minutes",
                [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"Art", @"artist", [s120 stringByAppendingString:@"X"], @"title", nil]], @"songs", nil]] == nil,
              "A1 ChatActions: rejects 121-char song title");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Cool", @"title",
                [NSNumber numberWithInt:60], @"minutes",
                [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"Art", @"artist", @"Song", @"title", @"x", @"extra", nil]], @"songs", nil]] == nil,
              "A1 ChatActions: rejects extra field in song entry");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist", @"do", @"Cool", @"title",
                [NSNumber numberWithInt:60], @"minutes", oneList, @"songs",
                @"bad", @"extra", nil]] == nil,
              "A1 ChatActions: rejects top-level extra field");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:@"music_save", @"do", @"Cool", @"title", nil]] == nil,
              "A1 ChatActions: rejects music_save");

        /* Multi-line and cut-off ACTION stripped completely */
        check([[G4ChatActionController stripRawActionLines:
            @"Checking songs.\nACTION {\n\"do\":\"music_playlist\",\n\"title\":\"Cool\"\n}"]
            isEqualToString:@"Checking songs."],
              "A1 ChatActions: stripRawActionLines removes multi-line ACTION");
        check([[G4ChatActionController stripRawActionLines:
            @"Checking songs.\nACTION {\"do\":\"music_playlist\",\n\"title\":\"Cut"]
            isEqualToString:@"Checking songs."],
              "A1 ChatActions: stripRawActionLines removes cut-off multi-line ACTION");

        /* Dispatching music_playlist when G4 Music is closed launches G4 Music and queues */
        [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ready", nil]];
        [actCtrl setTestingAppRunning:NO forVideo:NO];
        [actCtrl clearTestRecords];
        [noteRec->notes removeAllObjects];
        ok = [actCtrl dispatchServerAction:
                [NSDictionary dictionaryWithObjectsAndKeys:
                    @"music_playlist", @"do", @"Cool Jazz", @"title",
                    [NSNumber numberWithInt:60], @"minutes", oneList, @"songs", nil]
                                 forMindID:@"dj"
                            actionsAllowed:YES
                                   noteOut:&note];
        check(ok && [[actCtrl testLaunchedApps] count] == 1
              && [[[actCtrl testLaunchedApps] objectAtIndex:0] isEqualToString:@"G4 Music"],
              "A7 ChatActions: music_playlist launches closed G4 Music");
        [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready", @"stopped", @"state", nil]];
        check([[actCtrl testPostedCommands] count] == 1
              && [[[[[actCtrl testPostedCommands] objectAtIndex:0] objectForKey:@"command"]
                  objectForKey:@"action"] isEqualToString:@"music_playlist"],
              "A7 ChatActions: queued music_playlist posted when G4 Music ready");
    }

    /* 10. music_playlist_add validation, state serialization, and target resolution */
    {
        NSDictionary *oneSong = [NSDictionary dictionaryWithObjectsAndKeys:
            @"Johann Sebastian Bach", @"artist", @"Air on the G String", @"title", nil];
        NSArray *oneList = [NSArray arrayWithObject:oneSong];
        NSDictionary *validMin;
        NSDictionary *validFull;
        NSString *addNote = nil;

        validMin = [G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do",
                oneList, @"songs",
                nil]];
        check(validMin != nil
              && [[validMin objectForKey:@"action"] isEqualToString:@"music_playlist_add"]
              && [validMin objectForKey:@"title"] == nil
              && [validMin objectForKey:@"minutes"] == nil,
              "ChatActions: music_playlist_add accepts songs-only");

        validFull = [G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do",
                @"Baroque Strings", @"title",
                [NSNumber numberWithInt:5], @"minutes",
                oneList, @"songs",
                nil]];
        check(validFull != nil
              && [[validFull objectForKey:@"title"] isEqualToString:@"Baroque Strings"]
              && [[validFull objectForKey:@"minutes"] intValue] == 5,
              "ChatActions: music_playlist_add accepts optional title and minutes=5");

        /* Reject bad music_playlist_add inputs */
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do",
                [NSArray array], @"songs",
                nil]] == nil,
              "ChatActions: music_playlist_add rejects empty songs");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do",
                @"Bad <Name>", @"title",
                oneList, @"songs",
                nil]] == nil,
              "ChatActions: music_playlist_add rejects < in title");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do",
                [NSNumber numberWithInt:4], @"minutes",
                oneList, @"songs",
                nil]] == nil,
              "ChatActions: music_playlist_add rejects minutes < 5");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do",
                [NSNumber numberWithInt:121], @"minutes",
                oneList, @"songs",
                nil]] == nil,
              "ChatActions: music_playlist_add rejects minutes > 120");
        check([G4ChatActionController validateServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do",
                @"nope", @"extra",
                oneList, @"songs",
                nil]] == nil,
              "ChatActions: music_playlist_add rejects extra field");

        /* State JSON includes local playlists, selected_playlist, last_playlist (bounded) */
        [actCtrl setTestingAppRunning:YES forVideo:NO];
        [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            @"playing", @"state",
            @"Spring", @"title",
            @"Antonio Vivaldi", @"artist",
            [NSNumber numberWithInt:60], @"volume",
            [NSArray arrayWithObjects:@"Baroque Strings", @"Cool Jazz", nil], @"local_playlists",
            @"Cool Jazz", @"selected_playlist",
            @"Baroque Strings", @"last_playlist",
            nil]];
        {
            NSString *stJSON = [actCtrl currentMusicStateJSON];
            check([stJSON rangeOfString:@"\"playlists\":["].location != NSNotFound
                  && [stJSON rangeOfString:@"Baroque Strings"].location != NSNotFound
                  && [stJSON rangeOfString:@"\"selected_playlist\":\"Cool Jazz\""].location != NSNotFound
                  && [stJSON rangeOfString:@"\"last_playlist\":\"Baroque Strings\""].location != NSNotFound,
                  "currentMusicStateJSON includes playlists, selected_playlist, and last_playlist");
        }

        /* Unnamed target defaults to last_playlist first */
        [actCtrl clearTestRecords];
        ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do", oneList, @"songs", nil]
                                 forMindID:@"dj"
                            actionsAllowed:YES
                                   noteOut:&addNote];
        check(ok && [[actCtrl testPostedCommands] count] == 1
              && [[[[[actCtrl testPostedCommands] objectAtIndex:0] objectForKey:@"command"]
                  objectForKey:@"title"] isEqualToString:@"Baroque Strings"],
              "unnamed music_playlist_add targets last_playlist first");
        check(addNote != nil && [addNote rangeOfString:@"Baroque Strings"].location != NSNotFound,
              "music_playlist_add emits note naming resolved target");

        /* Unnamed target falls back to selected_playlist when no last_playlist */
        [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            @"stopped", @"state",
            [NSArray arrayWithObjects:@"Baroque Strings", @"Cool Jazz", nil], @"local_playlists",
            @"Cool Jazz", @"selected_playlist",
            @"", @"last_playlist",
            nil]];
        [actCtrl clearTestRecords];
        ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do", oneList, @"songs", nil]
                                 forMindID:@"dj"
                            actionsAllowed:YES
                                   noteOut:&addNote];
        check(ok && [[actCtrl testPostedCommands] count] == 1
              && [[[[[actCtrl testPostedCommands] objectAtIndex:0] objectForKey:@"command"]
                  objectForKey:@"title"] isEqualToString:@"Cool Jazz"],
              "unnamed music_playlist_add falls back to selected_playlist");

        /* Ambiguous (2+ playlists exist, neither last nor selected) -> grey note, NOT dispatched */
        [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            @"stopped", @"state",
            [NSArray arrayWithObjects:@"Baroque Strings", @"Cool Jazz", nil], @"local_playlists",
            @"", @"selected_playlist",
            @"", @"last_playlist",
            nil]];
        [actCtrl clearTestRecords];
        ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do", oneList, @"songs", nil]
                                 forMindID:@"dj"
                            actionsAllowed:YES
                                   noteOut:&addNote];
        check(!ok && [[actCtrl testPostedCommands] count] == 0,
              "ambiguous unnamed music_playlist_add is not dispatched");
        check(addNote != nil && [addNote rangeOfString:@"Not sure"].location != NSNotFound,
              "ambiguous unnamed music_playlist_add emits grey note");

        /* Single local playlist with no last/selected -> unnamed targets that sole playlist */
        [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            @"stopped", @"state",
            [NSArray arrayWithObject:@"Only Local Mix"], @"local_playlists",
            @"", @"selected_playlist",
            @"", @"last_playlist",
            nil]];
        [actCtrl clearTestRecords];
        ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do", oneList, @"songs", nil]
                                 forMindID:@"dj"
                            actionsAllowed:YES
                                   noteOut:&addNote];
        check(ok && [[actCtrl testPostedCommands] count] == 1
              && [[[[[actCtrl testPostedCommands] objectAtIndex:0] objectForKey:@"command"]
                  objectForKey:@"title"] isEqualToString:@"Only Local Mix"],
              "unnamed music_playlist_add uses sole local playlist when no last/selected");

        /* Unknown named playlist -> grey note, NOT dispatched */
        [actCtrl clearTestRecords];
        ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do", @"Nonexistent Mix", @"title", oneList, @"songs", nil]
                                 forMindID:@"dj"
                            actionsAllowed:YES
                                   noteOut:&addNote];
        check(!ok && [[actCtrl testPostedCommands] count] == 0,
              "unknown target music_playlist_add is not dispatched");
        check(addNote != nil && [addNote rangeOfString:@"Nonexistent Mix"].location != NSNotFound,
              "unknown target music_playlist_add emits grey note");

        /* Zero local playlists -> grey note, never creates new playlist */
        [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            @"stopped", @"state",
            [NSArray array], @"local_playlists",
            @"", @"selected_playlist",
            @"", @"last_playlist",
            nil]];
        [actCtrl clearTestRecords];
        ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do", oneList, @"songs", nil]
                                 forMindID:@"dj"
                            actionsAllowed:YES
                                   noteOut:&addNote];
        check(!ok && [[actCtrl testPostedCommands] count] == 0,
              "zero-playlists music_playlist_add is not dispatched");
        check(addNote != nil && [addNote rangeOfString:@"No local playlist"].location != NSNotFound,
              "zero-playlists music_playlist_add emits grey note");

        /* G4 Music closed -> launches G4 Music, then resolves on ready (and emits grey note if none) */
        [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ready", nil]];
        [actCtrl setTestingAppRunning:NO forVideo:NO];
        [actCtrl clearTestRecords];
        [noteRec->notes removeAllObjects];
        ok = [actCtrl dispatchServerAction:
            [NSDictionary dictionaryWithObjectsAndKeys:
                @"music_playlist_add", @"do", oneList, @"songs", nil]
                                 forMindID:@"dj"
                            actionsAllowed:YES
                                   noteOut:&addNote];
        check(ok && [[actCtrl testLaunchedApps] count] == 1,
              "music_playlist_add launches closed G4 Music");
        [actCtrl handleMusicStateInfo:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            @"stopped", @"state",
            [NSArray array], @"local_playlists",
            @"", @"selected_playlist",
            @"", @"last_playlist",
            nil]];
        check([[actCtrl testPostedCommands] count] == 0
              && [noteRec->notes count] == 1
              && [[noteRec->notes objectAtIndex:0] rangeOfString:@"No local playlist"].location != NSNotFound,
              "queued music_playlist_add with 0 local playlists emits grey note instead of posting");
    }

    [actCtrl release];
    [noteRec release];
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool;
    NSUserDefaults *defaults;
    NSString *tmpDir;
    NSString *logPath;
    NSString *pngPath;
    NSString *marblesDir;

    (void)argc;
    (void)argv;
    pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];

    defaults = [NSUserDefaults standardUserDefaults];
    tmpDir = [defaults stringForKey:@"TmpDir"];
    if (tmpDir == nil || [tmpDir length] == 0) {
        tmpDir = NSTemporaryDirectory();
    }
    logPath = [defaults stringForKey:@"LogPath"];
    if (logPath == nil || [logPath length] == 0) {
        logPath = [tmpDir stringByAppendingPathComponent:@"G4Chat-test.log"];
    }
    pngPath = [defaults stringForKey:@"WindowPNG"];
    if (pngPath == nil || [pngPath length] == 0) {
        pngPath = [tmpDir stringByAppendingPathComponent:@"chat-bubbles.png"];
    }
    marblesDir = [defaults stringForKey:@"MarblesDir"];

    G4LogInitWithAppName(@"G4 Chat", logPath, @"0.2-test", @"http://127.0.0.1:9");

    testMarbleCacheLazyAndDrawing(marblesDir);
    testBubbleViewAndCGShadingDraw(pngPath);
    testMindEditorController();
    testStep2ActionsAndIPCValidation();
    testPopupAndSounds();
    testControllerMindsTimerAndRegressions(logPath);

    if (gFailures == 0) {
        puts("test_chat: ALL PASSED");
    } else {
        fprintf(stderr, "test_chat: %d FAILURE(S)\n", gFailures);
    }

    [pool release];
    return (gFailures == 0) ? 0 : 1;
}
