/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "ChatWindowController.h"
#include <float.h>

@interface G4ChatInputTextView : NSTextView {
    G4ChatWindowController *_chatOwner;
}
- (void)setChatOwner:(G4ChatWindowController *)owner;
@end

@interface G4ChatWindowController (Private)
- (void)_buildWindow;
- (void)_scrollToBottom;
- (void)_updateControls;
- (void)_speakTextIfEnabled:(NSString *)text;
- (void)_handleInputReturn;
- (void)_handleInputEscape;
- (void)_notifyVisibilityChanged;
@end

@implementation G4ChatInputTextView

- (void)setChatOwner:(G4ChatWindowController *)owner {
    _chatOwner = owner;
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars;
    unsigned short keyCode;
    NSUInteger flags;

    if (event != nil) {
        keyCode = [event keyCode];
        chars = [event charactersIgnoringModifiers];
        flags = [event modifierFlags];
        if (keyCode == 53) {
            [_chatOwner _handleInputEscape];
            return;
        }
        if (chars != nil && ([chars isEqualToString:@"\r"] || [chars isEqualToString:@"\n"])) {
            if ((flags & NSShiftKeyMask) == 0) {
                [_chatOwner _handleInputReturn];
                return;
            }
        }
    }
    [super keyDown:event];
}

@end

@implementation G4ChatWindowController

- (id)initWithBuddyID:(NSString *)buddyID
                 name:(NSString *)name
               status:(NSString *)status
                voice:(NSString *)voice
             delegate:(id)delegate {
    return [self initWithBuddyID:buddyID
                            name:name
                          status:status
                          marble:nil
                           voice:voice
                        delegate:delegate];
}

- (id)initWithBuddyID:(NSString *)buddyID
                 name:(NSString *)name
               status:(NSString *)status
               marble:(NSString *)marbleID
                voice:(NSString *)voice
             delegate:(id)delegate {
    NSUserDefaults *defaults;
    NSString *prefKey;
    id savedSpeak;
    NSString *resolvedMarble;

    self = [super init];
    if (self != nil) {
        _buddyID = [buddyID copy];
        _buddyName = [(name != nil ? name : buddyID) copy];
        _buddyStatus = [(status != nil ? status : @"") copy];
        resolvedMarble = ([G4MarbleCache isValidMarbleID:marbleID])
            ? marbleID
            : [G4MarbleCache defaultMarbleForMindID:buddyID];
        _marbleID = [resolvedMarble copy];
        _voiceID = (voice != nil && [voice length] > 0) ? [voice copy] : nil;
        _delegate = delegate;

        _streamBuffer = [[NSMutableString alloc] init];
        _thinking = NO;
        _searching = NO;
        _online = YES;
        _synthesizer = nil;

        /* Speak answers is off by default per Mind. */
        _speakEnabled = NO;
        defaults = [NSUserDefaults standardUserDefaults];
        prefKey = [NSString stringWithFormat:@"ChatSpeak_%@", _buddyID];
        savedSpeak = [defaults objectForKey:prefKey];
        if (savedSpeak != nil && [savedSpeak respondsToSelector:@selector(boolValue)]) {
            _speakEnabled = [savedSpeak boolValue];
        }

        [self _buildWindow];
    }
    return self;
}

- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self stopSpeaking];
    [_synthesizer release];
    [_window setDelegate:nil];
    [_window release];
    [_buddyID release];
    [_buddyName release];
    [_buddyStatus release];
    [_marbleID release];
    [_voiceID release];
    [_streamBuffer release];
    [super dealloc];
}

- (NSString *)buddyID { return _buddyID; }
- (NSString *)buddyName { return _buddyName; }
- (NSString *)marbleID { return _marbleID; }
- (NSWindow *)window { return _window; }
- (G4ChatBubbleView *)bubbleView { return _bubbleView; }
- (BOOL)isThinking { return _thinking; }
- (BOOL)speakEnabled { return _speakEnabled; }

- (BOOL)isWindowActiveAndVisible {
    return ([_window isVisible] && ![_window isMiniaturized]
            && [_window isKeyWindow] && [NSApp isActive]);
}

- (BOOL)isWindowVisibleAndUnminiaturized {
    return ([_window isVisible] && ![_window isMiniaturized]);
}

- (void)setSpeakEnabled:(BOOL)enabled {
    NSString *prefKey;

    _speakEnabled = enabled;
    [_speakCheck setState:(_speakEnabled ? NSOnState : NSOffState)];
    prefKey = [NSString stringWithFormat:@"ChatSpeak_%@", _buddyID];
    [[NSUserDefaults standardUserDefaults] setBool:_speakEnabled forKey:prefKey];
    if (!_speakEnabled) {
        [self stopSpeaking];
    }
}

