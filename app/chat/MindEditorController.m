/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "MindEditorController.h"
#include <float.h>
#include <math.h>

static const int kPickerRows = 3;
static const CGFloat kPickerCell = 44.0;
static const CGFloat kPickerMarbleSize = 34.0;

@implementation G4MarblePickerView

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _selectedMarble = [@"blue2" copy];
        _target = nil;
        _action = NULL;
    }
    return self;
}

- (void)dealloc {
    [_selectedMarble release];
    [super dealloc];
}

- (BOOL)isFlipped {
    return YES;
}

- (NSString *)selectedMarble {
    return _selectedMarble;
}

- (void)setSelectedMarble:(NSString *)marbleID {
    NSString *next = [G4MarbleCache isValidMarbleID:marbleID] ? marbleID : @"blue2";
    if (![_selectedMarble isEqualToString:next]) {
        [_selectedMarble release];
        _selectedMarble = [next copy];
        [self setNeedsDisplay:YES];
    }
}

- (void)setTarget:(id)target action:(SEL)action {
    _target = target;
    _action = action;
}

- (NSRect)_rectForIndex:(NSInteger)idx {
    int col = (int)(idx / kPickerRows);
    int row = (int)(idx % kPickerRows);
    CGFloat x = 6.0 + (CGFloat)col * kPickerCell;
    CGFloat y = 6.0 + (CGFloat)row * kPickerCell;
    return NSMakeRect(x, y, kPickerCell, kPickerCell);
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = [self bounds];
    NSArray *all;
    NSUInteger i;

    (void)dirtyRect;
    if (NSWidth(b) <= 4.0 || NSHeight(b) <= 4.0) {
        return;
    }

    [[NSColor colorWithCalibratedWhite:0.95 alpha:1.0] set];
    NSRectFill(b);
    [[NSColor colorWithCalibratedWhite:0.72 alpha:1.0] set];
    NSFrameRect(b);

    all = [G4MarbleCache allMarbleIDs];
    for (i = 0; i < [all count]; i++) {
        NSString *mid = [all objectAtIndex:i];
        NSRect cellRect = [self _rectForIndex:(NSInteger)i];
        CGFloat pad = floor((kPickerCell - kPickerMarbleSize) * 0.5);
        NSRect mRect = NSMakeRect(NSMinX(cellRect) + pad,
                                  NSMinY(cellRect) + pad,
                                  kPickerMarbleSize,
                                  kPickerMarbleSize);
        if ([mid isEqualToString:_selectedMarble]) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(mRect, -3.0, -3.0)];
            [[NSColor colorWithCalibratedRed:0.20 green:0.54 blue:0.92 alpha:0.25] set];
            [ring fill];
            [[NSColor colorWithCalibratedRed:0.16 green:0.48 blue:0.88 alpha:1.0] set];
            [ring setLineWidth:2.0];
            [ring stroke];
        }
        [[G4MarbleCache sharedCache] drawMarbleID:mid
                                            frame:0
                                          dormant:NO
                                           inRect:mRect];
    }
}

- (void)mouseDown:(NSEvent *)theEvent {
    NSPoint pt;
    NSArray *all;
    NSUInteger i;

    if (theEvent == nil) {
        return;
    }
    pt = [self convertPoint:[theEvent locationInWindow] fromView:nil];
    all = [G4MarbleCache allMarbleIDs];
    for (i = 0; i < [all count]; i++) {
        if (NSPointInRect(pt, [self _rectForIndex:(NSInteger)i])) {
            [self setSelectedMarble:[all objectAtIndex:i]];
            if (_target != nil && _action != NULL
                && [_target respondsToSelector:_action]) {
                [_target performSelector:_action withObject:self];
            }
            return;
        }
    }
}

@end

@interface G4MindEditorController (Private)
- (void)_buildWindow;
- (void)_populateVoices;
@end

@implementation G4MindEditorController

