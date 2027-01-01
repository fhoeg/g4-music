/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * New Mind / Edit Mind editor window with 24-marble picker (Tiger 10.4 safe).
 */

#ifndef G4_MIND_EDITOR_CONTROLLER_H
#define G4_MIND_EDITOR_CONTROLLER_H

#import "Compat.h"
#import "ChatMarble.h"

@interface G4MarblePickerView : NSView {
    NSString *_selectedMarble;
    id _target;
    SEL _action;
}

- (NSString *)selectedMarble;
- (void)setSelectedMarble:(NSString *)marbleID;
- (void)setTarget:(id)target action:(SEL)action;

@end

@interface G4MindEditorController : NSObject {
    id _delegate;
    NSWindow *_window;
    NSString *_editingMindID;
    BOOL _saving;

    NSTextField *_nameField;
    NSTextField *_statusField;
    NSTextView *_instructionsView;
    G4MarblePickerView *_marblePicker;
    NSButton *_webSearchCheck;
    NSButton *_actionsCheck;
    NSPopUpButton *_voicePopup;
    NSArray *_voiceIdentifiers;
    NSTextField *_errorField;
    NSButton *_deleteButton;
    NSButton *_cancelButton;
    NSButton *_saveButton;
}

- (id)initWithDelegate:(id)delegate;
- (NSWindow *)window;
- (NSString *)editingMindID;

- (void)openForNewMind;
- (void)openForEditingMind:(NSDictionary *)mindInfo;
- (void)closeEditor;

- (void)setSaving:(BOOL)saving;
- (void)showErrorMessage:(NSString *)message;

/* Actions & test helpers */
- (void)saveClicked:(id)sender;
- (void)cancelClicked:(id)sender;
- (void)deleteClicked:(id)sender;
- (void)setNameText:(NSString *)name;
- (void)setShortDescriptionText:(NSString *)desc;
- (void)setInstructionsText:(NSString *)instructions;
- (void)setSelectedMarble:(NSString *)marbleID;
- (void)setWebSearchAllowed:(BOOL)allowed;
- (void)setActionsAllowed:(BOOL)allowed;
- (BOOL)actionsAllowed;
- (NSString *)selectedMarble;

@end

@interface NSObject (G4MindEditorDelegate)
- (void)mindEditor:(G4MindEditorController *)editor
    didSubmitFields:(NSDictionary *)fields
      editingMindID:(NSString *)mindID;
- (void)mindEditor:(G4MindEditorController *)editor
    didRequestDeleteMindID:(NSString *)mindID;
@end

#endif