- (void)updateMindMetadataWithName:(NSString *)name
                            status:(NSString *)status
                            marble:(NSString *)marbleID
                             voice:(NSString *)voice {
    NSString *nextName = (name != nil && [name length] > 0) ? name : _buddyID;
    NSString *nextStatus = (status != nil) ? status : @"";
    NSString *nextMarble = [G4MarbleCache isValidMarbleID:marbleID]
        ? marbleID
        : [G4MarbleCache defaultMarbleForMindID:_buddyID];
    NSString *nextVoice = (voice != nil && [voice length] > 0) ? voice : nil;

    [_buddyName release];
    _buddyName = [nextName copy];
    [_buddyStatus release];
    _buddyStatus = [nextStatus copy];
    [_marbleID release];
    _marbleID = [nextMarble copy];

    if ((_voiceID == nil && nextVoice != nil)
        || (_voiceID != nil && ![_voiceID isEqualToString:(nextVoice != nil ? nextVoice : @"")])) {
        [self stopSpeaking];
        [_synthesizer release];
        _synthesizer = nil;
        [_voiceID release];
        _voiceID = [nextVoice copy];
    }

    [_window setTitle:[NSString stringWithFormat:@"%@ - G4 Chat", _buddyName]];
    [_headerTitleField setStringValue:_buddyName];
    [_headerStatusField setStringValue:_buddyStatus];
    [_bubbleView setMarbleID:_marbleID];
}

- (void)updateMarbleAnimationWithSlowFrame:(NSInteger)slowFrame
                                 fastFrame:(NSInteger)fastFrame {
    (void)slowFrame;
    if (![self isWindowVisibleAndUnminiaturized]) {
        return;
    }
    if (_thinking) {
        [_bubbleView setThinkingMarbleFrame:fastFrame];
    }
}