- (id)initWithDelegate:(id)delegate {
    self = [super init];
    if (self != nil) {
        _delegate = delegate;
        _editingMindID = nil;
        _saving = NO;
        _voiceIdentifiers = [[NSArray alloc] init];
        [self _buildWindow];
    }
    return self;
}

- (void)dealloc {
    [_window setDelegate:nil];
    [_window release];
    [_editingMindID release];
    [_voiceIdentifiers release];
    [super dealloc];
}

- (NSWindow *)window { return _window; }
- (NSString *)editingMindID { return _editingMindID; }

static NSTextField *G4EditorLabel(NSRect frame, NSString *text, NSFont *font) {
    NSTextField *tf = [[[NSTextField alloc] initWithFrame:frame] autorelease];
    [tf setEditable:NO];
    [tf setSelectable:NO];
    [tf setBezeled:NO];
    [tf setDrawsBackground:NO];
    [tf setFont:font];
    [tf setStringValue:(text != nil ? text : @"")];
    return tf;
}

- (void)_buildWindow {
    NSRect winRect;
    unsigned int mask;
    NSView *content;
    NSScrollView *instrScroll;
    NSSize instrSz;
    CGFloat w = 440.0;
    CGFloat h = 526.0;

    winRect = NSMakeRect(220.0, 160.0, w, h);
    mask = NSTitledWindowMask
        | NSClosableWindowMask
        | NSTexturedBackgroundWindowMask;

    _window = [[NSWindow alloc] initWithContentRect:winRect
                                          styleMask:mask
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    [_window setTitle:@"New Mind"];
    [_window setReleasedWhenClosed:NO];
    [_window center];

    content = [_window contentView];

    /* Name */
    [content addSubview:G4EditorLabel(
        NSMakeRect(16.0, h - 36.0, 110.0, 18.0), @"Name:", [NSFont boldSystemFontOfSize:12.0])];
    _nameField = [[[NSTextField alloc] initWithFrame:NSMakeRect(130.0, h - 40.0, 294.0, 24.0)] autorelease];
    [_nameField setFont:[NSFont systemFontOfSize:12.0]];
    [content addSubview:_nameField];

    /* Short description */
    [content addSubview:G4EditorLabel(
        NSMakeRect(16.0, h - 68.0, 110.0, 18.0), @"Description:", [NSFont boldSystemFontOfSize:12.0])];
    _statusField = [[[NSTextField alloc] initWithFrame:NSMakeRect(130.0, h - 72.0, 294.0, 24.0)] autorelease];
    [_statusField setFont:[NSFont systemFontOfSize:12.0]];
    [content addSubview:_statusField];

    /* Instructions */
    [content addSubview:G4EditorLabel(
        NSMakeRect(16.0, h - 98.0, 408.0, 18.0),
        @"Instructions (how this Mind should behave):",
        [NSFont boldSystemFontOfSize:12.0])];

    instrScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(16.0, h - 210.0, 408.0, 108.0)] autorelease];
    [instrScroll setHasVerticalScroller:YES];
    [instrScroll setHasHorizontalScroller:NO];
    [instrScroll setBorderType:NSBezelBorder];
    instrSz = [instrScroll contentSize];

    _instructionsView = [[[NSTextView alloc] initWithFrame:NSMakeRect(0.0, 0.0, instrSz.width, instrSz.height)] autorelease];
    [_instructionsView setEditable:YES];
    [_instructionsView setSelectable:YES];
    [_instructionsView setRichText:NO];
    [_instructionsView setFont:[NSFont systemFontOfSize:12.0]];
    [_instructionsView setMinSize:NSMakeSize(0.0, instrSz.height)];
    [_instructionsView setMaxSize:NSMakeSize(FLT_MAX, FLT_MAX)];
    [_instructionsView setVerticallyResizable:YES];
    [_instructionsView setHorizontallyResizable:NO];
    [[_instructionsView textContainer] setContainerSize:NSMakeSize(instrSz.width, FLT_MAX)];
    [[_instructionsView textContainer] setWidthTracksTextView:YES];
    [instrScroll setDocumentView:_instructionsView];
    [content addSubview:instrScroll];

    /* Marble picker (8 x 3 = 24 marbles) */
    [content addSubview:G4EditorLabel(
        NSMakeRect(16.0, h - 234.0, 150.0, 18.0), @"Marble:", [NSFont boldSystemFontOfSize:12.0])];

    _marblePicker = [[[G4MarblePickerView alloc]
        initWithFrame:NSMakeRect(38.0, h - 380.0, 364.0, 144.0)] autorelease];
    [content addSubview:_marblePicker];

    /* Web search checkbox */
    _webSearchCheck = [[[NSButton alloc] initWithFrame:NSMakeRect(16.0, 118.0, 260.0, 22.0)] autorelease];
    [_webSearchCheck setButtonType:NSSwitchButton];
    [_webSearchCheck setTitle:@"May search the web"];
    [_webSearchCheck setFont:[NSFont systemFontOfSize:12.0]];
    [_webSearchCheck setState:NSOffState];
    [content addSubview:_webSearchCheck];

    /* Music & video control checkbox (default off for user Minds) */
    _actionsCheck = [[[NSButton alloc] initWithFrame:NSMakeRect(16.0, 92.0, 260.0, 22.0)] autorelease];
    [_actionsCheck setButtonType:NSSwitchButton];
    [_actionsCheck setTitle:@"May control music and video"];
    [_actionsCheck setFont:[NSFont systemFontOfSize:12.0]];
    [_actionsCheck setState:NSOffState];
    [content addSubview:_actionsCheck];

    /* Voice choice */
    [content addSubview:G4EditorLabel(
        NSMakeRect(16.0, 62.0, 96.0, 18.0), @"Speak voice:", [NSFont systemFontOfSize:12.0])];
    _voicePopup = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(114.0, 58.0, 310.0, 26.0) pullsDown:NO] autorelease];
    [content addSubview:_voicePopup];

    /* Error banner */
    _errorField = G4EditorLabel(NSMakeRect(16.0, 38.0, 408.0, 16.0), @"", [NSFont systemFontOfSize:11.0]);
    [_errorField setTextColor:[NSColor colorWithCalibratedRed:0.68 green:0.10 blue:0.10 alpha:1.0]];
    [content addSubview:_errorField];

    /* Action buttons */
    _deleteButton = [[[NSButton alloc] initWithFrame:NSMakeRect(16.0, 8.0, 118.0, 28.0)] autorelease];
    [_deleteButton setTitle:@"Delete Mind..."];
    [_deleteButton setBezelStyle:NSRoundedBezelStyle];
    [_deleteButton setButtonType:NSMomentaryPushInButton];
    [_deleteButton setFont:[NSFont systemFontOfSize:12.0]];
    [_deleteButton setTarget:self];
    [_deleteButton setAction:@selector(deleteClicked:)];
    [content addSubview:_deleteButton];

    _cancelButton = [[[NSButton alloc] initWithFrame:NSMakeRect(228.0, 8.0, 84.0, 28.0)] autorelease];
    [_cancelButton setTitle:@"Cancel"];
    [_cancelButton setBezelStyle:NSRoundedBezelStyle];
    [_cancelButton setButtonType:NSMomentaryPushInButton];
    [_cancelButton setFont:[NSFont systemFontOfSize:12.0]];
    [_cancelButton setKeyEquivalent:@"\033"];
    [_cancelButton setTarget:self];
    [_cancelButton setAction:@selector(cancelClicked:)];
    [content addSubview:_cancelButton];

    _saveButton = [[[NSButton alloc] initWithFrame:NSMakeRect(318.0, 8.0, 108.0, 28.0)] autorelease];
    [_saveButton setTitle:@"Create Mind"];
    [_saveButton setBezelStyle:NSRoundedBezelStyle];
    [_saveButton setButtonType:NSMomentaryPushInButton];
    [_saveButton setFont:[NSFont boldSystemFontOfSize:12.0]];
    [_saveButton setKeyEquivalent:@"\r"];
    [_saveButton setTarget:self];
    [_saveButton setAction:@selector(saveClicked:)];
    [content addSubview:_saveButton];
}

