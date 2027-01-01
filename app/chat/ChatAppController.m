/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "ChatAppController.h"
#include <math.h>

#define G4_MIND_ROW_H     56.0
#define G4_NEW_MIND_ROW_H 44.0
#define G4_MARBLE_SIZE    40.0
#define G4_MARBLE_SLOW_FPS 6.0
#define G4_MARBLE_FAST_FPS 15.0

@interface NSObject (G4MindsListDelegate)
- (void)mindsListDidSelectMindID:(NSString *)mindID;
- (void)mindsList:(G4MindsListView *)list didDoubleClickMindID:(NSString *)mindID;
- (void)mindsListDidClickNewMind:(G4MindsListView *)list;
- (void)mindsList:(G4MindsListView *)list didRequestEditMindID:(NSString *)mindID;
- (void)mindsList:(G4MindsListView *)list didRequestDeleteMindID:(NSString *)mindID;
@end

@implementation G4MindsListView

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _delegate = nil;
        _rows = [[NSMutableArray alloc] init];
        _selectedIndex = -1;
        _slowFrame = 0;
        _fastFrame = 0;
        _online = NO;
        _canCreateMind = NO;
    }
    return self;
}

- (void)dealloc {
    [_rows release];
    [super dealloc];
}

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)isOpaque {
    return YES;
}

- (void)setDelegate:(id)delegate {
    _delegate = delegate;
}

- (NSArray *)rows {
    return _rows;
}

- (NSInteger)selectedIndex {
    return _selectedIndex;
}

- (void)setSelectedIndex:(NSInteger)index {
    if (index < -1 || index >= (NSInteger)[_rows count]) {
        index = -1;
    }
    if (_selectedIndex != index) {
        _selectedIndex = index;
        [self setNeedsDisplay:YES];
    }
}

- (NSString *)selectedMindID {
    if (_selectedIndex < 0 || (NSUInteger)_selectedIndex >= [_rows count]) {
        return nil;
    }
    return [[_rows objectAtIndex:(NSUInteger)_selectedIndex] objectForKey:@"id"];
}

- (void)setRows:(NSArray *)rows online:(BOOL)online canCreateMind:(BOOL)canCreate {
    NSString *prevID = [[[self selectedMindID] copy] autorelease];
    NSUInteger i;

    [_rows removeAllObjects];
    if (rows != nil) {
        [_rows addObjectsFromArray:rows];
    }
    _online = online;
    _canCreateMind = canCreate;

    _selectedIndex = -1;
    if (prevID != nil) {
        for (i = 0; i < [_rows count]; i++) {
            NSDictionary *r = [_rows objectAtIndex:i];
            if ([[r objectForKey:@"id"] isEqualToString:prevID]) {
                _selectedIndex = (NSInteger)i;
                break;
            }
        }
    }

    [self relayoutForWidth:NSWidth([self frame])];
    [self setNeedsDisplay:YES];
}

- (void)relayoutForWidth:(CGFloat)width {
    CGFloat minH = 0.0;
    CGFloat totalH;
    NSView *sv = [self superview];

    if (width < 120.0) {
        width = 120.0;
    }
    if (sv != nil) {
        minH = NSHeight([sv bounds]);
    }
    totalH = (CGFloat)[_rows count] * G4_MIND_ROW_H + G4_NEW_MIND_ROW_H;
    if (totalH < minH) {
        totalH = minH;
    }
    [self setFrameSize:NSMakeSize(width, totalH)];
}

- (NSRect)marbleRectForRow:(NSInteger)row {
    return NSMakeRect(10.0,
                      (CGFloat)row * G4_MIND_ROW_H + floor((G4_MIND_ROW_H - G4_MARBLE_SIZE) * 0.5),
                      G4_MARBLE_SIZE,
                      G4_MARBLE_SIZE);
}

- (void)advanceToSlowFrame:(NSInteger)slowFrame fastFrame:(NSInteger)fastFrame {
    BOOL slowChanged = (slowFrame != _slowFrame);
    BOOL fastChanged = (fastFrame != _fastFrame);
    NSUInteger i;

    if (!slowChanged && !fastChanged) {
        return;
    }
    _slowFrame = slowFrame;
    _fastFrame = fastFrame;

    for (i = 0; i < [_rows count]; i++) {
        NSDictionary *row = [_rows objectAtIndex:i];
        int st = [[row objectForKey:@"state"] intValue];
        if ((st == G4_MIND_STATE_WORKING && fastChanged)
            || (st == G4_MIND_STATE_OPEN && slowChanged)) {
            [self setNeedsDisplayInRect:[self marbleRectForRow:(NSInteger)i]];
        }
    }
}

- (void)_fillRowBackgroundForIndex:(NSInteger)idx rect:(NSRect)rect selected:(BOOL)selected {
    if (selected) {
        [[NSColor colorWithCalibratedRed:0.22 green:0.47 blue:0.84 alpha:1.0] set];
    } else if ((idx % 2) == 1) {
        [[NSColor colorWithCalibratedRed:0.965 green:0.972 blue:0.985 alpha:1.0] set];
    } else {
        [[NSColor whiteColor] set];
    }
    NSRectFill(rect);
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds);
    NSUInteger count = [_rows count];
    NSUInteger i;
    NSMutableParagraphStyle *truncStyle;
    NSRect newRowRect;

    if (w <= 8.0 || NSHeight(bounds) <= 8.0) {
        return;
    }

    /* Fill any empty area below rows */
    [[NSColor colorWithCalibratedRed:0.95 green:0.96 blue:0.975 alpha:1.0] set];
    NSRectFill(dirtyRect);

    truncStyle = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [truncStyle setLineBreakMode:NSLineBreakByTruncatingTail];

    for (i = 0; i < count; i++) {
        NSRect rowRect = NSMakeRect(0.0, (CGFloat)i * G4_MIND_ROW_H, w, G4_MIND_ROW_H);
        NSRect mRect;
        NSDictionary *row;
        BOOL selected;
        int state;
        NSString *marbleID;
        NSInteger frame;
        BOOL dormant;

        if (!NSIntersectsRect(rowRect, dirtyRect)) {
            continue;
        }

        row = [_rows objectAtIndex:i];
        selected = ((NSInteger)i == _selectedIndex);
        state = [[row objectForKey:@"state"] intValue];
        marbleID = [row objectForKey:@"marble"];
        dormant = (state == G4_MIND_STATE_DORMANT);
        frame = (state == G4_MIND_STATE_WORKING)
            ? _fastFrame
            : ((state == G4_MIND_STATE_OPEN) ? _slowFrame : 0);
        mRect = [self marbleRectForRow:(NSInteger)i];

        /* Fast path: marble-only tick redraws only the 40x40 marble square. */
        if (NSContainsRect(mRect, dirtyRect)) {
            [self _fillRowBackgroundForIndex:(NSInteger)i rect:mRect selected:selected];
            [[G4MarbleCache sharedCache] drawMarbleID:marbleID
                                                frame:frame
                                              dormant:dormant
                                               inRect:mRect];
            continue;
        }

        [self _fillRowBackgroundForIndex:(NSInteger)i rect:rowRect selected:selected];

        /* Crisp 1px panel divider */
        [[NSColor colorWithCalibratedWhite:0.84 alpha:1.0] set];
        NSRectFill(NSMakeRect(0.0, NSMaxY(rowRect) - 1.0, w, 1.0));

        [[G4MarbleCache sharedCache] drawMarbleID:marbleID
                                            frame:frame
                                          dormant:dormant
                                           inRect:mRect];

        /* Text block (name + short description) */
        {
            NSString *name = [row objectForKey:@"name"];
            NSString *desc = [row objectForKey:@"status"];
            NSInteger unread = [[row objectForKey:@"unread"] intValue];
            NSString *title = (name != nil) ? name : @"";
            NSString *subline;
            CGFloat textX = NSMaxX(mRect) + 10.0;
            CGFloat textW = w - textX - 10.0;
            NSDictionary *nameAttrs;
            NSDictionary *subAttrs;
            NSColor *subColor;

            if (unread > 0) {
                title = [NSString stringWithFormat:@"%@ (%ld)", title, (long)unread];
            }
            if (state == G4_MIND_STATE_WORKING) {
                subline = @"Thinking...";
            } else if (desc != nil && [desc length] > 0) {
                subline = desc;
            } else {
                subline = @"";
            }

            if (textW > 20.0) {
                nameAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSFont boldSystemFontOfSize:13.0], NSFontAttributeName,
                    (selected ? [NSColor whiteColor] : [NSColor colorWithCalibratedWhite:0.10 alpha:1.0]),
                        NSForegroundColorAttributeName,
                    truncStyle, NSParagraphStyleAttributeName,
                    nil];
                if (selected) {
                    subColor = [NSColor colorWithCalibratedWhite:0.93 alpha:1.0];
                } else if (state == G4_MIND_STATE_WORKING) {
                    subColor = [NSColor colorWithCalibratedRed:0.16 green:0.42 blue:0.78 alpha:1.0];
                } else {
                    subColor = [NSColor colorWithCalibratedWhite:0.42 alpha:1.0];
                }
                subAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSFont systemFontOfSize:11.0], NSFontAttributeName,
                    subColor, NSForegroundColorAttributeName,
                    truncStyle, NSParagraphStyleAttributeName,
                    nil];

                [title drawInRect:NSMakeRect(textX, NSMinY(rowRect) + 10.0, textW, 18.0)
                   withAttributes:nameAttrs];
                if ([subline length] > 0) {
                    [subline drawInRect:NSMakeRect(textX, NSMinY(rowRect) + 30.0, textW, 16.0)
                         withAttributes:subAttrs];
                }
            }
        }
    }

    /* Final flat panel row: "+ New Mind..." */
    newRowRect = NSMakeRect(0.0, (CGFloat)count * G4_MIND_ROW_H, w, G4_NEW_MIND_ROW_H);
    if (NSIntersectsRect(newRowRect, dirtyRect)) {
        NSRect plusCircle;
        NSBezierPath *circle;
        CGFloat cx;
        CGFloat cy;
        NSColor *fgColor;
        NSDictionary *labelAttrs;

        [[NSColor colorWithCalibratedRed:0.945 green:0.955 blue:0.97 alpha:1.0] set];
        NSRectFill(newRowRect);
        [[NSColor colorWithCalibratedWhite:0.84 alpha:1.0] set];
        NSRectFill(NSMakeRect(0.0, NSMaxY(newRowRect) - 1.0, w, 1.0));

        fgColor = (_online && _canCreateMind)
            ? [NSColor colorWithCalibratedRed:0.20 green:0.44 blue:0.78 alpha:1.0]
            : [NSColor colorWithCalibratedWhite:0.55 alpha:1.0];

        plusCircle = NSMakeRect(17.0, NSMinY(newRowRect) + 9.0, 26.0, 26.0);
        circle = [NSBezierPath bezierPathWithOvalInRect:plusCircle];
        [[NSColor colorWithCalibratedWhite:1.0 alpha:0.85] set];
        [circle fill];
        [fgColor set];
        [circle setLineWidth:1.4];
        [circle stroke];

        cx = NSMidX(plusCircle);
        cy = NSMidY(plusCircle);
        NSRectFill(NSMakeRect(floor(cx - 5.0), floor(cy - 1.0), 11.0, 2.0));
        NSRectFill(NSMakeRect(floor(cx - 1.0), floor(cy - 5.0), 2.0, 11.0));

        labelAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSFont boldSystemFontOfSize:12.0], NSFontAttributeName,
            fgColor, NSForegroundColorAttributeName,
            truncStyle, NSParagraphStyleAttributeName,
            nil];
        [@"New Mind..." drawInRect:NSMakeRect(60.0, NSMinY(newRowRect) + 14.0, w - 70.0, 18.0)
                    withAttributes:labelAttrs];
    }
}

