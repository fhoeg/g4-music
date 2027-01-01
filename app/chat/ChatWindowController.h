/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * One chat window per Mind in G4 Chat (Mac OS X 10.4 Tiger compatible).
 * Features: brushed-metal chrome, Mind marble beside bubbles (still) and in
 * the thinking state (animated), glossy Aqua speech bubbles, Enter sends,
 * Shift-Enter newline, Esc stops, right-click copies a bubble, optional
 * per-Mind Tiger voice.
 */

#ifndef G4_CHAT_WINDOW_CONTROLLER_H
#define G4_CHAT_WINDOW_CONTROLLER_H

#import "Compat.h"
#import "ChatMarble.h"
#import "ChatBubbleView.h"

@class G4ChatInputTextView;

@interface G4ChatWindowController : NSObject {
    NSString *_buddyID;
    NSString *_buddyName;
    NSString *_buddyStatus;
    NSString *_marbleID;
    NSString *_voiceID;
    id _delegate;

    NSWindow *_window;
    NSTextField *_headerTitleField;
    NSTextField *_headerStatusField;
    NSButton *_speakCheck;
    NSButton *_stopButton;
    NSScrollView *_bubbleScroll;
    G4ChatBubbleView *_bubbleView;
    NSTextField *_bannerField;
    NSScrollView *_inputScroll;
    G4ChatInputTextView *_inputView;
    NSButton *_sendButton;

    NSMutableString *_streamBuffer;
    BOOL _thinking;
    BOOL _searching;
    BOOL _online;
    BOOL _speakEnabled;
    NSSpeechSynthesizer *_synthesizer;
}

- (id)initWithBuddyID:(NSString *)buddyID
                 name:(NSString *)name
               status:(NSString *)status
               marble:(NSString *)marbleID
                voice:(NSString *)voice
             delegate:(id)delegate;

- (id)initWithBuddyID:(NSString *)buddyID
                 name:(NSString *)name
               status:(NSString *)status
                voice:(NSString *)voice
             delegate:(id)delegate;

- (NSString *)buddyID;
- (NSString *)buddyName;
- (NSString *)marbleID;
- (NSWindow *)window;
- (G4ChatBubbleView *)bubbleView;
- (BOOL)isThinking;
- (BOOL)isWindowActiveAndVisible;
- (BOOL)isWindowVisibleAndUnminiaturized;
- (BOOL)speakEnabled;
- (void)setSpeakEnabled:(BOOL)enabled;

- (void)updateMindMetadataWithName:(NSString *)name
                            status:(NSString *)status
                            marble:(NSString *)marbleID
                             voice:(NSString *)voice;
- (void)updateMarbleAnimationWithSlowFrame:(NSInteger)slowFrame
                                 fastFrame:(NSInteger)fastFrame;

- (void)showWindowAndFocus;
- (void)setOnline:(BOOL)online;
- (void)loadMessages:(NSArray *)messages thinking:(BOOL)thinking;
- (void)appendSystemLine:(NSString *)text;
- (void)appendUserMessage:(NSString *)text;
- (void)beginThinking;
- (void)handleDeltaText:(NSString *)delta;
- (void)handleSearching;
- (void)handleDoneWithText:(NSString *)finalText stopped:(BOOL)stopped;
- (void)handleErrorMessage:(NSString *)message;
- (void)clearHistory;
- (void)stopSpeaking;

/* Actions */
- (void)sendClicked:(id)sender;
- (void)stopClicked:(id)sender;
- (void)speakToggleClicked:(id)sender;
- (void)sendMessageText:(NSString *)text;

@end

@interface NSObject (G4ChatWindowDelegate)
- (void)chatWindow:(G4ChatWindowController *)win didSubmitText:(NSString *)text;
- (void)chatWindowDidRequestStop:(G4ChatWindowController *)win;
- (void)chatWindowDidBecomeActive:(G4ChatWindowController *)win;
- (void)chatWindowVisibilityDidChange:(G4ChatWindowController *)win;
@end

#endif
