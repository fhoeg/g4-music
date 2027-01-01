/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "ChatPopupPanel.h"

@interface G4ChatPopupClickView : NSView {
    G4ChatPopupPanel *_owner;
}
- (id)initWithFrame:(NSRect)frameRect owner:(G4ChatPopupPanel *)owner;
@end

@implementation G4ChatPopupClickView

- (id)initWithFrame:(NSRect)frameRect owner:(G4ChatPopupPanel *)owner {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _owner = owner;
    }
    return self;
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = [self bounds];

    (void)dirtyRect;
    if (NSWidth(b) <= 0.0 || NSHeight(b) <= 0.0) {
        return;
    }
    [[NSColor colorWithCalibratedRed:0.96 green:0.98 blue:1.0 alpha:0.96] set];
    NSRectFill(b);
    [[NSColor colorWithCalibratedRed:0.35 green:0.55 blue:0.80 alpha:1.0] set];
    NSFrameRect(b);
}

- (void)mouseDown:(NSEvent *)theEvent {
    (void)theEvent;
    [_owner handleClick];
}

@end

@implementation G4ChatPopupPanel

- (id)init {
    NSRect rect;
    G4ChatPopupClickView *view;

    self = [super init];
    if (self != nil) {
        rect = NSMakeRect(20.0, 20.0, 300.0, 68.0);
        _panel = [[NSPanel alloc] initWithContentRect:rect
                                            styleMask:(NSBorderlessWindowMask | NSNonactivatingPanelMask)
                                              backing:NSBackingStoreBuffered
                                                defer:NO];
        [_panel setLevel:NSFloatingWindowLevel];
        [_panel setHasShadow:YES];
        [_panel setHidesOnDeactivate:NO];
        [_panel setReleasedWhenClosed:NO];

        view = [[[G4ChatPopupClickView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 300.0, 68.0)
                                                      owner:self] autorelease];

        _titleField = [[[NSTextField alloc] initWithFrame:NSMakeRect(12.0, 42.0, 276.0, 18.0)] autorelease];
        [_titleField setEditable:NO];
        [_titleField setSelectable:NO];
        [_titleField setBezeled:NO];
        [_titleField setDrawsBackground:NO];
        [_titleField setFont:[NSFont boldSystemFontOfSize:12.0]];
        [view addSubview:_titleField];

        _previewField = [[[NSTextField alloc] initWithFrame:NSMakeRect(12.0, 10.0, 276.0, 28.0)] autorelease];
        [_previewField setEditable:NO];
        [_previewField setSelectable:NO];
        [_previewField setBezeled:NO];
        [_previewField setDrawsBackground:NO];
        [_previewField setFont:[NSFont systemFontOfSize:11.0]];
        [[_previewField cell] setWraps:YES];
        [view addSubview:_previewField];

        [_panel setContentView:view];
        _buddyID = nil;
        _hideTimer = nil;
        _delegate = nil;
    }
    return self;
}

- (void)dealloc {
    [self hide];
    [_buddyID release];
    [_panel release];
    [super dealloc];
}

- (void)setDelegate:(id)delegate {
    _delegate = delegate;
}

- (BOOL)isVisible {
    return [_panel isVisible];
}

- (NSString *)currentBuddyID {
    return _buddyID;
}

- (void)showForBuddyID:(NSString *)buddyID
             buddyName:(NSString *)buddyName
             firstLine:(NSString *)firstLine {
    NSScreen *scr;
    NSRect vf;
    NSString *preview;
    NSRange nl;

    if (buddyID == nil || [buddyID length] == 0) {
        return;
    }
    [_buddyID release];
    _buddyID = [buddyID copy];

    preview = (firstLine != nil) ? firstLine : @"";
    nl = [preview rangeOfString:@"\n"];
    if (nl.location != NSNotFound) {
        preview = [preview substringToIndex:nl.location];
    }
    if ([preview length] > 90) {
        preview = [[preview substringToIndex:87] stringByAppendingString:@"..."];
    }

    [_titleField setStringValue:[NSString stringWithFormat:@"%@ replied:",
        (buddyName != nil ? buddyName : buddyID)]];
    [_previewField setStringValue:preview];

    scr = [NSScreen mainScreen];
    if (scr != nil) {
        vf = [scr visibleFrame];
        [_panel setFrameOrigin:NSMakePoint(
            NSMaxX(vf) - 316.0,
            NSMaxY(vf) - 84.0)];
    }
    [_panel orderFrontRegardless];

    if (_hideTimer != nil) {
        [_hideTimer invalidate];
        [_hideTimer release];
        _hideTimer = nil;
    }
    _hideTimer = [[NSTimer scheduledTimerWithTimeInterval:6.0
                                                   target:self
                                                 selector:@selector(_hideTimerFired:)
                                                 userInfo:nil
                                                  repeats:NO] retain];
}

- (void)_hideTimerFired:(NSTimer *)timer {
    (void)timer;
    [self hide];
}

- (void)hide {
    if (_hideTimer != nil) {
        [_hideTimer invalidate];
        [_hideTimer release];
        _hideTimer = nil;
    }
    [_panel orderOut:nil];
}

- (void)handleClick {
    NSString *bid = [[_buddyID copy] autorelease];

    [self hide];
    if (bid != nil && _delegate != nil
        && [_delegate respondsToSelector:@selector(chatPopupDidClickBuddyID:)]) {
        [_delegate chatPopupDidClickBuddyID:bid];
    }
}

@end