- (void)_buildWindow {
    NSRect winRect;
    unsigned int mask;
    NSView *content;
    NSSize cs;
    NSSize inputSz;

    winRect = NSMakeRect(340.0, 140.0, 480.0, 520.0);
    mask = NSTitledWindowMask
        | NSClosableWindowMask
        | NSMiniaturizableWindowMask
        | NSResizableWindowMask
        | NSTexturedBackgroundWindowMask;

    _window = [[NSWindow alloc] initWithContentRect:winRect
                                          styleMask:mask
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    [_window setTitle:[NSString stringWithFormat:@"%@ - G4 Chat", _buddyName]];
    [_window setContentMinSize:NSMakeSize(440.0, 340.0)];
    [_window setReleasedWhenClosed:NO];
    [_window setDelegate:(id)self];

    content = [_window contentView];

    /* Top header bar (y = 474..514): Mind name + description + controls */
    _headerTitleField = [[[NSTextField alloc] initWithFrame:NSMakeRect(12.0, 494.0, 164.0, 18.0)] autorelease];
    [_headerTitleField setEditable:NO];
    [_headerTitleField setSelectable:NO];
    [_headerTitleField setBezeled:NO];
    [_headerTitleField setDrawsBackground:NO];
    [_headerTitleField setFont:[NSFont boldSystemFontOfSize:13.0]];
    [_headerTitleField setStringValue:_buddyName];
    [_headerTitleField setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [content addSubview:_headerTitleField];

    _headerStatusField = [[[NSTextField alloc] initWithFrame:NSMakeRect(12.0, 477.0, 164.0, 16.0)] autorelease];
    [_headerStatusField setEditable:NO];
    [_headerStatusField setSelectable:NO];
    [_headerStatusField setBezeled:NO];
    [_headerStatusField setDrawsBackground:NO];
    [_headerStatusField setFont:[NSFont systemFontOfSize:11.0]];
    [_headerStatusField setTextColor:[NSColor colorWithCalibratedWhite:0.30 alpha:1.0]];
    [_headerStatusField setStringValue:_buddyStatus];
    [_headerStatusField setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [content addSubview:_headerStatusField];

    _speakCheck = [[[NSButton alloc] initWithFrame:NSMakeRect(180.0, 483.0, 120.0, 22.0)] autorelease];
    [_speakCheck setButtonType:NSSwitchButton];
    [_speakCheck setTitle:@"Speak answers"];
    [_speakCheck setFont:[NSFont systemFontOfSize:11.0]];
    [_speakCheck setState:(_speakEnabled ? NSOnState : NSOffState)];
    [_speakCheck setTarget:self];
    [_speakCheck setAction:@selector(speakToggleClicked:)];
    [_speakCheck setAutoresizingMask:(NSViewMinXMargin | NSViewMinYMargin)];
    [content addSubview:_speakCheck];

    _stopButton = [[[NSButton alloc] initWithFrame:NSMakeRect(394.0, 480.0, 74.0, 26.0)] autorelease];
    [_stopButton setTitle:@"Stop"];
    [_stopButton setBezelStyle:NSRoundedBezelStyle];
    [_stopButton setButtonType:NSMomentaryPushInButton];
    [_stopButton setFont:[NSFont systemFontOfSize:11.0]];
    [_stopButton setTarget:self];
    [_stopButton setAction:@selector(stopClicked:)];
    [_stopButton setEnabled:NO];
    [_stopButton setAutoresizingMask:(NSViewMinXMargin | NSViewMinYMargin)];
    [content addSubview:_stopButton];

    {
        NSButton *over = [[[NSButton alloc] initWithFrame:
            NSMakeRect(302.0, 480.0, 92.0, 26.0)] autorelease];
        [over setTitle:@"Start Over"];
        [over setBezelStyle:NSRoundedBezelStyle];
        [over setButtonType:NSMomentaryPushInButton];
        [over setFont:[NSFont systemFontOfSize:11.0]];
        [over setTarget:self];
        [over setAction:@selector(startOverButtonClicked:)];
        [over setAutoresizingMask:(NSViewMinXMargin | NSViewMinYMargin)];
        [content addSubview:over];
    }

    /* Bubble transcript scroll view (y = 92..470) */
    _bubbleScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(10.0, 92.0, 460.0, 378.0)] autorelease];
    [_bubbleScroll setHasVerticalScroller:YES];
    [_bubbleScroll setHasHorizontalScroller:NO];
    [_bubbleScroll setBorderType:NSBezelBorder];
    [_bubbleScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    cs = [_bubbleScroll contentSize];

    _bubbleView = [[[G4ChatBubbleView alloc] initWithFrame:NSMakeRect(0.0, 0.0, cs.width, cs.height)] autorelease];
    [_bubbleView setMarbleID:_marbleID];
    [_bubbleView setAutoresizingMask:NSViewWidthSizable];
    [_bubbleScroll setDocumentView:_bubbleView];
    [content addSubview:_bubbleScroll];

    /* Status/error banner (y = 72..88) */
    _bannerField = [[[NSTextField alloc] initWithFrame:NSMakeRect(12.0, 72.0, 456.0, 16.0)] autorelease];
    [_bannerField setEditable:NO];
    [_bannerField setSelectable:NO];
    [_bannerField setBezeled:NO];
    [_bannerField setDrawsBackground:NO];
    [_bannerField setFont:[NSFont systemFontOfSize:11.0]];
    [_bannerField setTextColor:[NSColor colorWithCalibratedRed:0.65 green:0.12 blue:0.12 alpha:1.0]];
    [_bannerField setStringValue:@""];
    [_bannerField setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    [content addSubview:_bannerField];

    /* Bottom input box + Send button (y = 10..66) */
    _inputScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(10.0, 10.0, 380.0, 58.0)] autorelease];
    [_inputScroll setHasVerticalScroller:YES];
    [_inputScroll setHasHorizontalScroller:NO];
    [_inputScroll setBorderType:NSBezelBorder];
    [_inputScroll setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    inputSz = [_inputScroll contentSize];

    _inputView = [[[G4ChatInputTextView alloc] initWithFrame:NSMakeRect(0.0, 0.0, inputSz.width, inputSz.height)] autorelease];
    [_inputView setChatOwner:self];
    [_inputView setEditable:YES];
    [_inputView setSelectable:YES];
    [_inputView setRichText:NO];
    [_inputView setFont:[NSFont systemFontOfSize:12.0]];
    [_inputView setMinSize:NSMakeSize(0.0, inputSz.height)];
    [_inputView setMaxSize:NSMakeSize(FLT_MAX, FLT_MAX)];
    [_inputView setVerticallyResizable:YES];
    [_inputView setHorizontallyResizable:NO];
    [_inputView setAutoresizingMask:NSViewWidthSizable];
    [[_inputView textContainer] setContainerSize:NSMakeSize(inputSz.width, FLT_MAX)];
    [[_inputView textContainer] setWidthTracksTextView:YES];
    [_inputScroll setDocumentView:_inputView];
    [content addSubview:_inputScroll];

    _sendButton = [[[NSButton alloc] initWithFrame:NSMakeRect(398.0, 24.0, 72.0, 30.0)] autorelease];
    [_sendButton setTitle:@"Send"];
    [_sendButton setBezelStyle:NSRoundedBezelStyle];
    [_sendButton setButtonType:NSMomentaryPushInButton];
    [_sendButton setFont:[NSFont boldSystemFontOfSize:12.0]];
    [_sendButton setTarget:self];
    [_sendButton setAction:@selector(sendClicked:)];
    [_sendButton setAutoresizingMask:(NSViewMinXMargin | NSViewMaxYMargin)];
    [content addSubview:_sendButton];
}

- (void)showWindowAndFocus {
    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:_inputView];
    [self _scrollToBottom];
    [self _notifyVisibilityChanged];
}

- (void)_notifyVisibilityChanged {
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(chatWindowVisibilityDidChange:)]) {
        [_delegate chatWindowVisibilityDidChange:self];
    }
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
    (void)notification;
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(chatWindowDidBecomeActive:)]) {
        [_delegate chatWindowDidBecomeActive:self];
    }
}

- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    /* Defer visibility sync until the window finishes closing. */
    [self performSelector:@selector(_notifyVisibilityChanged)
               withObject:nil
               afterDelay:0.0];
}

- (void)windowDidMiniaturize:(NSNotification *)notification {
    (void)notification;
    [self _notifyVisibilityChanged];
}

- (void)windowDidDeminiaturize:(NSNotification *)notification {
    (void)notification;
    [self _notifyVisibilityChanged];
}

- (void)windowDidResize:(NSNotification *)notification {
    (void)notification;
    [_bubbleView relayoutForWidth:[_bubbleScroll contentSize].width];
}

- (void)setOnline:(BOOL)online {
    _online = online;
    if (!_online) {
        [_bannerField setStringValue:@"Offline: G4 Chat service on the Pi is unreachable."];
    } else if ([[_bannerField stringValue] hasPrefix:@"Offline:"]) {
        [_bannerField setStringValue:@""];
    }
    [self _updateControls];
}

- (void)loadMessages:(NSArray *)messages thinking:(BOOL)thinking {
    [_streamBuffer setString:@""];
    [_bubbleView setStreamingText:nil];
    [_bubbleView setMessages:messages];
    _thinking = thinking;
    _searching = NO;
    [_bubbleView setThinking:_thinking searching:NO];
    [_bubbleView relayoutForWidth:[_bubbleScroll contentSize].width];
    [self _scrollToBottom];
    [self _updateControls];
}

- (void)appendSystemLine:(NSString *)text {
    [_bubbleView appendMessageWithRole:@"system" text:text];
    [_bubbleView relayoutForWidth:[_bubbleScroll contentSize].width];
    [self _scrollToBottom];
}

- (void)appendUserMessage:(NSString *)text {
    [_bannerField setStringValue:@""];
    [_bubbleView appendMessageWithRole:@"user" text:text];
    [_bubbleView relayoutForWidth:[_bubbleScroll contentSize].width];
    [self _scrollToBottom];
}

- (void)beginThinking {
    _thinking = YES;
    _searching = NO;
    [_streamBuffer setString:@""];
    [_bubbleView setStreamingText:nil];
    [_bubbleView setThinking:YES searching:NO];
    [_bubbleView relayoutForWidth:[_bubbleScroll contentSize].width];
    [self _scrollToBottom];
    [self _updateControls];
}

- (void)handleDeltaText:(NSString *)delta {
    if (delta == nil || [delta length] == 0) {
        return;
    }
    _searching = NO;
    [_streamBuffer appendString:delta];
    [_bubbleView setThinking:_thinking searching:NO];
    [_bubbleView setStreamingText:_streamBuffer];
    [_bubbleView relayoutForWidth:[_bubbleScroll contentSize].width];
    [self _scrollToBottom];
}

- (void)handleSearching {
    _searching = YES;
    [_bubbleView setThinking:YES searching:YES];
    [_bubbleView relayoutForWidth:[_bubbleScroll contentSize].width];
    [self _scrollToBottom];
}

