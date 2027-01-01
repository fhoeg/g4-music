/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Self-drawn glossy iChat-style Aqua speech bubbles using NSBezierPath and
 * CGShading (Mac OS X 10.4 Tiger compatible: no NSGradient, no
 * NSDrawNinePartImage, no bezierPathWithRoundedRect:).
 *
 * Displays the Mind's marble beside assistant bubbles and spins only the
 * thinking marble rect while answering. Right-click copies a clicked bubble.
 */

#ifndef G4_CHAT_BUBBLE_VIEW_H
#define G4_CHAT_BUBBLE_VIEW_H

#import "Compat.h"
#import "ChatMarble.h"

@interface G4ChatBubbleView : NSView {
    NSMutableArray *_messages;
    NSMutableArray *_bubbleRects;
    NSMutableArray *_bubbleTexts;
    NSString *_marbleID;
    NSString *_streamingText;
    BOOL _thinking;
    BOOL _searching;
    NSInteger _thinkingFrame;
    NSRect _thinkingMarbleRect;
    CGFloat _contentHeight;
    NSString *_clickedCopyText;
}

- (id)initWithFrame:(NSRect)frameRect;

- (void)setMarbleID:(NSString *)marbleID;
- (NSString *)marbleID;
- (void)setMessages:(NSArray *)messages;
- (void)appendMessageWithRole:(NSString *)role text:(NSString *)text;
- (void)setStreamingText:(NSString *)text;
- (void)setThinking:(BOOL)thinking searching:(BOOL)searching;
- (void)setThinkingMarbleFrame:(NSInteger)frameIndex;
- (NSRect)thinkingMarbleRect;
- (NSArray *)messages;

- (void)relayoutForWidth:(CGFloat)width;
- (NSString *)bubbleTextAtPoint:(NSPoint)pt;

@end

#endif