- (void)_populateVoices {
    NSArray *avail;
    NSMutableArray *ids;
    NSUInteger i;

    [_voicePopup removeAllItems];
    ids = [NSMutableArray array];
    [_voicePopup addItemWithTitle:@"System default"];
    [ids addObject:@""];

    avail = [NSSpeechSynthesizer availableVoices];
    for (i = 0; i < [avail count]; i++) {
        NSString *vid = [avail objectAtIndex:i];
        NSDictionary *attrs = [NSSpeechSynthesizer attributesForVoice:vid];
        id nameObj = [attrs objectForKey:NSVoiceName];
        NSString *label = [nameObj isKindOfClass:[NSString class]] ? (NSString *)nameObj : vid;
        [_voicePopup addItemWithTitle:label];
        [ids addObject:vid];
    }
    [_voiceIdentifiers release];
    _voiceIdentifiers = [ids copy];
}

- (void)_selectVoiceID:(NSString *)voiceID {
    NSUInteger i;

    if (voiceID != nil && [voiceID length] > 0) {
        for (i = 0; i < [_voiceIdentifiers count]; i++) {
            if ([[_voiceIdentifiers objectAtIndex:i] isEqualToString:voiceID]) {
                [_voicePopup selectItemAtIndex:(NSInteger)i];
                return;
            }
        }
    }
    [_voicePopup selectItemAtIndex:0];
}