- (NSInteger)_rowAtPoint:(NSPoint)pt {
    NSUInteger count = [_rows count];
    CGFloat listBottom = (CGFloat)count * G4_MIND_ROW_H;

    if (pt.y < 0.0) {
        return -1;
    }
    if (pt.y < listBottom) {
        NSInteger idx = (NSInteger)floor(pt.y / G4_MIND_ROW_H);
        if (idx >= 0 && (NSUInteger)idx < count) {
            return idx;
        }
        return -1;
    }
    if (pt.y < listBottom + G4_NEW_MIND_ROW_H) {
        return (NSInteger)count; /* sentinel for "New Mind..." row */
    }
    return -1;
}

- (void)mouseDown:(NSEvent *)theEvent {
    NSPoint pt;
    NSInteger row;

    if (theEvent == nil) {
        return;
    }
    pt = [self convertPoint:[theEvent locationInWindow] fromView:nil];
    row = [self _rowAtPoint:pt];
    if (row < 0) {
        return;
    }
    if ((NSUInteger)row == [_rows count]) {
        if (_online && _canCreateMind && _delegate != nil
            && [_delegate respondsToSelector:@selector(mindsListDidClickNewMind:)]) {
            [_delegate mindsListDidClickNewMind:self];
        }
        return;
    }

    [self setSelectedIndex:row];
    {
        NSString *mid = [[_rows objectAtIndex:(NSUInteger)row] objectForKey:@"id"];
        if (_delegate != nil
            && [_delegate respondsToSelector:@selector(mindsListDidSelectMindID:)]) {
            [_delegate mindsListDidSelectMindID:mid];
        }
        if ([theEvent clickCount] >= 2 && _delegate != nil
            && [_delegate respondsToSelector:@selector(mindsList:didDoubleClickMindID:)]) {
            [_delegate mindsList:self didDoubleClickMindID:mid];
        }
    }
}

- (NSMenu *)menuForEvent:(NSEvent *)theEvent {
    NSPoint pt;
    NSInteger row;
    NSDictionary *info;
    NSString *mid;
    BOOL builtin;
    NSMenu *menu;
    NSMenuItem *mi;

    if (theEvent == nil) {
        return nil;
    }
    pt = [self convertPoint:[theEvent locationInWindow] fromView:nil];
    row = [self _rowAtPoint:pt];
    if (row < 0 || (NSUInteger)row >= [_rows count]) {
        return nil;
    }

    [self setSelectedIndex:row];
    info = [_rows objectAtIndex:(NSUInteger)row];
    mid = [info objectForKey:@"id"];
    builtin = [[info objectForKey:@"builtin"] boolValue];
    if (mid == nil) {
        return nil;
    }

    menu = [[[NSMenu alloc] initWithTitle:@"Mind"] autorelease];
    mi = [menu addItemWithTitle:@"Open Chat"
                         action:@selector(_contextOpenMind:)
                  keyEquivalent:@""];
    [mi setTarget:self];
    [mi setRepresentedObject:mid];

    if (!builtin && _online) {
        [menu addItem:[NSMenuItem separatorItem]];
        mi = [menu addItemWithTitle:@"Edit Mind..."
                             action:@selector(_contextEditMind:)
                      keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:mid];

        mi = [menu addItemWithTitle:@"Delete Mind..."
                             action:@selector(_contextDeleteMind:)
                      keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:mid];
    }
    return menu;
}

- (void)_contextOpenMind:(id)sender {
    NSString *mid = [sender representedObject];
    if (mid != nil && _delegate != nil
        && [_delegate respondsToSelector:@selector(mindsList:didDoubleClickMindID:)]) {
        [_delegate mindsList:self didDoubleClickMindID:mid];
    }
}

- (void)_contextEditMind:(id)sender {
    NSString *mid = [sender representedObject];
    if (mid != nil && _delegate != nil
        && [_delegate respondsToSelector:@selector(mindsList:didRequestEditMindID:)]) {
        [_delegate mindsList:self didRequestEditMindID:mid];
    }
}

- (void)_contextDeleteMind:(id)sender {
    NSString *mid = [sender representedObject];
    if (mid != nil && _delegate != nil
        && [_delegate respondsToSelector:@selector(mindsList:didRequestDeleteMindID:)]) {
        [_delegate mindsList:self didRequestDeleteMindID:mid];
    }
}

@end

@interface G4ChatAppController (Private)
- (void)_buildMenus;
- (void)_buildMindsWindow;
- (void)_startStatusTimer;
- (void)_stopStatusTimer;
- (void)_statusTimerFired:(NSTimer *)timer;
- (void)_reconcileMarbleTimer;
- (void)_stopMarbleTimer;
- (void)_marbleTimerFired:(NSTimer *)timer;
- (void)_setOnline:(BOOL)online;
- (void)_updateOfflineStatus;
- (void)_layoutMindsWindow;
- (void)_rebuildMindsListRows;
- (void)_updateDockBadge;
- (void)_observeBootID:(NSString *)bootID;
- (void)_startWaitIfNeeded;
- (void)_requestBuddiesList;
- (G4MindEditorController *)_ensureMindEditor;
- (G4ChatWindowController *)_activeChatWindow;
- (NSDictionary *)_buddyInfoForID:(NSString *)buddyID;
- (NSDictionary *)_selectedOrActiveMindInfo;
- (void)_requestDeleteMindID:(NSString *)mindID confirm:(BOOL)confirm;
- (void)_handleStatusResult:(G4ApiResult *)result;
- (void)_handleBuddiesResult:(G4ApiResult *)result;
- (void)_handleHistoryResult:(G4ApiResult *)result;
- (void)_handleSendResult:(G4ApiResult *)result;
- (void)_handleWaitResult:(G4ApiResult *)result;
- (void)_handleStopResult:(G4ApiResult *)result;
- (void)_handleResetResult:(G4ApiResult *)result;
- (void)_handleMindSaveResult:(G4ApiResult *)result;
- (void)_handleMindDeleteResult:(G4ApiResult *)result;
@end

@implementation G4ChatAppController