- (void)handleDoneWithText:(NSString *)finalText stopped:(BOOL)stopped {
    NSString *useText;

    _thinking = NO;
    _searching = NO;

    useText = finalText;
    if ((useText == nil || [useText length] == 0) && [_streamBuffer length] > 0) {
        useText = [NSString stringWithString:_streamBuffer];
    }
    [_streamBuffer setString:@""];
    [_bubbleView setStreamingText:nil];
    [_bubbleView setThinking:NO searching:NO];

    if (useText != nil && [useText length] > 0) {
        [_bubbleView appendMessageWithRole:@"assistant" text:useText];
        if (!stopped) {
            [self _speakTextIfEnabled:useText];
        }
    }
    if (stopped) {
        [_bannerField setStringValue:@"Stopped."];
    }
    [_bubbleView relayoutForWidth:[_bubbleScroll contentSize].width];
    [self _scrollToBottom];
    [self _updateControls];
}

- (void)handleErrorMessage:(NSString *)message {
    _thinking = NO;
    _searching = NO;
    [_streamBuffer setString:@""];
    [_bubbleView setStreamingText:nil];
    [_bubbleView setThinking:NO searching:NO];
    [_bubbleView relayoutForWidth:[_bubbleScroll contentSize].width];
    [_bannerField setStringValue:(message != nil ? message : @"Chat error.")];
    [self _updateControls];
}

- (void)clearHistory {
    _thinking = NO;
    _searching = NO;
    [self stopSpeaking];
    [_streamBuffer setString:@""];
    [_bubbleView setStreamingText:nil];
    [_bubbleView setThinking:NO searching:NO];
    [_bubbleView setMessages:[NSArray array]];
    [_bubbleView relayoutForWidth:[_bubbleScroll contentSize].width];
    [_bannerField setStringValue:@""];
    [self _updateControls];
}

- (void)_scrollToBottom {
    NSRect frame = [_bubbleView frame];
    CGFloat maxY = NSHeight(frame);
    if (maxY > 0.0) {
        [_bubbleView scrollPoint:NSMakePoint(0.0, maxY)];
    }
}

/* Clearing a conversation cannot be undone, so ask first. */
- (void)startOverButtonClicked:(id)sender {
    int choice = NSRunAlertPanel(@"Start over?",
        @"This clears the conversation with this Mind.",
        @"Start Over", @"Cancel", nil);
    if (choice == NSAlertDefaultReturn) {
        [_window makeKeyAndOrderFront:nil];
        [NSApp sendAction:@selector(startOverClicked:)
                       to:[NSApp delegate]
                     from:sender];
    }
}

- (void)_updateControls {
    [_sendButton setEnabled:(_online && !_thinking)];
    [_stopButton setEnabled:_thinking];
}

- (void)_speakTextIfEnabled:(NSString *)text {
    if (!_speakEnabled || text == nil || [text length] == 0) {
        return;
    }
    if (_synthesizer == nil) {
        _synthesizer = [[NSSpeechSynthesizer alloc] initWithVoice:_voiceID];
    }
    if (_synthesizer != nil) {
        if ([_synthesizer isSpeaking]) {
            [_synthesizer stopSpeaking];
        }
        [_synthesizer startSpeakingString:text];
    }
}

- (void)stopSpeaking {
    if (_synthesizer != nil && [_synthesizer isSpeaking]) {
        [_synthesizer stopSpeaking];
    }
}

/* --- Actions --- */

- (void)sendMessageText:(NSString *)text {
    NSString *trimmed;

    if (!_online || _thinking || text == nil) {
        return;
    }
    trimmed = [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length] == 0) {
        return;
    }
    if ([text length] > 4000) {
        [_bannerField setStringValue:@"Message is too long (maximum 4000 characters)."];
        return;
    }
    /* [NSTextView string] is the field's own live buffer: take a copy before
     * clearing the field, or the message that is sent is empty. */
    text = [[text copy] autorelease];
    [_inputView setString:@""];
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(chatWindow:didSubmitText:)]) {
        [_delegate chatWindow:self didSubmitText:text];
    }
}

- (void)sendClicked:(id)sender {
    (void)sender;
    [self sendMessageText:[_inputView string]];
}

- (void)stopClicked:(id)sender {
    (void)sender;
    if (_thinking && _delegate != nil
        && [_delegate respondsToSelector:@selector(chatWindowDidRequestStop:)]) {
        [_delegate chatWindowDidRequestStop:self];
    }
}

- (void)speakToggleClicked:(id)sender {
    (void)sender;
    [self setSpeakEnabled:([_speakCheck state] == NSOnState)];
}

- (void)_handleInputReturn {
    [self sendClicked:nil];
}

- (void)_handleInputEscape {
    [self stopClicked:nil];
}

@end
