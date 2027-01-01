/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Floating background-answer pop-up notification for G4 Chat (Tiger 10.4 safe).
 * Shows the buddy's name and first line of the answer; clicking opens that chat.
 */

#ifndef G4_CHAT_POPUP_PANEL_H
#define G4_CHAT_POPUP_PANEL_H

#import "Compat.h"

@interface G4ChatPopupPanel : NSObject {
    NSPanel *_panel;
    NSTextField *_titleField;
    NSTextField *_previewField;
    NSString *_buddyID;
    NSTimer *_hideTimer;
    id _delegate;
}

- (id)init;
- (void)setDelegate:(id)delegate;
- (void)showForBuddyID:(NSString *)buddyID
             buddyName:(NSString *)buddyName
             firstLine:(NSString *)firstLine;
- (void)hide;
- (BOOL)isVisible;
- (NSString *)currentBuddyID;

/* Exposed for click handling and unit tests */
- (void)handleClick;

@end

@interface NSObject (G4ChatPopupDelegate)
- (void)chatPopupDidClickBuddyID:(NSString *)buddyID;
@end

#endif