- (id)initWithApi:(G4Api *)api {
    self = [super init];
    if (self != nil) {
        _api = [api retain];
        _sounds = [[G4ChatSound alloc] init];
        _popup = [[G4ChatPopupPanel alloc] init];
        [_popup setDelegate:self];
        _mindEditor = nil;
        _actionController = [[G4ChatActionController alloc] initWithDelegate:self];

        _buddies = [[NSMutableArray alloc] init];
        _windows = [[NSMutableDictionary alloc] init];
        _unread = [[NSMutableDictionary alloc] init];
        _thinkingBuddies = [[NSMutableSet alloc] init];
        _pendingSendBuddies = [[NSMutableSet alloc] init];
        _activeTurnGen = [[NSMutableDictionary alloc] init];
        _pendingOpenMindID = nil;

        _online = NO;
        _appHidden = NO;
        _serverBootID = nil;
        _maxMinds = 12;
        _lastSeq = 0;
        _sendSeqGen = 0;
        _waitInFlight = NO;
        _waitGen = 0;
        _statusTimer = nil;
        _statusInterval = 10.0;
        _marbleTimer = nil;
        _marbleTimerInterval = 0.0;
        _animEpoch = [NSDate timeIntervalSinceReferenceDate];
        _baseAppIcon = [[NSImage imageNamed:@"NSApplicationIcon"] copy];

        [self _buildMindsWindow];
    }
    return self;
}

- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self _stopStatusTimer];
    [self _stopMarbleTimer];
    [_actionController stopObserving];
    [_actionController release];
    [_popup setDelegate:nil];
    [_popup release];
    [_mindEditor release];
    [_sounds release];
    [_api release];
    [_buddiesWindow setDelegate:nil];
    [_buddiesWindow release];
    [_buddies release];
    [_windows release];
    [_unread release];
    [_thinkingBuddies release];
    [_pendingSendBuddies release];
    [_activeTurnGen release];
    [_pendingOpenMindID release];
    [_serverBootID release];
    [_baseAppIcon release];
    [super dealloc];
}

- (NSWindow *)buddiesWindow { return _buddiesWindow; }
- (NSWindow *)mindsWindow { return _buddiesWindow; }
- (G4MindsListView *)mindsListView { return _mindsListView; }
- (G4MindEditorController *)mindEditor { return _mindEditor; }
- (G4ChatActionController *)actionController { return _actionController; }
- (NSArray *)buddies { return _buddies; }
- (BOOL)isOnline { return _online; }
- (NSInteger)lastSeq { return _lastSeq; }
- (BOOL)isMarbleTimerRunning { return (_marbleTimer != nil); }
- (NSTimeInterval)marbleTimerInterval { return _marbleTimerInterval; }
- (G4ChatPopupPanel *)popupPanel { return _popup; }

- (NSString *)statusLabelText {
    if (_statusLabel == nil || [_statusLabel isHidden]) {
        return @"";
    }
    return [_statusLabel stringValue];
}

- (void)handleStatusResultForTesting:(G4ApiResult *)result {
    [self _handleStatusResult:result];
}

- (void)handleBuddiesResultForTesting:(G4ApiResult *)result {
    [self _handleBuddiesResult:result];
}

- (void)handleWaitResultForTesting:(G4ApiResult *)result {
    _waitGen = [result generation];
    [self _handleWaitResult:result];
}

- (void)simulateAppHiddenForTesting:(BOOL)hidden {
    _appHidden = hidden;
    if (_appHidden) {
        [self _stopMarbleTimer];
    } else {
        [self _reconcileMarbleTimer];
    }
}

- (void)reconcileMarbleTimerForTesting {
    [self _rebuildMindsListRows];
    [self _reconcileMarbleTimer];
}

- (void)setStatusInterval:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _statusInterval = seconds;
    }
}

- (G4ChatWindowController *)chatWindowForBuddyID:(NSString *)buddyID {
    if (buddyID == nil) {
        return nil;
    }
    return [_windows objectForKey:buddyID];
}

- (NSInteger)totalUnreadCount {
    NSEnumerator *en = [_unread objectEnumerator];
    NSNumber *n;
    NSInteger total = 0;

    while ((n = [en nextObject]) != nil) {
        total += [n intValue];
    }
    return total;
}

/* --- Application Lifecycle --- */

- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [self _buildMenus];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [_buddiesWindow makeKeyAndOrderFront:nil];
    [_actionController startObserving];
    [self refreshStatusAndBuddies];
    [self _startStatusTimer];
    [self _reconcileMarbleTimer];
}

- (void)applicationDidHide:(NSNotification *)notification {
    (void)notification;
    _appHidden = YES;
    [self _stopMarbleTimer];
}

- (void)applicationDidUnhide:(NSNotification *)notification {
    (void)notification;
    _appHidden = NO;
    [self _reconcileMarbleTimer];
}

/* In the background the marbles hold still: the G4 has better things to do
 * (a video playing in G4 Video, say). */
- (void)applicationDidResignActive:(NSNotification *)notification {
    (void)notification;
    _appHidden = YES;
    [self _stopMarbleTimer];
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    (void)notification;
    _appHidden = NO;
    [self _reconcileMarbleTimer];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [self _stopStatusTimer];
    [self _stopMarbleTimer];
    [_actionController stopObserving];
    [_popup hide];
    [_sounds stop];
    [NSApp setApplicationIconImage:nil];
    G4LogWrite(@"chat quit");
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    if (!flag) {
        [_buddiesWindow makeKeyAndOrderFront:nil];
        [self _reconcileMarbleTimer];
    }
    return YES;
}

/* --- Menus & Minds Window --- */