- (void)openForNewMind {
    [_editingMindID release];
    _editingMindID = nil;
    [self _populateVoices];

    [_window setTitle:@"New Mind"];
    [_nameField setStringValue:@""];
    [_statusField setStringValue:@""];
    [_instructionsView setString:@""];
    [_marblePicker setSelectedMarble:@"violet2"];
    [_webSearchCheck setState:NSOffState];
    [_actionsCheck setState:NSOffState];
    [self _selectVoiceID:@""];
    [_errorField setStringValue:@""];
    [_deleteButton setHidden:YES];
    [_saveButton setTitle:@"Create Mind"];
    [self setSaving:NO];

    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:_nameField];
}

- (void)openForEditingMind:(NSDictionary *)mindInfo {
    NSString *mid;
    NSString *name;
    NSString *status;
    NSString *instr;
    NSString *marble;
    NSString *voice;
    BOOL ws;
    BOOL act;

    if (mindInfo == nil) {
        return;
    }
    mid = [mindInfo objectForKey:@"id"];
    if (mid == nil || [mid length] == 0) {
        return;
    }
    [_editingMindID release];
    _editingMindID = [mid copy];
    [self _populateVoices];

    name = [mindInfo objectForKey:@"name"];
    status = [mindInfo objectForKey:@"status"];
    instr = [mindInfo objectForKey:@"instructions"];
    marble = [mindInfo objectForKey:@"marble"];
    voice = [mindInfo objectForKey:@"voice"];
    ws = [[mindInfo objectForKey:@"web_search"] boolValue];
    act = [[mindInfo objectForKey:@"actions"] boolValue];

    [_window setTitle:[NSString stringWithFormat:@"Edit Mind - %@", (name != nil ? name : @"")]];
    [_nameField setStringValue:(name != nil ? name : @"")];
    [_statusField setStringValue:(status != nil ? status : @"")];
    [_instructionsView setString:(instr != nil ? instr : @"")];
    [_marblePicker setSelectedMarble:(marble != nil ? marble : @"blue2")];
    [_webSearchCheck setState:(ws ? NSOnState : NSOffState)];
    [_actionsCheck setState:(act ? NSOnState : NSOffState)];
    [self _selectVoiceID:voice];
    [_errorField setStringValue:@""];
    [_deleteButton setHidden:NO];
    [_saveButton setTitle:@"Save Changes"];
    [self setSaving:NO];

    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:_nameField];
}

- (void)closeEditor {
    [_window orderOut:nil];
}

