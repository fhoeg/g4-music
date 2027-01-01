/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Main controller for G4 Chat (Minds window, flat panel Mind list with
 * animated marbles, New/Edit Mind editor, per-Mind chat windows, single
 * long-poll event loop, shared low-rate marble timer, background pop-up,
 * Dock badge, sounds, menus).
 * Never logs user message text, instructions, or assistant reply text.
 */

#ifndef G4_CHAT_APP_CONTROLLER_H
#define G4_CHAT_APP_CONTROLLER_H

#import "Compat.h"
#import "Api.h"
#import "ChatMarble.h"
#import "ChatSound.h"
#import "ChatPopupPanel.h"
#import "ChatWindowController.h"
#import "MindEditorController.h"
#import "ChatActions.h"

#define G4_MIND_STATE_DORMANT 0
#define G4_MIND_STATE_OPEN    1
#define G4_MIND_STATE_WORKING 2

@interface G4MindsListView : NSView {
    id _delegate;
    NSMutableArray *_rows;
    NSInteger _selectedIndex;
    NSInteger _slowFrame;
    NSInteger _fastFrame;
    BOOL _online;
    BOOL _canCreateMind;
}

- (void)setDelegate:(id)delegate;
- (void)setRows:(NSArray *)rows online:(BOOL)online canCreateMind:(BOOL)canCreate;
- (NSArray *)rows;
- (NSInteger)selectedIndex;
- (void)setSelectedIndex:(NSInteger)index;
- (NSString *)selectedMindID;
- (NSRect)marbleRectForRow:(NSInteger)row;
- (void)relayoutForWidth:(CGFloat)width;
- (void)advanceToSlowFrame:(NSInteger)slowFrame fastFrame:(NSInteger)fastFrame;

@end

@interface G4ChatAppController : NSObject {
    G4Api *_api;
    G4ChatSound *_sounds;
    G4ChatPopupPanel *_popup;
    G4MindEditorController *_mindEditor;
    G4ChatActionController *_actionController;

    NSWindow *_buddiesWindow;
    NSScrollView *_mindsScroll;
    G4MindsListView *_mindsListView;
    NSTextField *_statusLabel;

    NSMutableArray *_buddies;          /* array of Mind NSDictionary */
    NSMutableDictionary *_windows;     /* mindID -> G4ChatWindowController */
    NSMutableDictionary *_unread;      /* mindID -> NSNumber */
    NSMutableSet *_thinkingBuddies;    /* mindIDs currently answering */
    NSMutableSet *_pendingSendBuddies; /* mindIDs with POST /send in flight */
    NSMutableDictionary *_activeTurnGen; /* mindID -> NSNumber server turn_gen */
    NSString *_pendingOpenMindID;      /* newly created Mind to open after reload */

    BOOL _online;
    BOOL _appHidden;
    NSString *_serverBootID;
    NSInteger _maxMinds;
    NSInteger _lastSeq;
    NSInteger _sendSeqGen;
    BOOL _waitInFlight;
    NSInteger _waitGen;
    NSTimer *_statusTimer;
    NSTimeInterval _statusInterval;
    NSTimer *_marbleTimer;
    NSTimeInterval _marbleTimerInterval;
    NSTimeInterval _animEpoch;
    NSImage *_baseAppIcon;
}

- (id)initWithApi:(G4Api *)api;
- (NSWindow *)buddiesWindow;
- (NSWindow *)mindsWindow;
- (G4MindsListView *)mindsListView;
- (G4MindEditorController *)mindEditor;
- (G4ChatActionController *)actionController;
- (NSArray *)buddies;
- (BOOL)isOnline;
- (NSString *)statusLabelText;
- (NSInteger)totalUnreadCount;
- (NSInteger)lastSeq;
- (BOOL)isMarbleTimerRunning;
- (NSTimeInterval)marbleTimerInterval;
- (G4ChatWindowController *)chatWindowForBuddyID:(NSString *)buddyID;
- (G4ChatPopupPanel *)popupPanel;
- (void)setStatusInterval:(NSTimeInterval)seconds;

/* Testing hooks */
- (void)handleStatusResultForTesting:(G4ApiResult *)result;
- (void)handleBuddiesResultForTesting:(G4ApiResult *)result;
- (void)handleWaitResultForTesting:(G4ApiResult *)result;
- (void)simulateAppHiddenForTesting:(BOOL)hidden;
- (void)reconcileMarbleTimerForTesting;

- (void)refreshStatusAndBuddies;
- (void)openChatForBuddyID:(NSString *)buddyID;

/* Menu & UI actions */
- (void)showBuddiesWindow:(id)sender;
- (void)showMindsWindow:(id)sender;
- (void)newMindClicked:(id)sender;
- (void)editSelectedMindClicked:(id)sender;
- (void)deleteSelectedMindClicked:(id)sender;
- (void)startOverClicked:(id)sender;
- (void)stopAnswerClicked:(id)sender;
- (void)toggleSoundsClicked:(id)sender;
- (void)toggleSpeakClicked:(id)sender;

@end

#endif