- (void)_buildMenus {
    NSMenu *mainMenu;
    NSMenuItem *appItem;
    NSMenu *appMenu;
    NSMenuItem *editItem;
    NSMenu *editMenu;
    NSMenuItem *mindItem;
    NSMenu *mindMenu;
    NSMenuItem *winItem;
    NSMenu *winMenu;
    NSMenuItem *mi;
    SEL appleMenuSel;

    mainMenu = [[[NSMenu alloc] initWithTitle:@"MainMenu"] autorelease];

    /* Tiger rule: keep both app menu titles empty + call setAppleMenu:. */
    appItem = [[[NSMenuItem alloc] initWithTitle:@""
                                          action:NULL
                                   keyEquivalent:@""] autorelease];
    appMenu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [appMenu addItemWithTitle:@"About G4 Chat"
                       action:@selector(orderFrontStandardAboutPanel:)
                keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Hide G4 Chat"
                       action:@selector(hide:)
                keyEquivalent:@"h"];
    mi = [appMenu addItemWithTitle:@"Hide Others"
                            action:@selector(hideOtherApplications:)
                     keyEquivalent:@"h"];
    [mi setKeyEquivalentModifierMask:(NSCommandKeyMask | NSAlternateKeyMask)];
    [appMenu addItemWithTitle:@"Show All"
                       action:@selector(unhideAllApplications:)
                keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit G4 Chat"
                       action:@selector(terminate:)
                keyEquivalent:@"q"];
    [appItem setSubmenu:appMenu];
    [mainMenu addItem:appItem];

    editItem = [[[NSMenuItem alloc] initWithTitle:@"Edit"
                                           action:NULL
                                    keyEquivalent:@""] autorelease];
    editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [editItem setSubmenu:editMenu];
    [mainMenu addItem:editItem];

    mindItem = [[[NSMenuItem alloc] initWithTitle:@"Mind"
                                           action:NULL
                                    keyEquivalent:@""] autorelease];
    mindMenu = [[[NSMenu alloc] initWithTitle:@"Mind"] autorelease];
    mi = [mindMenu addItemWithTitle:@"New Mind..."
                             action:@selector(newMindClicked:)
                      keyEquivalent:@"n"];
    [mi setTarget:self];
    mi = [mindMenu addItemWithTitle:@"Edit Mind..."
                             action:@selector(editSelectedMindClicked:)
                      keyEquivalent:@"e"];
    [mi setTarget:self];
    mi = [mindMenu addItemWithTitle:@"Delete Mind..."
                             action:@selector(deleteSelectedMindClicked:)
                      keyEquivalent:@""];
    [mi setTarget:self];
    [mindMenu addItem:[NSMenuItem separatorItem]];
    mi = [mindMenu addItemWithTitle:@"Start Over"
                             action:@selector(startOverClicked:)
                      keyEquivalent:@"k"];
    [mi setTarget:self];
    mi = [mindMenu addItemWithTitle:@"Stop Answer"
                             action:@selector(stopAnswerClicked:)
                      keyEquivalent:@"."];
    [mi setTarget:self];
    [mindMenu addItem:[NSMenuItem separatorItem]];
    mi = [mindMenu addItemWithTitle:@"Play Sounds"
                             action:@selector(toggleSoundsClicked:)
                      keyEquivalent:@""];
    [mi setTarget:self];
    mi = [mindMenu addItemWithTitle:@"Speak Answers"
                             action:@selector(toggleSpeakClicked:)
                      keyEquivalent:@""];
    [mi setTarget:self];
    [mindMenu addItem:[NSMenuItem separatorItem]];
    mi = [mindMenu addItemWithTitle:@"Minds"
                             action:@selector(showMindsWindow:)
                      keyEquivalent:@"1"];
    [mi setTarget:self];
    [mindItem setSubmenu:mindMenu];
    [mainMenu addItem:mindItem];

    winItem = [[[NSMenuItem alloc] initWithTitle:@"Window"
                                          action:NULL
                                   keyEquivalent:@""] autorelease];
    winMenu = [[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [winMenu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [winMenu addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    [winItem setSubmenu:winMenu];
    [mainMenu addItem:winItem];

    [NSApp setMainMenu:mainMenu];
    [NSApp setWindowsMenu:winMenu];

    appleMenuSel = NSSelectorFromString(@"setAppleMenu:");
    if ([NSApp respondsToSelector:appleMenuSel]) {
        [NSApp performSelector:appleMenuSel withObject:appMenu];
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL act = [item action];
    G4ChatWindowController *active = [self _activeChatWindow];
    NSDictionary *targetMind;

    if (act == @selector(newMindClicked:)) {
        return (_online && (NSInteger)[_buddies count] < _maxMinds);
    }
    if (act == @selector(editSelectedMindClicked:)
        || act == @selector(deleteSelectedMindClicked:)) {
        targetMind = [self _selectedOrActiveMindInfo];
        return (_online && targetMind != nil
                && ![[targetMind objectForKey:@"builtin"] boolValue]);
    }
    if (act == @selector(startOverClicked:)) {
        return (_online && active != nil);
    }
    if (act == @selector(stopAnswerClicked:)) {
        return (active != nil && [active isThinking]);
    }
    if (act == @selector(toggleSoundsClicked:)) {
        [item setState:([_sounds isEnabled] ? NSOnState : NSOffState)];
        return YES;
    }
    if (act == @selector(toggleSpeakClicked:)) {
        if (active == nil) {
            [item setState:NSOffState];
            return NO;
        }
        [item setState:([active speakEnabled] ? NSOnState : NSOffState)];
        return YES;
    }
    return YES;
}

- (void)_buildMindsWindow {
    NSRect winRect;
    unsigned int mask;
    NSView *content;
    NSSize cs;

    winRect = NSMakeRect(60.0, 200.0, 290.0, 420.0);
    mask = NSTitledWindowMask
        | NSClosableWindowMask
        | NSMiniaturizableWindowMask
        | NSResizableWindowMask
        | NSTexturedBackgroundWindowMask;

    _buddiesWindow = [[NSWindow alloc] initWithContentRect:winRect
                                                 styleMask:mask
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
    [_buddiesWindow setTitle:@"Minds"];
    [_buddiesWindow setContentMinSize:NSMakeSize(240.0, 280.0)];
    [_buddiesWindow setReleasedWhenClosed:NO];
    [_buddiesWindow setDelegate:(id)self];

    content = [_buddiesWindow contentView];

    /* Flat panel Mind list (expands to fill window when online) */
    _mindsScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(10.0, 28.0, 270.0, 382.0)] autorelease];
    [_mindsScroll setHasVerticalScroller:YES];
    [_mindsScroll setHasHorizontalScroller:NO];
    [_mindsScroll setBorderType:NSBezelBorder];
    [_mindsScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    cs = [_mindsScroll contentSize];

    _mindsListView = [[[G4MindsListView alloc] initWithFrame:NSMakeRect(0.0, 0.0, cs.width, cs.height)] autorelease];
    [_mindsListView setDelegate:self];
    [_mindsListView setAutoresizingMask:NSViewWidthSizable];
    [_mindsScroll setDocumentView:_mindsListView];
    [content addSubview:_mindsScroll];

    /* Bottom connection status line (shown only while connecting or offline) */
    _statusLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(12.0, 8.0, 266.0, 15.0)] autorelease];
    [_statusLabel setEditable:NO];
    [_statusLabel setSelectable:NO];
    [_statusLabel setBezeled:NO];
    [_statusLabel setDrawsBackground:NO];
    [_statusLabel setFont:[NSFont systemFontOfSize:10.0]];
    [_statusLabel setTextColor:[NSColor colorWithCalibratedWhite:0.22 alpha:1.0]];
    [_statusLabel setStringValue:@"Connecting..."];
    [_statusLabel setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    [content addSubview:_statusLabel];
}

/* --- Minds Window Delegate --- */

- (void)windowDidResize:(NSNotification *)notification {
    if ([notification object] == _buddiesWindow) {
        [_mindsListView relayoutForWidth:[_mindsScroll contentSize].width];
    }
}

- (void)windowWillClose:(NSNotification *)notification {
    if ([notification object] == _buddiesWindow) {
        [self performSelector:@selector(_reconcileMarbleTimer)
                   withObject:nil
                   afterDelay:0.0];
    }
}

- (void)windowDidMiniaturize:(NSNotification *)notification {
    if ([notification object] == _buddiesWindow) {
        [self _reconcileMarbleTimer];
    }
}

- (void)windowDidDeminiaturize:(NSNotification *)notification {
    if ([notification object] == _buddiesWindow) {
        [self _reconcileMarbleTimer];
    }
}

/* --- Shared Low-Rate Marble Animation Timer --- */

- (void)_stopMarbleTimer {
    if (_marbleTimer != nil) {
        [_marbleTimer invalidate];
        [_marbleTimer release];
        _marbleTimer = nil;
    }
    _marbleTimerInterval = 0.0;
}

- (void)_reconcileMarbleTimer {
    BOOL mindsVisible;
    BOOL anyVisibleWorking = NO;
    BOOL anyVisibleOpen = NO;
    NSUInteger i;
    NSEnumerator *en;
    G4ChatWindowController *win;
    NSTimeInterval desired = 0.0;

    if (_appHidden) {
        [self _stopMarbleTimer];
        return;
    }

    mindsVisible = ([_buddiesWindow isVisible] && ![_buddiesWindow isMiniaturized]);

    /* Inspect Minds for visibly working or open states.
     * Marbles animate only in the visible Minds window (6 fps open, 15 fps working)
     * and in a visible chat window while thinking (15 fps). */
    for (i = 0; i < [_buddies count]; i++) {
        NSDictionary *b = [_buddies objectAtIndex:i];
        NSString *mid = [b objectForKey:@"id"];
        G4ChatWindowController *cw = (mid != nil) ? [_windows objectForKey:mid] : nil;
        BOOL winVisible = (cw != nil && [cw isWindowVisibleAndUnminiaturized]);
        BOOL working = (mid != nil && [_thinkingBuddies containsObject:mid]);

        if (working && (mindsVisible || winVisible)) {
            anyVisibleWorking = YES;
        } else if (mindsVisible && winVisible) {
            anyVisibleOpen = YES;
        }
    }

    /* Also check open windows even if _buddies hasn't populated yet */
    if (!anyVisibleWorking) {
        en = [_windows objectEnumerator];
        while ((win = [en nextObject]) != nil) {
            if ([win isWindowVisibleAndUnminiaturized]) {
                if ([win isThinking] || [_thinkingBuddies containsObject:[win buddyID]]) {
                    anyVisibleWorking = YES;
                    break;
                }
                if (mindsVisible) {
                    anyVisibleOpen = YES;
                }
            }
        }
    }

    if (anyVisibleWorking) {
        desired = 1.0 / G4_MARBLE_FAST_FPS;
    } else if (anyVisibleOpen) {
        desired = 1.0 / G4_MARBLE_SLOW_FPS;
    }

    if (desired <= 0.0) {
        [self _stopMarbleTimer];
        return;
    }

    if (_marbleTimer != nil && fabs(_marbleTimerInterval - desired) < 0.005) {
        return;
    }

    [self _stopMarbleTimer];
    _marbleTimerInterval = desired;
    _marbleTimer = [[NSTimer timerWithTimeInterval:desired
                                            target:self
                                          selector:@selector(_marbleTimerFired:)
                                          userInfo:nil
                                           repeats:YES] retain];
    [[NSRunLoop currentRunLoop] addTimer:_marbleTimer forMode:NSDefaultRunLoopMode];
}

- (void)_marbleTimerFired:(NSTimer *)timer {
    NSTimeInterval elapsed;
    NSInteger slowFrame;
    NSInteger fastFrame;
    NSEnumerator *en;
    G4ChatWindowController *win;

    (void)timer;
    if (_appHidden) {
        [self _stopMarbleTimer];
        return;
    }

    elapsed = [NSDate timeIntervalSinceReferenceDate] - _animEpoch;
    if (elapsed < 0.0) {
        elapsed = 0.0;
    }
    slowFrame = ((NSInteger)floor(elapsed * G4_MARBLE_SLOW_FPS)) % G4_MARBLE_FRAME_COUNT;
    fastFrame = ((NSInteger)floor(elapsed * G4_MARBLE_FAST_FPS)) % G4_MARBLE_FRAME_COUNT;

    if ([_buddiesWindow isVisible] && ![_buddiesWindow isMiniaturized]) {
        [_mindsListView advanceToSlowFrame:slowFrame fastFrame:fastFrame];
    }

    en = [_windows objectEnumerator];
    while ((win = [en nextObject]) != nil) {
        if ([win isWindowVisibleAndUnminiaturized]) {
            [win updateMarbleAnimationWithSlowFrame:slowFrame fastFrame:fastFrame];
        }
    }
}

/* --- Status Polling & UI Sync --- */

- (void)_startStatusTimer {
    NSRunLoop *rl;

    [self _stopStatusTimer];
    _statusTimer = [[NSTimer timerWithTimeInterval:_statusInterval
                                            target:self
                                          selector:@selector(_statusTimerFired:)
                                          userInfo:nil
                                           repeats:YES] retain];
    rl = [NSRunLoop currentRunLoop];
    [rl addTimer:_statusTimer forMode:NSDefaultRunLoopMode];
    [rl addTimer:_statusTimer forMode:NSEventTrackingRunLoopMode];
    [rl addTimer:_statusTimer forMode:NSModalPanelRunLoopMode];
}

- (void)_stopStatusTimer {
    if (_statusTimer != nil) {
        [_statusTimer invalidate];
        [_statusTimer release];
        _statusTimer = nil;
    }
}

- (void)_statusTimerFired:(NSTimer *)timer {
    (void)timer;
    [_api requestChatPath:@"status"
                   method:@"GET"
                     body:nil
                  timeout:8.0
                     kind:@"chat_status"
                contextID:@""
               generation:_sendSeqGen
                   target:self
                   action:@selector(_handleStatusResult:)];
}

- (void)_requestBuddiesList {
    [_api requestChatPath:@"buddies"
                   method:@"GET"
                     body:nil
                  timeout:8.0
                     kind:@"chat_buddies"
                contextID:@""
               generation:0
                   target:self
                   action:@selector(_handleBuddiesResult:)];
}

- (void)refreshStatusAndBuddies {
    [_api requestChatPath:@"status"
                   method:@"GET"
                     body:nil
                  timeout:8.0
                     kind:@"chat_status"
                contextID:@""
               generation:_sendSeqGen
                   target:self
                   action:@selector(_handleStatusResult:)];
    [self _requestBuddiesList];
}

- (void)_setOnline:(BOOL)online {
    NSEnumerator *en;
    G4ChatWindowController *win;

    _online = online;
    [self _updateOfflineStatus];
    [self _rebuildMindsListRows];

    en = [_windows objectEnumerator];
    while ((win = [en nextObject]) != nil) {
        [win setOnline:_online];
    }
}

- (void)_layoutMindsWindow {
    NSRect cb;
    CGFloat bottomY;

    if (_buddiesWindow == nil || _mindsScroll == nil) {
        return;
    }
    cb = [[_buddiesWindow contentView] bounds];
    bottomY = (_statusLabel != nil && ![_statusLabel isHidden]) ? 28.0 : 10.0;
    [_mindsScroll setFrame:NSMakeRect(10.0,
                                      bottomY,
                                      NSWidth(cb) - 20.0,
                                      NSHeight(cb) - bottomY - 10.0)];
    [_mindsListView relayoutForWidth:[_mindsScroll contentSize].width];
}

- (void)_updateOfflineStatus {
    if (_statusLabel == nil) {
        return;
    }
    if (_online) {
        [_statusLabel setStringValue:@""];
        [_statusLabel setHidden:YES];
    } else {
        [_statusLabel setStringValue:@"Offline - service unreachable"];
        [_statusLabel setHidden:NO];
    }
    [self _layoutMindsWindow];
}

- (void)_rebuildMindsListRows {
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:[_buddies count]];
    NSUInteger i;
    BOOL canCreate = ((NSInteger)[_buddies count] < _maxMinds);

    for (i = 0; i < [_buddies count]; i++) {
        NSDictionary *b = [_buddies objectAtIndex:i];
        NSString *mid = [b objectForKey:@"id"];
        NSString *marble = [b objectForKey:@"marble"];
        G4ChatWindowController *cw = (mid != nil) ? [_windows objectForKey:mid] : nil;
        NSNumber *un = (mid != nil) ? [_unread objectForKey:mid] : nil;
        int state = G4_MIND_STATE_DORMANT;

        if (mid != nil && [_thinkingBuddies containsObject:mid]) {
            state = G4_MIND_STATE_WORKING;
        } else if (cw != nil && [cw isWindowVisibleAndUnminiaturized]) {
            state = G4_MIND_STATE_OPEN;
        }
        if (![G4MarbleCache isValidMarbleID:marble]) {
            marble = [G4MarbleCache defaultMarbleForMindID:mid];
        }

        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            (mid != nil ? mid : @""), @"id",
            ([b objectForKey:@"name"] != nil ? [b objectForKey:@"name"] : @""), @"name",
            ([b objectForKey:@"status"] != nil ? [b objectForKey:@"status"] : @""), @"status",
            marble, @"marble",
            [NSNumber numberWithBool:[[b objectForKey:@"builtin"] boolValue]], @"builtin",
            [NSNumber numberWithInt:state], @"state",
            [NSNumber numberWithInt:(un != nil ? [un intValue] : 0)], @"unread",
            nil]];
    }

    [_mindsListView setRows:rows online:_online canCreateMind:canCreate];
}

- (void)_updateDockBadge {
    NSInteger count = [self totalUnreadCount];
    NSImage *badged;
    NSRect badgeRect;
    NSBezierPath *circle;
    NSString *label;
    NSDictionary *attrs;
    NSSize ts;

    if (count <= 0) {
        [NSApp setApplicationIconImage:nil];
        return;
    }
    if (_baseAppIcon == nil) {
        return;
    }

    badged = [[NSImage alloc] initWithSize:NSMakeSize(128.0, 128.0)];
    [badged lockFocus];
    [_baseAppIcon drawInRect:NSMakeRect(0.0, 0.0, 128.0, 128.0)
                    fromRect:NSZeroRect
                   operation:NSCompositeSourceOver
                    fraction:1.0];

    badgeRect = NSMakeRect(76.0, 76.0, 46.0, 46.0);
    circle = [NSBezierPath bezierPathWithOvalInRect:badgeRect];
    [[NSColor colorWithCalibratedRed:0.86 green:0.12 blue:0.14 alpha:1.0] set];
    [circle fill];
    [[NSColor whiteColor] set];
    [circle setLineWidth:3.0];
    [circle stroke];

    label = (count > 99) ? @"99+" : [NSString stringWithFormat:@"%ld", (long)count];
    attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSFont boldSystemFontOfSize:22.0], NSFontAttributeName,
        [NSColor whiteColor], NSForegroundColorAttributeName,
        nil];
    ts = [label sizeWithAttributes:attrs];
    [label drawAtPoint:NSMakePoint(
        floor(NSMidX(badgeRect) - ts.width * 0.5),
        floor(NSMidY(badgeRect) - ts.height * 0.5))
        withAttributes:attrs];

    [badged unlockFocus];
    [NSApp setApplicationIconImage:badged];
    [badged release];
}