- (void)setSaving:(BOOL)saving {
    _saving = saving;
    [_saveButton setEnabled:!saving];
    [_cancelButton setEnabled:!saving];
    [_deleteButton setEnabled:!saving];
}

- (void)showErrorMessage:(NSString *)message {
    [self setSaving:NO];
    [_errorField setStringValue:(message != nil ? message : @"Could not save Mind.")];
}

/* --- Actions & Test Helpers --- */

- (void)setNameText:(NSString *)name { [_nameField setStringValue:(name != nil ? name : @"")]; }
- (void)setShortDescriptionText:(NSString *)desc { [_statusField setStringValue:(desc != nil ? desc : @"")]; }
- (void)setInstructionsText:(NSString *)instructions { [_instructionsView setString:(instructions != nil ? instructions : @"")]; }
- (void)setSelectedMarble:(NSString *)marbleID { [_marblePicker setSelectedMarble:marbleID]; }
- (void)setWebSearchAllowed:(BOOL)allowed { [_webSearchCheck setState:(allowed ? NSOnState : NSOffState)]; }
- (void)setActionsAllowed:(BOOL)allowed { [_actionsCheck setState:(allowed ? NSOnState : NSOffState)]; }
- (BOOL)actionsAllowed { return ([_actionsCheck state] == NSOnState); }
- (NSString *)selectedMarble { return [_marblePicker selectedMarble]; }

- (void)cancelClicked:(id)sender {
    (void)sender;
    [self closeEditor];
}

- (void)saveClicked:(id)sender {
    NSString *name;
    NSString *status;
    NSString *instr;
    NSString *trimmedName;
    NSString *trimmedInstr;
    NSString *voice = @"";
    NSInteger vidx;
    NSDictionary *fields;

    (void)sender;
    if (_saving) {
        return;
    }
    name = [[_nameField stringValue] copy];
    status = [[_statusField stringValue] copy];
    instr = [[[_instructionsView string] copy] autorelease];
    [name autorelease];
    [status autorelease];

    trimmedName = [name stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    trimmedInstr = [instr stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];

    if ([trimmedName length] == 0) {
        [self showErrorMessage:@"Please enter a name for this Mind."];
        return;
    }
    if ([trimmedName length] > 40) {
        [self showErrorMessage:@"Name must be 40 characters or fewer."];
        return;
    }
    if ([status length] > 80) {
        [self showErrorMessage:@"Short description must be 80 characters or fewer."];
        return;
    }
    if ([trimmedInstr length] == 0) {
        [self showErrorMessage:@"Please enter instructions for this Mind."];
        return;
    }
    if ([instr length] > 2000) {
        [self showErrorMessage:@"Instructions must be 2000 characters or fewer."];
        return;
    }

    vidx = [_voicePopup indexOfSelectedItem];
    if (vidx >= 0 && (NSUInteger)vidx < [_voiceIdentifiers count]) {
        voice = [_voiceIdentifiers objectAtIndex:(NSUInteger)vidx];
    }

    [_errorField setStringValue:@""];
    [self setSaving:YES];

    fields = [NSDictionary dictionaryWithObjectsAndKeys:
        trimmedName, @"name",
        status, @"status",
        instr, @"instructions",
        [_marblePicker selectedMarble], @"marble",
        [NSNumber numberWithBool:([_webSearchCheck state] == NSOnState)], @"web_search",
        [NSNumber numberWithBool:([_actionsCheck state] == NSOnState)], @"actions",
        voice, @"voice",
        nil];

    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(mindEditor:didSubmitFields:editingMindID:)]) {
        [_delegate mindEditor:self didSubmitFields:fields editingMindID:_editingMindID];
    }
}

- (void)deleteClicked:(id)sender {
    (void)sender;
    if (_saving || _editingMindID == nil) {
        return;
    }
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(mindEditor:didRequestDeleteMindID:)]) {
        [_delegate mindEditor:self didRequestDeleteMindID:_editingMindID];
    }
}

@end