- (void)_observeBootID:(NSString *)bootID {
    NSEnumerator *en;
    G4ChatWindowController *win;

    if (bootID == nil || ![bootID isKindOfClass:[NSString class]] || [bootID length] == 0) {
        return;
    }
    if (_serverBootID == nil) {
        _serverBootID = [bootID copy];
        return;
    }
    if ([_serverBootID isEqualToString:bootID]) {
        return;
    }

    /* Server restarted: seq resets to 0 and any previously running turns ended. */
    G4LogWrite(@"chat server_restarted");
    [_serverBootID release];
    _serverBootID = [bootID copy];
    _lastSeq = 0;
    _waitInFlight = NO;
    _waitGen += 1;
    [_thinkingBuddies removeAllObjects];
    [_pendingSendBuddies removeAllObjects];
    [_activeTurnGen removeAllObjects];

    en = [_windows objectEnumerator];
    while ((win = [en nextObject]) != nil) {
        if ([win isThinking]) {
            [win handleErrorMessage:@"Chat service restarted on the Pi. Please try again."];
        }
    }
    [self _rebuildMindsListRows];
    [self _reconcileMarbleTimer];
}

/* --- API Handlers --- */

- (void)_handleStatusResult:(G4ApiResult *)result {
    NSDictionary *pl;
    NSNumber *maxM;
    NSNumber *seqNum;
    NSArray *active;
    BOOL wasOnline = _online;

    if (![result ok]) {
        G4LogWrite(@"chat status_offline code=%@",
            ([result errorCode] != nil ? [result errorCode] : @"offline"));
        [self _setOnline:NO];
        return;
    }

    pl = [result plist];
    [self _observeBootID:[pl objectForKey:@"boot_id"]];

    maxM = [pl objectForKey:@"max_minds"];
    seqNum = [pl objectForKey:@"seq"];
    active = [pl objectForKey:@"active_buddies"];

    if (maxM != nil && [maxM respondsToSelector:@selector(intValue)]) {
        NSInteger m = [maxM intValue];
        if (m >= 3) {
            _maxMinds = m;
        }
    }
    if (seqNum != nil && [seqNum respondsToSelector:@selector(intValue)]) {
        NSInteger s = [seqNum intValue];
        if (s < _lastSeq) {
            _lastSeq = s;
        } else if (_lastSeq == 0 && s > 0 && [_thinkingBuddies count] == 0) {
            _lastSeq = s;
        }
    }
    if ([active isKindOfClass:[NSArray class]] && [result generation] == _sendSeqGen) {
        NSMutableSet *nextActive = [NSMutableSet setWithArray:active];
        [nextActive unionSet:_pendingSendBuddies];
        [_thinkingBuddies setSet:nextActive];
    }

    [self _setOnline:YES];
    if (!wasOnline && [_buddies count] == 0) {
        [self _requestBuddiesList];
    }
    [self _reconcileMarbleTimer];
    [self _startWaitIfNeeded];
}

- (void)_handleBuddiesResult:(G4ApiResult *)result {
    NSDictionary *pl;
    NSArray *list;
    NSNumber *maxM;
    NSUInteger i;
    NSString *openAfter;

    if (![result ok]) {
        [self _setOnline:NO];
        return;
    }
    pl = [result plist];
    list = [pl objectForKey:@"buddies"];
    if (![list isKindOfClass:[NSArray class]]) {
        list = [pl objectForKey:@"minds"];
    }
    if (![list isKindOfClass:[NSArray class]]) {
        return;
    }
    maxM = [pl objectForKey:@"max_minds"];
    if (maxM != nil && [maxM respondsToSelector:@selector(intValue)]) {
        NSInteger m = [maxM intValue];
        if (m >= 3) {
            _maxMinds = m;
        }
    }

    [_buddies removeAllObjects];
    [_buddies addObjectsFromArray:list];
    for (i = 0; i < [_buddies count]; i++) {
        NSDictionary *b = [_buddies objectAtIndex:i];
        NSString *bid = [b objectForKey:@"id"];
        G4ChatWindowController *win;

        if ([[b objectForKey:@"thinking"] boolValue] && bid != nil) {
            [_thinkingBuddies addObject:bid];
        }
        win = (bid != nil) ? [_windows objectForKey:bid] : nil;
        if (win != nil) {
            [win updateMindMetadataWithName:[b objectForKey:@"name"]
                                     status:[b objectForKey:@"status"]
                                     marble:[b objectForKey:@"marble"]
                                      voice:[b objectForKey:@"voice"]];
        }
    }

    [self _setOnline:YES];
    [self _reconcileMarbleTimer];
    G4LogWrite(@"chat minds_loaded count=%lu", (unsigned long)[_buddies count]);
    [self _startWaitIfNeeded];

    if (_pendingOpenMindID != nil) {
        openAfter = [_pendingOpenMindID autorelease];
        _pendingOpenMindID = nil;
        [self openChatForBuddyID:openAfter];
    }
}

- (NSDictionary *)_buddyInfoForID:(NSString *)buddyID {
    NSUInteger i;

    if (buddyID == nil) {
        return nil;
    }
    for (i = 0; i < [_buddies count]; i++) {
        NSDictionary *b = [_buddies objectAtIndex:i];
        if ([[b objectForKey:@"id"] isEqualToString:buddyID]) {
            return b;
        }
    }
    return nil;
}

- (void)openChatForBuddyID:(NSString *)buddyID {
    G4ChatWindowController *win;
    NSDictionary *info;
    NSString *path;

    if (buddyID == nil || [buddyID length] == 0) {
        return;
    }
    win = [_windows objectForKey:buddyID];
    if (win == nil) {
        info = [self _buddyInfoForID:buddyID];
        win = [[G4ChatWindowController alloc]
            initWithBuddyID:buddyID
                       name:(info != nil ? [info objectForKey:@"name"] : buddyID)
                     status:(info != nil ? [info objectForKey:@"status"] : @"")
                     marble:(info != nil ? [info objectForKey:@"marble"] : nil)
                      voice:(info != nil ? [info objectForKey:@"voice"] : @"")
                   delegate:self];
        [win setOnline:_online];
        [_windows setObject:win forKey:buddyID];
        [win release];
    }

    [_unread removeObjectForKey:buddyID];
    [self _updateDockBadge];
    [win showWindowAndFocus];
    [self _rebuildMindsListRows];
    [self _reconcileMarbleTimer];

    path = [NSString stringWithFormat:@"history?buddy=%@", [G4Api percentEncode:buddyID]];
    [_api requestChatPath:path
                   method:@"GET"
                     body:nil
                  timeout:10.0
                     kind:@"chat_history"
                contextID:buddyID
               generation:0
                   target:self
                   action:@selector(_handleHistoryResult:)];
}

- (void)_handleHistoryResult:(G4ApiResult *)result {
    NSString *bid = [result contextID];
    G4ChatWindowController *win = [_windows objectForKey:bid];
    NSDictionary *pl;
    NSArray *msgs;
    BOOL thinking;
    NSNumber *seqNum;

    if (win == nil) {
        return;
    }
    if (![result ok]) {
        [win handleErrorMessage:[result errorMessage]];
        return;
    }
    pl = [result plist];
    [self _observeBootID:[pl objectForKey:@"boot_id"]];
    msgs = [pl objectForKey:@"messages"];
    thinking = [[pl objectForKey:@"thinking"] boolValue];
    seqNum = [pl objectForKey:@"seq"];
    if (seqNum != nil && [seqNum respondsToSelector:@selector(intValue)]) {
        NSInteger s = [seqNum intValue];
        if (s > _lastSeq) {
            _lastSeq = s;
        }
    }
    if (thinking && bid != nil) {
        [_thinkingBuddies addObject:bid];
    }
    [win loadMessages:([msgs isKindOfClass:[NSArray class]] ? msgs : [NSArray array])
             thinking:thinking];
    [self _rebuildMindsListRows];
    [self _reconcileMarbleTimer];
    [self _startWaitIfNeeded];
}

/* --- Sending, Long-Polling, Stopping, Resetting --- */

- (void)chatWindow:(G4ChatWindowController *)win didSubmitText:(NSString *)text {
    NSString *bid = [win buddyID];
    NSDictionary *binfo = [self _buddyInfoForID:bid];
    BOOL actionsEnabled = (binfo != nil && [[binfo objectForKey:@"actions"] boolValue]);
    NSMutableString *body;

    [win appendUserMessage:text];
    [win beginThinking];
    [_sounds playSent];

    _sendSeqGen += 1;
    [_pendingSendBuddies addObject:bid];
    [_thinkingBuddies addObject:bid];
    [self _rebuildMindsListRows];
    [self _reconcileMarbleTimer];

    body = [NSMutableString stringWithFormat:@"buddy=%@&text=%@",
        [G4Api percentEncode:bid],
        [G4Api percentEncode:text]];
    if (actionsEnabled && _actionController != nil) {
        NSString *stateJSON = [_actionController currentMusicStateJSON];
        if (stateJSON != nil && [stateJSON length] > 0) {
            [body appendFormat:@"&state=%@", [G4Api percentEncode:stateJSON]];
        }
    }
    G4LogWrite(@"chat send mind=%@ chars=%lu", bid, (unsigned long)[text length]);

    [_api requestChatPath:@"send"
                   method:@"POST"
                     body:body
                  timeout:15.0
                     kind:@"chat_send"
                contextID:bid
               generation:_sendSeqGen
                   target:self
                   action:@selector(_handleSendResult:)];
}

- (void)_handleSendResult:(G4ApiResult *)result {
    NSString *bid = [result contextID];
    G4ChatWindowController *win = [_windows objectForKey:bid];
    NSDictionary *pl;
    NSNumber *newConv;
    NSNumber *seqNum;

    [_pendingSendBuddies removeObject:bid];
    if (![result ok]) {
        [_thinkingBuddies removeObject:bid];
        [self _rebuildMindsListRows];
        [self _reconcileMarbleTimer];
        G4LogWrite(@"chat send_error mind=%@ code=%@",
            bid, ([result errorCode] != nil ? [result errorCode] : @"error"));
        if (win != nil) {
            [win handleErrorMessage:[result errorMessage]];
        }
        return;
    }

    pl = [result plist];
    [self _observeBootID:[pl objectForKey:@"boot_id"]];
    newConv = [pl objectForKey:@"new_conversation"];
    seqNum = [pl objectForKey:@"seq"];
    if (seqNum != nil && [seqNum respondsToSelector:@selector(intValue)]) {
        NSInteger s = [seqNum intValue];
        if (s < _lastSeq) {
            _lastSeq = s;
        }
    }
    {
        NSNumber *tg = [pl objectForKey:@"turn_gen"];
        if (tg != nil && [tg respondsToSelector:@selector(intValue)] && bid != nil) {
            [_activeTurnGen setObject:[NSNumber numberWithInt:[tg intValue]] forKey:bid];
        }
    }
    if (newConv != nil && [newConv boolValue] && win != nil) {
        [win appendSystemLine:@"New conversation"];
    }
    [self _startWaitIfNeeded];
}

- (void)_startWaitIfNeeded {
    NSString *path;

    if (!_online || _waitInFlight || [_thinkingBuddies count] == 0) {
        return;
    }
    _waitInFlight = YES;
    _waitGen += 1;
    path = [NSString stringWithFormat:@"wait?since=%ld", (long)_lastSeq];
    [_api requestChatPath:path
                   method:@"GET"
                     body:nil
                  timeout:20.0
                     kind:@"chat_wait"
                contextID:@""
               generation:_waitGen
                   target:self
                   action:@selector(_handleWaitResult:)];
}

- (void)_handleWaitResult:(G4ApiResult *)result {
    NSDictionary *pl;
    NSNumber *seqNum;
    NSArray *events;
    NSUInteger i;

    if ([result generation] != _waitGen) {
        return;
    }
    _waitInFlight = NO;

    if (![result ok]) {
        G4LogWrite(@"chat wait_error code=%@",
            ([result errorCode] != nil ? [result errorCode] : @"error"));
        [self _setOnline:NO];
        return;
    }

    pl = [result plist];
    [self _observeBootID:[pl objectForKey:@"boot_id"]];
    seqNum = [pl objectForKey:@"seq"];
    if (seqNum != nil && [seqNum respondsToSelector:@selector(intValue)]) {
        NSInteger s = [seqNum intValue];
        if (s > _lastSeq) {
            _lastSeq = s;
        }
    }

    events = [pl objectForKey:@"events"];
    if ([events isKindOfClass:[NSArray class]]) {
        NSMutableSet *justFinished = [NSMutableSet set];
        for (i = 0; i < [events count]; i++) {
            NSDictionary *ev = [events objectAtIndex:i];
            NSString *bid = [ev objectForKey:@"buddy"];
            NSString *etype = [ev objectForKey:@"type"];
            G4ChatWindowController *win = (bid != nil) ? [_windows objectForKey:bid] : nil;

            if (bid == nil || etype == nil) {
                continue;
            }
            if ([etype isEqualToString:@"delta"]) {
                NSString *txt = [ev objectForKey:@"text"];
                if (win != nil && [txt isKindOfClass:[NSString class]]) {
                    [win handleDeltaText:txt];
                }
            } else if ([etype isEqualToString:@"searching"]) {
                G4LogWrite(@"chat searching mind=%@", bid);
                if (win != nil) {
                    [win handleSearching];
                }
            } else if ([etype isEqualToString:@"done"]) {
                NSString *rawTxt = [ev objectForKey:@"text"];
                NSString *txt = [G4ChatActionController stripRawActionLines:rawTxt];
                NSString *actionNote = [ev objectForKey:@"action_note"];
                BOOL stopped = [[ev objectForKey:@"stopped"] boolValue];
                BOOL inBackground = (win == nil || ![win isWindowActiveAndVisible]);

                [_thinkingBuddies removeObject:bid];
                [justFinished addObject:bid];
                G4LogWrite(@"chat done mind=%@ stopped=%d", bid, (stopped ? 1 : 0));
                if (win != nil) {
                    [win handleDoneWithText:txt stopped:stopped];
                    if ([actionNote isKindOfClass:[NSString class]] && [actionNote length] > 0) {
                        [win appendSystemLine:actionNote];
                    }
                }
                if (!stopped) {
                    [_sounds playReceived];
                    if (inBackground && txt != nil && [txt length] > 0) {
                        NSNumber *cur = [_unread objectForKey:bid];
                        NSInteger nextU = (cur != nil ? [cur intValue] : 0) + 1;
                        NSDictionary *binfo = [self _buddyInfoForID:bid];
                        NSString *bname = (binfo != nil ? [binfo objectForKey:@"name"] : bid);

                        [_unread setObject:[NSNumber numberWithInt:(int)nextU] forKey:bid];
                        [self _updateDockBadge];
                        [_popup showForBuddyID:bid buddyName:bname firstLine:txt];
                    }
                }
            } else if ([etype isEqualToString:@"action"]) {
                NSDictionary *actObj = [ev objectForKey:@"action"];
                NSDictionary *binfo = [self _buddyInfoForID:bid];
                BOOL actionsAllowed = (binfo != nil && [[binfo objectForKey:@"actions"] boolValue]);
                NSNumber *evGen = [ev objectForKey:@"turn_gen"];
                NSNumber *curGen = [_activeTurnGen objectForKey:bid];
                BOOL activeOrJustDone = ([justFinished containsObject:bid]
                                         || [_thinkingBuddies containsObject:bid]);
                BOOL genMismatch = (evGen != nil && curGen != nil
                                    && [evGen respondsToSelector:@selector(intValue)]
                                    && [evGen intValue] != [curGen intValue]);
                NSString *note = nil;

                /* Never execute a stale action from an earlier turn. */
                if (!activeOrJustDone || genMismatch) {
                    G4LogWrite(@"chat action_stale_ignored mind=%@", bid);
                    continue;
                }

                [_actionController dispatchServerAction:actObj
                                              forMindID:bid
                                         actionsAllowed:actionsAllowed
                                                noteOut:&note];
                if (win != nil && note != nil && [note length] > 0) {
                    [win appendSystemLine:note];
                }
            } else if ([etype isEqualToString:@"error"]) {
                NSString *msg = [ev objectForKey:@"message"];
                NSString *code = [ev objectForKey:@"code"];

                [_thinkingBuddies removeObject:bid];
                G4LogWrite(@"chat turn_error mind=%@ code=%@",
                    bid, (code != nil ? code : @"error"));
                if (win != nil) {
                    [win handleErrorMessage:msg];
                }
            }
        }
    }

    [self _rebuildMindsListRows];
    [self _reconcileMarbleTimer];
    [self _startWaitIfNeeded];
}

- (void)chatWindowDidRequestStop:(G4ChatWindowController *)win {
    NSString *bid = [win buddyID];
    NSString *body = [NSString stringWithFormat:@"buddy=%@", [G4Api percentEncode:bid]];

    G4LogWrite(@"chat stop mind=%@", bid);
    [_api requestChatPath:@"stop"
                   method:@"POST"
                     body:body
                  timeout:8.0
                     kind:@"chat_stop"
                contextID:bid
               generation:0
                   target:self
                   action:@selector(_handleStopResult:)];
}

- (void)_handleStopResult:(G4ApiResult *)result {
    (void)result;
    [self _startWaitIfNeeded];
}

- (void)chatWindowDidBecomeActive:(G4ChatWindowController *)win {
    NSString *bid = [win buddyID];

    if (bid != nil && [_unread objectForKey:bid] != nil) {
        [_unread removeObjectForKey:bid];
        [self _updateDockBadge];
        [self _rebuildMindsListRows];
    }
}

- (void)chatWindowVisibilityDidChange:(G4ChatWindowController *)win {
    (void)win;
    [self _rebuildMindsListRows];
    [self _reconcileMarbleTimer];
}

- (void)chatPopupDidClickBuddyID:(NSString *)buddyID {
    [NSApp activateIgnoringOtherApps:YES];
    [self openChatForBuddyID:buddyID];
}

- (void)actionController:(G4ChatActionController *)ctrl
             didEmitNote:(NSString *)note
               forMindID:(NSString *)mindID {
    G4ChatWindowController *win;

    (void)ctrl;
    if (mindID == nil || note == nil || [note length] == 0) {
        return;
    }
    win = [_windows objectForKey:mindID];
    if (win != nil) {
        [win appendSystemLine:note];
    }
}

/* --- Minds List Delegate & Mind Editor CRUD --- */

- (G4MindEditorController *)_ensureMindEditor {
    if (_mindEditor == nil) {
        _mindEditor = [[G4MindEditorController alloc] initWithDelegate:self];
    }
    return _mindEditor;
}

- (void)mindsListDidSelectMindID:(NSString *)mindID {
    (void)mindID;
}

- (void)mindsList:(G4MindsListView *)list didDoubleClickMindID:(NSString *)mindID {
    (void)list;
    [self openChatForBuddyID:mindID];
}

- (void)mindsListDidClickNewMind:(G4MindsListView *)list {
    (void)list;
    [self newMindClicked:nil];
}

- (void)mindsList:(G4MindsListView *)list didRequestEditMindID:(NSString *)mindID {
    NSDictionary *info = [self _buddyInfoForID:mindID];
    (void)list;
    if (info == nil || [[info objectForKey:@"builtin"] boolValue]) {
        return;
    }
    [[self _ensureMindEditor] openForEditingMind:info];
}

- (void)mindsList:(G4MindsListView *)list didRequestDeleteMindID:(NSString *)mindID {
    (void)list;
    [self _requestDeleteMindID:mindID confirm:YES];
}

- (void)mindEditor:(G4MindEditorController *)editor
   didSubmitFields:(NSDictionary *)fields
     editingMindID:(NSString *)mindID {
    NSMutableString *body;
    NSString *path;
    NSString *name = [fields objectForKey:@"name"];
    NSString *status = [fields objectForKey:@"status"];
    NSString *instructions = [fields objectForKey:@"instructions"];
    NSString *marble = [fields objectForKey:@"marble"];
    NSString *voice = [fields objectForKey:@"voice"];
    BOOL webSearch = [[fields objectForKey:@"web_search"] boolValue];
    BOOL actions = [[fields objectForKey:@"actions"] boolValue];

    (void)editor;
    body = [NSMutableString stringWithFormat:
        @"name=%@&status=%@&instructions=%@&marble=%@&web_search=%@&actions=%@&voice=%@",
        [G4Api percentEncode:(name != nil ? name : @"")],
        [G4Api percentEncode:(status != nil ? status : @"")],
        [G4Api percentEncode:(instructions != nil ? instructions : @"")],
        [G4Api percentEncode:(marble != nil ? marble : @"blue2")],
        (webSearch ? @"1" : @"0"),
        (actions ? @"1" : @"0"),
        [G4Api percentEncode:(voice != nil ? voice : @"")]];

    if (mindID != nil && [mindID length] > 0) {
        [body appendFormat:@"&id=%@", [G4Api percentEncode:mindID]];
        path = @"minds/update";
        G4LogWrite(@"chat mind_update id=%@", mindID);
    } else {
        path = @"minds/create";
        G4LogWrite(@"chat mind_create");
    }

    [_api requestChatPath:path
                   method:@"POST"
                     body:body
                  timeout:12.0
                     kind:path
                contextID:(mindID != nil ? mindID : @"")
               generation:0
                   target:self
                   action:@selector(_handleMindSaveResult:)];
}

- (void)_handleMindSaveResult:(G4ApiResult *)result {
    NSDictionary *pl;
    NSDictionary *mind;
    NSString *mid;
    BOOL isCreate;

    if (![result ok]) {
        G4LogWrite(@"chat mind_save_error code=%@",
            ([result errorCode] != nil ? [result errorCode] : @"error"));
        if (_mindEditor != nil) {
            [_mindEditor setSaving:NO];
            [_mindEditor showErrorMessage:[result errorMessage]];
        }
        return;
    }

    pl = [result plist];
    mind = [pl objectForKey:@"mind"];
    mid = [mind isKindOfClass:[NSDictionary class]] ? [mind objectForKey:@"id"] : nil;
    isCreate = [[result requestKind] isEqualToString:@"minds/create"];

    if (_mindEditor != nil) {
        [_mindEditor closeEditor];
    }
    if (isCreate && mid != nil && [mid length] > 0) {
        [_pendingOpenMindID release];
        _pendingOpenMindID = [mid copy];
    }
    [self _requestBuddiesList];
}

- (void)mindEditor:(G4MindEditorController *)editor
    didRequestDeleteMindID:(NSString *)mindID {
    (void)editor;
    [self _requestDeleteMindID:mindID confirm:YES];
}

- (void)_requestDeleteMindID:(NSString *)mindID confirm:(BOOL)confirm {
    NSDictionary *info;
    NSString *name;
    NSString *body;

    if (mindID == nil || [mindID length] == 0) {
        return;
    }
    info = [self _buddyInfoForID:mindID];
    if (info != nil && [[info objectForKey:@"builtin"] boolValue]) {
        return;
    }
    name = (info != nil && [info objectForKey:@"name"] != nil)
        ? [info objectForKey:@"name"]
        : mindID;

    if (confirm) {
        NSInteger btn = NSRunAlertPanel(
            @"Delete Mind?",
            @"Delete \"%@\" and its chat history? This cannot be undone.",
            @"Delete",
            @"Cancel",
            nil,
            name);
        if (btn != NSAlertDefaultReturn) {
            return;
        }
    }

    if (_mindEditor != nil && [[_mindEditor editingMindID] isEqualToString:mindID]) {
        [_mindEditor setSaving:YES];
    }
    G4LogWrite(@"chat mind_delete id=%@", mindID);
    body = [NSString stringWithFormat:@"id=%@", [G4Api percentEncode:mindID]];
    [_api requestChatPath:@"minds/delete"
                   method:@"POST"
                     body:body
                  timeout:12.0
                     kind:@"minds/delete"
                contextID:mindID
               generation:0
                   target:self
                   action:@selector(_handleMindDeleteResult:)];
}

- (void)_handleMindDeleteResult:(G4ApiResult *)result {
    NSString *mid = [result contextID];
    G4ChatWindowController *win;

    if (![result ok]) {
        G4LogWrite(@"chat mind_delete_error id=%@ code=%@",
            mid, ([result errorCode] != nil ? [result errorCode] : @"error"));
        if (_mindEditor != nil && [[_mindEditor editingMindID] isEqualToString:mid]) {
            [_mindEditor setSaving:NO];
            [_mindEditor showErrorMessage:[result errorMessage]];
        }
        return;
    }

    if (_mindEditor != nil && [[_mindEditor editingMindID] isEqualToString:mid]) {
        [_mindEditor closeEditor];
    }

    win = (mid != nil) ? [_windows objectForKey:mid] : nil;
    if (win != nil) {
        [win stopSpeaking];
        [[win window] orderOut:nil];
        [_windows removeObjectForKey:mid];
    }
    if (mid != nil) {
        [_unread removeObjectForKey:mid];
        [_thinkingBuddies removeObject:mid];
        [_pendingSendBuddies removeObject:mid];
    }
    [self _updateDockBadge];
    [self _requestBuddiesList];
}

/* --- Menu & UI Actions --- */

- (G4ChatWindowController *)_activeChatWindow {
    NSWindow *kw = [NSApp keyWindow];
    NSEnumerator *en;
    G4ChatWindowController *win;

    if (kw == nil) {
        return nil;
    }
    en = [_windows objectEnumerator];
    while ((win = [en nextObject]) != nil) {
        if ([win window] == kw) {
            return win;
        }
    }
    return nil;
}

- (NSDictionary *)_selectedOrActiveMindInfo {
    G4ChatWindowController *active = [self _activeChatWindow];
    NSString *mid;

    if (active != nil) {
        return [self _buddyInfoForID:[active buddyID]];
    }
    mid = [_mindsListView selectedMindID];
    return [self _buddyInfoForID:mid];
}

- (void)showBuddiesWindow:(id)sender {
    [self showMindsWindow:sender];
}

- (void)showMindsWindow:(id)sender {
    (void)sender;
    [_buddiesWindow makeKeyAndOrderFront:nil];
    [self _reconcileMarbleTimer];
}

- (void)newMindClicked:(id)sender {
    (void)sender;
    if (!_online || (NSInteger)[_buddies count] >= _maxMinds) {
        return;
    }
    [[self _ensureMindEditor] openForNewMind];
}

- (void)editSelectedMindClicked:(id)sender {
    NSDictionary *info = [self _selectedOrActiveMindInfo];

    (void)sender;
    if (!_online || info == nil || [[info objectForKey:@"builtin"] boolValue]) {
        return;
    }
    [[self _ensureMindEditor] openForEditingMind:info];
}

- (void)deleteSelectedMindClicked:(id)sender {
    NSDictionary *info = [self _selectedOrActiveMindInfo];

    (void)sender;
    if (!_online || info == nil || [[info objectForKey:@"builtin"] boolValue]) {
        return;
    }
    [self _requestDeleteMindID:[info objectForKey:@"id"] confirm:YES];
}

- (void)startOverClicked:(id)sender {
    G4ChatWindowController *win = [self _activeChatWindow];
    NSString *bid;
    NSString *body;

    (void)sender;
    if (win == nil) {
        return;
    }
    bid = [win buddyID];
    [_thinkingBuddies removeObject:bid];
    [win clearHistory];
    [self _rebuildMindsListRows];
    [self _reconcileMarbleTimer];

    G4LogWrite(@"chat reset mind=%@", bid);
    body = [NSString stringWithFormat:@"buddy=%@", [G4Api percentEncode:bid]];
    [_api requestChatPath:@"reset"
                   method:@"POST"
                     body:body
                  timeout:8.0
                     kind:@"chat_reset"
                contextID:bid
               generation:0
                   target:self
                   action:@selector(_handleResetResult:)];
}

- (void)_handleResetResult:(G4ApiResult *)result {
    if (![result ok]) {
        NSString *bid = [result contextID];
        G4ChatWindowController *win = [_windows objectForKey:bid];
        if (win != nil) {
            [win handleErrorMessage:[result errorMessage]];
        }
    }
}

- (void)stopAnswerClicked:(id)sender {
    G4ChatWindowController *win = [self _activeChatWindow];

    (void)sender;
    if (win != nil && [win isThinking]) {
        [self chatWindowDidRequestStop:win];
    }
}

- (void)toggleSoundsClicked:(id)sender {
    (void)sender;
    [_sounds setEnabled:![_sounds isEnabled]];
}

- (void)toggleSpeakClicked:(id)sender {
    G4ChatWindowController *win = [self _activeChatWindow];

    (void)sender;
    if (win != nil) {
        [win setSpeakEnabled:![win speakEnabled]];
    }
}

@end
