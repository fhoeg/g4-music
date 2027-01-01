/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "VideoAppController.h"
#import "G4IPC.h"
#import <Carbon/Carbon.h>
#include <math.h>

static const CGFloat kG4VideoTopBarHeight = 76.0;
static const CGFloat kG4VideoBottomBarHeight = 24.0;
static const CGFloat kG4VideoLeftInitialWidth = 344.0;
static const CGFloat kG4VideoLeftMinWidth = 260.0;
static const CGFloat kG4VideoRightMinWidth = 360.0;
static const CGFloat kG4VideoDetailsHeight = 72.0;
static const CGFloat kG4VideoPictureGap = 8.0;
static const CGFloat kG4VideoFullScreenBarHeight = 56.0;

@interface VideoAppController (Private)
- (NSTextField *)_makeLabelWithFrame:(NSRect)frame
                                font:(NSFont *)font
                               align:(NSTextAlignment)align;
- (BOOL)_setField:(NSTextField *)field
           string:(NSString *)text
            cache:(NSString **)cacheSlot;
- (void)_setStatus:(NSString *)text isError:(BOOL)isError;
- (void)_layoutLeftPaneSubviews;
- (void)_updateSegmentWidths;
- (void)_updateChannelHeader;
- (void)_updateControlsForState;
- (void)_updateNowPlayingText;
- (void)_updateVideoDetails;
- (void)_updatePositionDisplay:(double)position duration:(double)duration force:(BOOL)force;
- (void)_redrawPlayingRowsIfNeeded;
- (void)_redrawRowIndex:(NSInteger)row;
- (void)_cancelPendingJump;
- (void)_queueJumpBySeconds:(double)delta;
- (void)_jumpTimerFired:(NSTimer *)timer;
- (void)_buildFullScreenControlsInView:(NSView *)fsContent;
- (BOOL)_isPointerOverFullScreenControls;
- (void)_showFullScreenControls;
- (void)_hideFullScreenControlsTimerFired:(NSTimer *)timer;
- (void)_cancelFullScreenHideTimer;
- (void)_setCursorHidden:(BOOL)hidden;
- (void)_startPerfTimerIfNeeded;
- (void)_stopPerfTimer;
- (void)_sampleCpuInfo:(host_cpu_load_info_data_t *)outInfo;
- (void)_perfTimerFired:(NSTimer *)timer;
- (void)_addTimerToAllModes:(NSTimer *)timer;
- (void)_requestThumbsForCurrentList;
- (NSDictionary *)_cellObjectForRow:(NSInteger)row;
- (void)_postReadyState:(BOOL)ready;
- (void)_handleDistributedCommandNote:(NSNotification *)note;
- (void)_handleDistributedPingNote:(NSNotification *)note;
- (void)_checkMPlayerAtLaunch:(NSTimer *)timer;
- (void)_showMPlayerProgressWindowWithMessage:(NSString *)message progress:(double)pct;
- (void)_closeMPlayerProgressWindow;
@end

@implementation VideoAppController

- (id)initWithApi:(G4Api *)api player:(G4VideoPlayer *)player {
    self = [super init];
    if (self != nil) {
        _api = [api retain];
        _player = [player retain];
        [_player setDelegate:self];

        _list = [[VideoList alloc] initWithApi:api];
        [_list setDelegate:self];

        _thumbs = [[G4VideoThumbCache alloc] initWithApi:api];
        [_thumbs setDelegate:self];

        _window = nil;
        _splitView = nil;
        _leftPane = nil;
        _rightPane = nil;
        _detailArea = nil;

        _back10Button = nil;
        _playPauseButton = nil;
        _fwd10Button = nil;
        _fullScreenButton = nil;
        _nowTitleField = nil;
        _nowSubField = nil;
        _elapsedField = nil;
        _seekSlider = nil;
        _remainingField = nil;
        _volumeSlider = nil;

        _searchField = nil;
        _searchKindControl = nil;
        _channelHeaderBar = nil;
        _backButton = nil;
        _channelTitleField = nil;
        _resultsScroll = nil;
        _resultsTable = nil;

        _pictureView = nil;
        _stageFrame = NSMakeRect(0.0, kG4VideoDetailsHeight + kG4VideoPictureGap, 640.0, 360.0);
        _detailTitleField = nil;
        _detailMetaField = nil;
        _showChannelButton = nil;

        _statusField = nil;

        _fullScreenWindow = nil;
        _fsControlBar = nil;
        _fsBack10Button = nil;
        _fsPlayPauseButton = nil;
        _fsFwd10Button = nil;
        _fsElapsedField = nil;
        _fsSeekSlider = nil;
        _fsRemainingField = nil;
        _fsVolumeSlider = nil;
        _fsExitButton = nil;
        _isFullScreen = NO;
        _fsControlsHidden = NO;
        _cursorHidden = NO;
        _fsHideTimer = nil;
        _fsHideDelay = 3.0;
        _testPointerOverFSControls = -1;

        _jumpTimer = nil;
        _jumpCoalesceInterval = 0.6;
        _pendingJumpBase = 0.0;
        _pendingJumpDelta = 0.0;

        _submittedSearchText = nil;
        _focusTableOnNextLoad = NO;

        _displayedPlayingID = nil;
        _lastDrawnPlayingID = nil;
        _lastStatusStr = nil;
        _lastStatusIsError = NO;
        _lastNowTitle = nil;
        _lastNowSub = nil;
        _lastDetailTitle = nil;
        _lastDetailMeta = nil;
        _lastWinElapsed = nil;
        _lastWinRemaining = nil;
        _lastWinSliderSec = -1;
        _lastWinSliderMaxSec = -1;
        _lastFSElapsed = nil;
        _lastFSRemaining = nil;
        _lastFSSliderSec = -1;
        _lastFSSliderMaxSec = -1;

        _perfTimer = nil;
        _perfLogInterval = 30.0;
        _hasCpuBaseline = NO;

        _textSetCount = 0;
        _tableReloadCount = 0;
        _rowRedrawCount = 0;
        _ipcRegistered = NO;

        _mplayerInstaller = nil;
        _pendingPlayVideo = nil;
        _launchMPlayerTimer = nil;
        _mplayerProgressWindow = nil;
        _mplayerProgressLabel = nil;
        _mplayerProgressBar = nil;
        _mplayerCancelButton = nil;
        _mplayerPromptCount = 0;
        _testMPlayerPromptChoice = -1;
        _lastMPlayerErrorCode = nil;
        _lastMPlayerErrorMessage = nil;
    }
    return self;
}

- (void)dealloc {
    [self unregisterIPC];
    if (_launchMPlayerTimer != nil) {
        [_launchMPlayerTimer invalidate];
        [_launchMPlayerTimer release];
        _launchMPlayerTimer = nil;
    }
    [self cancelGettingMPlayer:nil];
    [self _closeMPlayerProgressWindow];
    [_pendingPlayVideo release];
    [_lastMPlayerErrorCode release];
    [_lastMPlayerErrorMessage release];
    [self _cancelPendingJump];
    [self _stopPerfTimer];
    [self exitFullScreen];
    [self _setCursorHidden:NO];
    [_player setDelegate:nil];
    [_player setPictureView:nil];
    [_list setDelegate:nil];
    [_thumbs setDelegate:nil];
    [_thumbs resetForNewList];
    [_window setDelegate:nil];
    [_splitView setDelegate:nil];
    [_resultsTable setDataSource:nil];
    [_resultsTable setDelegate:nil];
    [_pictureView setDoubleClickTarget:nil action:NULL];
    [_pictureView release];
    [_window release];
    [_fullScreenWindow release];
    [_submittedSearchText release];
    [_displayedPlayingID release];
    [_lastDrawnPlayingID release];
    [_lastStatusStr release];
    [_lastNowTitle release];
    [_lastNowSub release];
    [_lastDetailTitle release];
    [_lastDetailMeta release];
    [_lastWinElapsed release];
    [_lastWinRemaining release];
    [_lastFSElapsed release];
    [_lastFSRemaining release];
    [_thumbs release];
    [_list release];
    [_player release];
    [_api release];
    [super dealloc];
}

/* --- Accessors --- */

- (NSWindow *)window { return _window; }
- (NSWindow *)fullScreenWindow { return _fullScreenWindow; }
- (BOOL)isFullScreen { return _isFullScreen; }
- (NSSplitView *)splitView { return _splitView; }
- (NSView *)leftPane { return _leftPane; }
- (NSView *)rightPane { return _rightPane; }
- (NSSearchField *)searchField { return _searchField; }
- (NSSegmentedControl *)searchKindControl { return _searchKindControl; }
- (NSView *)channelHeaderBar { return _channelHeaderBar; }
- (NSButton *)backButton { return _backButton; }
- (NSTextField *)channelTitleField { return _channelTitleField; }
- (PictureView *)pictureView { return _pictureView; }
- (G4VideoSymbolButton *)back10Button { return _back10Button; }
- (G4VideoSymbolButton *)playPauseButton { return _playPauseButton; }
- (G4VideoSymbolButton *)fwd10Button { return _fwd10Button; }
- (G4VideoSymbolButton *)fullScreenButton { return _fullScreenButton; }
- (G4VideoSeekSlider *)seekSlider { return _seekSlider; }
- (NSSlider *)volumeSlider { return _volumeSlider; }
- (NSTextField *)nowTitleField { return _nowTitleField; }
- (NSTextField *)nowSubField { return _nowSubField; }
- (NSTextField *)elapsedField { return _elapsedField; }
- (NSTextField *)remainingField { return _remainingField; }
- (NSTextField *)detailTitleField { return _detailTitleField; }
- (NSTextField *)detailMetaField { return _detailMetaField; }
- (NSButton *)showChannelButton { return _showChannelButton; }
- (NSTableView *)resultsTable { return _resultsTable; }
- (NSScrollView *)resultsScroll { return _resultsScroll; }
- (VideoList *)videoList { return _list; }
- (G4VideoThumbCache *)thumbCache { return _thumbs; }
- (NSArray *)videos { return [_list items]; }

- (G4FullScreenBarView *)fsControlBar { return _fsControlBar; }
- (G4VideoSymbolButton *)fsBack10Button { return _fsBack10Button; }
- (G4VideoSymbolButton *)fsPlayPauseButton { return _fsPlayPauseButton; }
- (G4VideoSymbolButton *)fsFwd10Button { return _fsFwd10Button; }
- (G4VideoSeekSlider *)fsSeekSlider { return _fsSeekSlider; }
- (G4VideoSeekSlider *)fsVolumeSlider { return _fsVolumeSlider; }
- (G4VideoSymbolButton *)fsExitButton { return _fsExitButton; }
- (BOOL)isFullScreenControlsHidden { return _fsControlsHidden; }
- (BOOL)isCursorHidden { return _cursorHidden; }

- (NSString *)statusMessage {
    if (_statusField == nil) {
        return @"";
    }
    return [_statusField stringValue];
}

- (void)setJumpCoalesceInterval:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _jumpCoalesceInterval = seconds;
    }
}

- (void)setFullScreenHideDelay:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _fsHideDelay = seconds;
    }
}

- (void)setTestPointerOverFSControls:(NSInteger)state {
    _testPointerOverFSControls = state;
}

- (void)setPerfLogInterval:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _perfLogInterval = seconds;
    }
}

- (NSInteger)textSetCount { return _textSetCount; }
- (NSInteger)tableReloadCount { return _tableReloadCount; }
- (NSInteger)rowRedrawCount { return _rowRedrawCount; }

- (void)resetRedrawCounters {
    _textSetCount = 0;
    _tableReloadCount = 0;
    _rowRedrawCount = 0;
}

/* --- Helpers --- */

- (NSTextField *)_makeLabelWithFrame:(NSRect)frame
                                font:(NSFont *)font
                               align:(NSTextAlignment)align {
    NSTextField *tf;
    NSTextFieldCell *cell;

    tf = [[[NSTextField alloc] initWithFrame:frame] autorelease];
    [tf setEditable:NO];
    [tf setSelectable:NO];
    [tf setBezeled:NO];
    [tf setDrawsBackground:NO];
    [tf setFont:font];
    [tf setAlignment:align];
    cell = [tf cell];
    if (cell != nil && [cell respondsToSelector:@selector(setLineBreakMode:)]) {
        [cell setLineBreakMode:NSLineBreakByTruncatingTail];
    }
    return tf;
}

- (BOOL)_setField:(NSTextField *)field
           string:(NSString *)text
            cache:(NSString **)cacheSlot {
    NSString *useText;

    if (field == nil) {
        return NO;
    }
    useText = (text != nil) ? text : @"";
    if (cacheSlot != NULL && *cacheSlot != nil && [*cacheSlot isEqualToString:useText]) {
        return NO;
    }
    [field setStringValue:useText];
    _textSetCount += 1;
    if (cacheSlot != NULL) {
        [*cacheSlot release];
        *cacheSlot = [useText copy];
    }
    return YES;
}

- (void)_setStatus:(NSString *)text isError:(BOOL)isError {
    NSString *useText;

    if (_statusField == nil) {
        return;
    }
    useText = (text != nil) ? text : @"";
    if (_lastStatusStr != nil && [_lastStatusStr isEqualToString:useText]
        && _lastStatusIsError == isError) {
        return;
    }
    [_statusField setStringValue:useText];
    _textSetCount += 1;
    [_lastStatusStr release];
    _lastStatusStr = [useText copy];
    _lastStatusIsError = isError;

    if (isError) {
        [_statusField setTextColor:[NSColor colorWithCalibratedRed:0.70
                                                             green:0.08
                                                              blue:0.08
                                                             alpha:1.0]];
    } else {
        [_statusField setTextColor:[NSColor colorWithCalibratedWhite:0.20 alpha:1.0]];
    }
}

/* --- Build UI (brushed metal, matches G4 Music proportions) --- */

- (void)buildUI {
    NSRect winRect;
    NSUInteger styleMask;
    NSView *content;
    NSRect cb;
    NSView *topBar;
    NSBox *lcdBox;
    NSView *lcdContent;
    NSRect lcdBounds;
    NSTextField *volLabel;
    CGFloat splitHeight;
    CGFloat splitWidth;
    CGFloat dividerW;
    CGFloat rightWidth;
    NSRect lpBounds;
    NSRect rpBounds;
    NSSearchFieldCell *sfc;
    NSTableColumn *col;
    G4VideoItemCell *itemCell;
    NSString *backLabel;

    if (_window != nil) {
        return;
    }

    /* Content 1012 x 540 fits inside 1024 x 768 and gives 640 x 360 picture. */
    winRect = NSMakeRect(6.0, 100.0, 1012.0, 540.0);
    styleMask = NSTitledWindowMask
        | NSClosableWindowMask
        | NSMiniaturizableWindowMask
        | NSResizableWindowMask
        | NSTexturedBackgroundWindowMask;

    _window = [[NSWindow alloc] initWithContentRect:winRect
                                          styleMask:styleMask
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    [_window setTitle:@"G4 Video"];
    [_window setContentMinSize:NSMakeSize(780.0, 480.0)];
    [_window setReleasedWhenClosed:NO];
    [_window setDelegate:(id)self];
    [_window center];

    content = [_window contentView];
    cb = [content bounds];
    splitHeight = NSHeight(cb) - kG4VideoTopBarHeight - kG4VideoBottomBarHeight;

    /* Top control bar (height 76) */
    topBar = [[[NSView alloc] initWithFrame:
        NSMakeRect(0.0, NSHeight(cb) - kG4VideoTopBarHeight,
                   NSWidth(cb), kG4VideoTopBarHeight)] autorelease];
    [topBar setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [content addSubview:topBar];

    _back10Button = [[[G4VideoSymbolButton alloc] initWithFrame:
        NSMakeRect(12.0, 22.0, 34.0, 32.0)] autorelease];
    [_back10Button setSymbol:G4VideoSymbolBack10];
    [_back10Button setTarget:self];
    [_back10Button setAction:@selector(jumpBack10:)];
    [_back10Button setToolTip:@"Back 10 Seconds (Left Arrow)"];
    [_back10Button setEnabled:NO];
    [topBar addSubview:_back10Button];

    _playPauseButton = [[[G4VideoSymbolButton alloc] initWithFrame:
        NSMakeRect(50.0, 22.0, 38.0, 32.0)] autorelease];
    [_playPauseButton setSymbol:G4VideoSymbolPlay];
    [_playPauseButton setTarget:self];
    [_playPauseButton setAction:@selector(playPauseClicked:)];
    [_playPauseButton setToolTip:@"Play / Pause (Space)"];
    [_playPauseButton setEnabled:NO];
    [topBar addSubview:_playPauseButton];

    _fwd10Button = [[[G4VideoSymbolButton alloc] initWithFrame:
        NSMakeRect(92.0, 22.0, 34.0, 32.0)] autorelease];
    [_fwd10Button setSymbol:G4VideoSymbolFwd10];
    [_fwd10Button setTarget:self];
    [_fwd10Button setAction:@selector(jumpForward10:)];
    [_fwd10Button setToolTip:@"Forward 10 Seconds (Right Arrow)"];
    [_fwd10Button setEnabled:NO];
    [topBar addSubview:_fwd10Button];

    /* Center LCD info + progress bar */
    lcdBox = [[[NSBox alloc] initWithFrame:
        NSMakeRect(138.0, 6.0, NSWidth(cb) - 292.0, 64.0)] autorelease];
    [lcdBox setTitlePosition:NSNoTitle];
    [lcdBox setBorderType:NSBezelBorder];
    [lcdBox setContentViewMargins:NSMakeSize(4.0, 2.0)];
    [lcdBox setAutoresizingMask:NSViewWidthSizable];
    [topBar addSubview:lcdBox];

    lcdContent = [lcdBox contentView];
    lcdBounds = [lcdContent bounds];

    _nowTitleField = [self _makeLabelWithFrame:
        NSMakeRect(6.0, NSHeight(lcdBounds) - 18.0, NSWidth(lcdBounds) - 12.0, 17.0)
                                          font:[NSFont boldSystemFontOfSize:12.0]
                                         align:NSCenterTextAlignment];
    [_nowTitleField setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_nowTitleField setTextColor:[NSColor colorWithCalibratedWhite:0.10 alpha:1.0]];
    [self _setField:_nowTitleField string:@"G4 Video" cache:&_lastNowTitle];
    [lcdContent addSubview:_nowTitleField];

    _nowSubField = [self _makeLabelWithFrame:
        NSMakeRect(6.0, NSHeight(lcdBounds) - 34.0, NSWidth(lcdBounds) - 12.0, 15.0)
                                        font:[NSFont systemFontOfSize:11.0]
                                       align:NSCenterTextAlignment];
    [_nowSubField setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_nowSubField setTextColor:[NSColor colorWithCalibratedWhite:0.25 alpha:1.0]];
    [self _setField:_nowSubField string:@"Stopped" cache:&_lastNowSub];
    [lcdContent addSubview:_nowSubField];

    _elapsedField = [self _makeLabelWithFrame:
        NSMakeRect(4.0, 1.0, 48.0, 15.0)
                                         font:[NSFont systemFontOfSize:10.0]
                                        align:NSRightTextAlignment];
    [_elapsedField setAutoresizingMask:(NSViewMaxXMargin | NSViewMaxYMargin)];
    [_elapsedField setTextColor:[NSColor colorWithCalibratedWhite:0.25 alpha:1.0]];
    [self _setField:_elapsedField string:@"0:00" cache:&_lastWinElapsed];
    [lcdContent addSubview:_elapsedField];

    _seekSlider = [[[G4VideoSeekSlider alloc] initWithFrame:
        NSMakeRect(56.0, 1.0, NSWidth(lcdBounds) - 112.0, 16.0)] autorelease];
    [_seekSlider setMinValue:0.0];
    [_seekSlider setMaxValue:1.0];
    [_seekSlider setDoubleValue:0.0];
    [_seekSlider setContinuous:YES];
    [_seekSlider setEnabled:NO];
    [_seekSlider setRefusesFirstResponder:YES];
    if ([[_seekSlider cell] respondsToSelector:@selector(setControlSize:)]) {
        [[_seekSlider cell] setControlSize:NSSmallControlSize];
    }
    [_seekSlider setTarget:self];
    [_seekSlider setAction:@selector(seekSliderChanged:)];
    [_seekSlider setReleaseTarget:self action:@selector(seekSliderReleased:)];
    [_seekSlider setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    [_seekSlider setToolTip:@"Position"];
    [lcdContent addSubview:_seekSlider];

    _remainingField = [self _makeLabelWithFrame:
        NSMakeRect(NSWidth(lcdBounds) - 52.0, 1.0, 48.0, 15.0)
                                           font:[NSFont systemFontOfSize:10.0]
                                          align:NSLeftTextAlignment];
    [_remainingField setAutoresizingMask:(NSViewMinXMargin | NSViewMaxYMargin)];
    [_remainingField setTextColor:[NSColor colorWithCalibratedWhite:0.25 alpha:1.0]];
    [self _setField:_remainingField string:@"-0:00" cache:&_lastWinRemaining];
    [lcdContent addSubview:_remainingField];

    /* Right volume slider + Full Screen button */
    volLabel = [self _makeLabelWithFrame:
        NSMakeRect(NSWidth(cb) - 144.0, 44.0, 92.0, 14.0)
                                    font:[NSFont systemFontOfSize:10.0]
                                   align:NSCenterTextAlignment];
    [volLabel setAutoresizingMask:NSViewMinXMargin];
    [volLabel setTextColor:[NSColor colorWithCalibratedWhite:0.20 alpha:1.0]];
    [volLabel setStringValue:@"Volume"];
    [topBar addSubview:volLabel];

    _volumeSlider = [[[NSSlider alloc] initWithFrame:
        NSMakeRect(NSWidth(cb) - 144.0, 22.0, 92.0, 18.0)] autorelease];
    [_volumeSlider setMinValue:0.0];
    [_volumeSlider setMaxValue:25.0];
    [_volumeSlider setDoubleValue:(double)[_player volume]];
    [_volumeSlider setContinuous:YES];
    [_volumeSlider setRefusesFirstResponder:YES];
    if ([[_volumeSlider cell] respondsToSelector:@selector(setControlSize:)]) {
        [[_volumeSlider cell] setControlSize:NSSmallControlSize];
    }
    [_volumeSlider setTarget:self];
    [_volumeSlider setAction:@selector(volumeSliderChanged:)];
    [_volumeSlider setAutoresizingMask:NSViewMinXMargin];
    [_volumeSlider setToolTip:@"Volume (Cmd-Up / Cmd-Down)"];
    [topBar addSubview:_volumeSlider];

    _fullScreenButton = [[[G4VideoSymbolButton alloc] initWithFrame:
        NSMakeRect(NSWidth(cb) - 44.0, 22.0, 32.0, 32.0)] autorelease];
    [_fullScreenButton setSymbol:G4VideoSymbolFullScreen];
    [_fullScreenButton setTarget:self];
    [_fullScreenButton setAction:@selector(toggleFullScreen:)];
    [_fullScreenButton setAutoresizingMask:NSViewMinXMargin];
    [_fullScreenButton setToolTip:@"Full Screen (F)"];
    [topBar addSubview:_fullScreenButton];

    /* Middle split view (10 + 344 + divider + 640 + 10 = 1012) */
    splitWidth = NSWidth(cb) - 20.0;
    _splitView = [[[NSSplitView alloc] initWithFrame:
        NSMakeRect(10.0, kG4VideoBottomBarHeight, splitWidth, splitHeight)] autorelease];
    [_splitView setVertical:YES];
    [_splitView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [_splitView setDelegate:(id)self];
    [content addSubview:_splitView];

    dividerW = [_splitView dividerThickness];
    rightWidth = splitWidth - kG4VideoLeftInitialWidth - dividerW;
    if (rightWidth < kG4VideoRightMinWidth) {
        rightWidth = kG4VideoRightMinWidth;
    }

    /* Left pane: search field, Videos|Channels switch, optional channel header, results list */
    _leftPane = [[[NSView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, kG4VideoLeftInitialWidth, splitHeight)] autorelease];
    [_leftPane setAutoresizingMask:NSViewHeightSizable];
    lpBounds = [_leftPane bounds];

    _searchField = [[[NSSearchField alloc] initWithFrame:
        NSMakeRect(2.0, NSHeight(lpBounds) - 24.0, NSWidth(lpBounds) - 4.0, 22.0)] autorelease];
    [_searchField setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_searchField setFont:[NSFont systemFontOfSize:12.0]];
    sfc = [_searchField cell];
    if (sfc != nil) {
        if ([sfc respondsToSelector:@selector(setSendsWholeSearchString:)]) {
            [sfc setSendsWholeSearchString:YES];
        }
        if ([sfc respondsToSelector:@selector(setSendsSearchStringImmediately:)]) {
            [sfc setSendsSearchStringImmediately:NO];
        }
        if ([sfc respondsToSelector:@selector(setPlaceholderString:)]) {
            [sfc setPlaceholderString:@"Search YouTube"];
        }
    }
    [_searchField setTarget:self];
    [_searchField setAction:@selector(searchSubmitted:)];
    [_leftPane addSubview:_searchField];

    _searchKindControl = [[[NSSegmentedControl alloc] initWithFrame:
        NSMakeRect(2.0, NSHeight(lpBounds) - 50.0, NSWidth(lpBounds) - 4.0, 21.0)] autorelease];
    [_searchKindControl setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_searchKindControl setSegmentCount:2];
    [_searchKindControl setLabel:@"Videos" forSegment:0];
    [_searchKindControl setLabel:@"Channels" forSegment:1];
    if ([[_searchKindControl cell] respondsToSelector:@selector(setTrackingMode:)]) {
        [[_searchKindControl cell] setTrackingMode:NSSegmentSwitchTrackingSelectOne];
    }
    if ([[_searchKindControl cell] respondsToSelector:@selector(setControlSize:)]) {
        [[_searchKindControl cell] setControlSize:NSSmallControlSize];
    }
    [_searchKindControl setFont:[NSFont systemFontOfSize:11.0]];
    [_searchKindControl setSelectedSegment:0];
    [_searchKindControl setRefusesFirstResponder:YES];
    [_searchKindControl setTarget:self];
    [_searchKindControl setAction:@selector(searchKindChanged:)];
    [_leftPane addSubview:_searchKindControl];

    /* Channel header bar (visible only when browsing a channel) */
    _channelHeaderBar = [[[NSView alloc] initWithFrame:
        NSMakeRect(0.0, NSHeight(lpBounds) - 84.0, NSWidth(lpBounds), 30.0)] autorelease];
    [_channelHeaderBar setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_channelHeaderBar setHidden:YES];

    backLabel = [NSString stringWithUTF8String:"\xE2\x80\xB9 Back"];
    _backButton = [[[NSButton alloc] initWithFrame:NSMakeRect(1.0, 4.0, 68.0, 22.0)] autorelease];
    [_backButton setTitle:backLabel];
    [_backButton setButtonType:NSMomentaryPushInButton];
    [_backButton setBezelStyle:NSTexturedSquareBezelStyle];   /* Tiger */
    [_backButton setFont:[NSFont systemFontOfSize:11.0]];
    [_backButton setRefusesFirstResponder:YES];
    [_backButton setTarget:self];
    [_backButton setAction:@selector(goBack:)];
    [_backButton setToolTip:@"Back to Search Results (Cmd-[)"];
    [_channelHeaderBar addSubview:_backButton];

    _channelTitleField = [self _makeLabelWithFrame:
        NSMakeRect(76.0, 7.0, NSWidth(lpBounds) - 78.0, 16.0)
                                              font:[NSFont boldSystemFontOfSize:12.0]
                                             align:NSLeftTextAlignment];
    [_channelTitleField setAutoresizingMask:NSViewWidthSizable];
    [_channelTitleField setTextColor:[NSColor colorWithCalibratedWhite:0.12 alpha:1.0]];
    [_channelHeaderBar addSubview:_channelTitleField];
    [_leftPane addSubview:_channelHeaderBar];

    /* Single-column two-line results table */
    _resultsScroll = [[[NSScrollView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(lpBounds), NSHeight(lpBounds) - 54.0)] autorelease];
    [_resultsScroll setHasVerticalScroller:YES];
    [_resultsScroll setHasHorizontalScroller:NO];
    [_resultsScroll setAutohidesScrollers:YES];
    [_resultsScroll setBorderType:NSBezelBorder];
    [_resultsScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    _resultsTable = [[[NSTableView alloc] initWithFrame:[[_resultsScroll contentView] bounds]] autorelease];
    [_resultsTable setUsesAlternatingRowBackgroundColors:YES];
    [_resultsTable setAllowsColumnReordering:NO];
    [_resultsTable setAllowsColumnSelection:NO];
    [_resultsTable setAllowsMultipleSelection:NO];
    [_resultsTable setAllowsEmptySelection:YES];
    [_resultsTable setRowHeight:42.0];
    [_resultsTable setIntercellSpacing:NSMakeSize(0.0, 1.0)];
    [_resultsTable setHeaderView:nil];
    [_resultsTable setCornerView:nil];
    [_resultsTable setFocusRingType:NSFocusRingTypeNone];
    [_resultsTable setColumnAutoresizingStyle:NSTableViewUniformColumnAutoresizingStyle];

    col = [[[NSTableColumn alloc] initWithIdentifier:@"item"] autorelease];
    [col setWidth:(NSWidth(lpBounds) - 4.0)];
    [col setMinWidth:180.0];
    [col setEditable:NO];
    [col setResizingMask:NSTableColumnAutoresizingMask];
    itemCell = [[[G4VideoItemCell alloc] init] autorelease];
    [col setDataCell:itemCell];
    [_resultsTable addTableColumn:col];

    [_resultsTable setDataSource:(id)self];
    [_resultsTable setDelegate:(id)self];
    [_resultsTable setTarget:self];
    [_resultsTable setDoubleAction:@selector(tableDoubleClicked:)];

    [_resultsScroll setDocumentView:_resultsTable];
    [_leftPane addSubview:_resultsScroll];
    [_splitView addSubview:_leftPane];

    /* Right pane: PictureView (640 x 360) + video details (72 below) */
    _rightPane = [[[NSView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, rightWidth, splitHeight)] autorelease];
    [_rightPane setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    rpBounds = [_rightPane bounds];

    _stageFrame = NSMakeRect(0.0,
                             kG4VideoDetailsHeight + kG4VideoPictureGap,
                             NSWidth(rpBounds),
                             NSHeight(rpBounds) - kG4VideoDetailsHeight - kG4VideoPictureGap);
    _pictureView = [[PictureView alloc] initWithFrame:_stageFrame];
    [_pictureView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [_pictureView setEnlargeToFit:YES];
    [_pictureView setDoubleClickTarget:self action:@selector(toggleFullScreen:)];
    [_rightPane addSubview:_pictureView];
    [_player setPictureView:_pictureView];

    _detailArea = [[[NSView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(rpBounds), kG4VideoDetailsHeight)] autorelease];
    [_detailArea setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];

    _detailTitleField = [self _makeLabelWithFrame:
        NSMakeRect(2.0, 44.0, NSWidth(rpBounds) - 4.0, 20.0)
                                             font:[NSFont boldSystemFontOfSize:13.0]
                                            align:NSLeftTextAlignment];
    [_detailTitleField setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_detailTitleField setTextColor:[NSColor colorWithCalibratedWhite:0.10 alpha:1.0]];
    [self _setField:_detailTitleField string:@"" cache:&_lastDetailTitle];
    [_detailArea addSubview:_detailTitleField];

    _detailMetaField = [self _makeLabelWithFrame:
        NSMakeRect(2.0, 20.0, NSWidth(rpBounds) - 128.0, 18.0)
                                            font:[NSFont systemFontOfSize:11.0]
                                           align:NSLeftTextAlignment];
    [_detailMetaField setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_detailMetaField setTextColor:[NSColor colorWithCalibratedWhite:0.25 alpha:1.0]];
    [self _setField:_detailMetaField string:@"" cache:&_lastDetailMeta];
    [_detailArea addSubview:_detailMetaField];

    _showChannelButton = [[[NSButton alloc] initWithFrame:
        NSMakeRect(NSWidth(rpBounds) - 118.0, 17.0, 116.0, 22.0)] autorelease];
    [_showChannelButton setTitle:@"Show Channel"];
    [_showChannelButton setButtonType:NSMomentaryPushInButton];
    [_showChannelButton setBezelStyle:NSTexturedRoundedBezelStyle];
    if ([[_showChannelButton cell] respondsToSelector:@selector(setControlSize:)]) {
        [[_showChannelButton cell] setControlSize:NSSmallControlSize];
    }
    [_showChannelButton setFont:[NSFont systemFontOfSize:11.0]];
    [_showChannelButton setRefusesFirstResponder:YES];
    [_showChannelButton setAutoresizingMask:(NSViewMinXMargin | NSViewMinYMargin)];
    [_showChannelButton setTarget:self];
    [_showChannelButton setAction:@selector(showChannelClicked:)];
    [_showChannelButton setToolTip:@"Show Videos from This Channel"];
    [_showChannelButton setEnabled:NO];
    [_detailArea addSubview:_showChannelButton];

    [_rightPane addSubview:_detailArea];
    [_splitView addSubview:_rightPane];
    [_splitView adjustSubviews];
    [self _updateSegmentWidths];

    /* Bottom status line (height 24) */
    _statusField = [self _makeLabelWithFrame:
        NSMakeRect(10.0, 4.0, NSWidth(cb) - 20.0, 16.0)
                                        font:[NSFont systemFontOfSize:11.0]
                                       align:NSLeftTextAlignment];
    [_statusField setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    [self _setStatus:@"Type a search and press Return." isError:NO];
    [content addSubview:_statusField];
}

- (void)buildMenus {
    NSMenu *mainMenu;
    NSMenuItem *appItem;
    NSMenu *appMenu;
    NSMenuItem *editItem;
    NSMenu *editMenu;
    NSMenuItem *viewItem;
    NSMenu *viewMenu;
    NSMenuItem *ctrlItem;
    NSMenu *ctrlMenu;
    NSMenuItem *mi;
    SEL appleMenuSel;
    unichar upKeyChar;
    unichar downKeyChar;
    NSString *upKey;
    NSString *downKey;

    mainMenu = [[[NSMenu alloc] initWithTitle:@"MainMenu"] autorelease];

    /* Application menu */
    /* Both titles stay empty: Tiger writes the app's name itself, and a
     * titled item here shows up as a blank slot next to the Apple menu. */
    appItem = [[[NSMenuItem alloc] initWithTitle:@""
                                          action:NULL
                                   keyEquivalent:@""] autorelease];
    appMenu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [appMenu addItemWithTitle:@"About G4 Video"
                       action:@selector(orderFrontStandardAboutPanel:)
                keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Hide G4 Video"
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
    [appMenu addItemWithTitle:@"Quit G4 Video"
                       action:@selector(terminate:)
                keyEquivalent:@"q"];
    [appItem setSubmenu:appMenu];
    [mainMenu addItem:appItem];

    /* Edit menu (Cut/Copy/Paste + Find Cmd-F) */
    editItem = [[[NSMenuItem alloc] initWithTitle:@"Edit"
                                           action:NULL
                                    keyEquivalent:@""] autorelease];
    editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [editMenu addItem:[NSMenuItem separatorItem]];
    mi = [editMenu addItemWithTitle:@"Find"
                             action:@selector(focusSearch:)
                      keyEquivalent:@"f"];
    [mi setTarget:self];
    [editItem setSubmenu:editMenu];
    [mainMenu addItem:editItem];

    /* View menu (Back Cmd-[, Show Channel, Full Screen Cmd-Return, Close Window) */
    viewItem = [[[NSMenuItem alloc] initWithTitle:@"View"
                                           action:NULL
                                    keyEquivalent:@""] autorelease];
    viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    mi = [viewMenu addItemWithTitle:@"Back"
                             action:@selector(goBack:)
                      keyEquivalent:@"["];
    [mi setKeyEquivalentModifierMask:NSCommandKeyMask];
    [mi setTarget:self];

    mi = [viewMenu addItemWithTitle:@"Show Channel"
                             action:@selector(showChannelClicked:)
                      keyEquivalent:@""];
    [mi setTarget:self];

    [viewMenu addItem:[NSMenuItem separatorItem]];
    mi = [viewMenu addItemWithTitle:@"Full Screen"
                             action:@selector(toggleFullScreen:)
                      keyEquivalent:@"\r"];
    [mi setKeyEquivalentModifierMask:NSCommandKeyMask];
    [mi setTarget:self];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [viewMenu addItemWithTitle:@"Close Window"
                        action:@selector(performClose:)
                 keyEquivalent:@"w"];
    [viewItem setSubmenu:viewMenu];
    [mainMenu addItem:viewItem];

    /* Controls menu */
    ctrlItem = [[[NSMenuItem alloc] initWithTitle:@"Controls"
                                           action:NULL
                                    keyEquivalent:@""] autorelease];
    ctrlMenu = [[[NSMenu alloc] initWithTitle:@"Controls"] autorelease];
    mi = [ctrlMenu addItemWithTitle:@"Play / Pause"
                             action:@selector(handleSpaceKey)
                      keyEquivalent:@""];
    [mi setTarget:self];

    mi = [ctrlMenu addItemWithTitle:@"Back 10 Seconds"
                             action:@selector(jumpBack10:)
                      keyEquivalent:@""];
    [mi setTarget:self];

    mi = [ctrlMenu addItemWithTitle:@"Forward 10 Seconds"
                             action:@selector(jumpForward10:)
                      keyEquivalent:@""];
    [mi setTarget:self];

    [ctrlMenu addItem:[NSMenuItem separatorItem]];
    upKeyChar = NSUpArrowFunctionKey;
    downKeyChar = NSDownArrowFunctionKey;
    upKey = [NSString stringWithCharacters:&upKeyChar length:1];
    downKey = [NSString stringWithCharacters:&downKeyChar length:1];

    mi = [ctrlMenu addItemWithTitle:@"Volume Up"
                             action:@selector(volumeUp:)
                      keyEquivalent:upKey];
    [mi setKeyEquivalentModifierMask:NSCommandKeyMask];
    [mi setTarget:self];

    mi = [ctrlMenu addItemWithTitle:@"Volume Down"
                             action:@selector(volumeDown:)
                      keyEquivalent:downKey];
    [mi setKeyEquivalentModifierMask:NSCommandKeyMask];
    [mi setTarget:self];

    [ctrlItem setSubmenu:ctrlMenu];
    [mainMenu addItem:ctrlItem];

    [NSApp setMainMenu:mainMenu];

    /* Required on 10.4 Tiger when creating menus without a nib */
    appleMenuSel = NSSelectorFromString(@"setAppleMenu:");
    if ([NSApp respondsToSelector:appleMenuSel]) {
        [NSApp performSelector:appleMenuSel withObject:appMenu];
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL act = [item action];

    if (act == @selector(goBack:)) {
        return [_list canGoBack];
    }
    if (act == @selector(showChannelClicked:)) {
        NSDictionary *cur = [_player currentVideo];
        NSString *cid = (cur != nil) ? [cur objectForKey:@"channel_id"] : nil;
        return (cid != nil && [cid length] > 0);
    }
    if (act == @selector(handleSpaceKey)) {
        return ([_player currentVideo] != nil && [_player state] != G4VideoStatePreparing);
    }
    if (act == @selector(jumpBack10:) || act == @selector(jumpForward10:)) {
        return ([_player currentVideo] != nil && [_player duration] > 0.0);
    }
    return YES;
}

/* --- Split view layout & constraints --- */

- (CGFloat)splitView:(NSSplitView *)sender
    constrainMinCoordinate:(CGFloat)proposedMin
               ofSubviewAt:(NSInteger)offset {
    (void)sender;
    (void)proposedMin;
    if (offset == 0) {
        return kG4VideoLeftMinWidth;
    }
    return proposedMin;
}

- (CGFloat)splitView:(NSSplitView *)sender
    constrainMaxCoordinate:(CGFloat)proposedMax
               ofSubviewAt:(NSInteger)offset {
    if (offset == 0 && sender != nil) {
        CGFloat maxW = NSWidth([sender bounds]) - [sender dividerThickness] - kG4VideoRightMinWidth;
        if (maxW < kG4VideoLeftMinWidth) {
            maxW = kG4VideoLeftMinWidth;
        }
        return maxW;
    }
    return proposedMax;
}

- (void)splitViewDidResizeSubviews:(NSNotification *)note {
    (void)note;
    [self _updateSegmentWidths];
    [self _layoutLeftPaneSubviews];
}

- (void)_updateSegmentWidths {
    CGFloat w;
    CGFloat each;

    if (_searchKindControl == nil || _leftPane == nil) {
        return;
    }
    w = NSWidth([_leftPane bounds]) - 8.0;
    if (w < 160.0) {
        w = 160.0;
    }
    each = floor((w - 6.0) * 0.5);
    [_searchKindControl setWidth:each forSegment:0];
    [_searchKindControl setWidth:each forSegment:1];
}

- (void)_layoutLeftPaneSubviews {
    NSRect b;
    BOOL inChan;
    CGFloat scrollH;

    if (_leftPane == nil || _resultsScroll == nil) {
        return;
    }
    b = [_leftPane bounds];
    inChan = [_list isInChannel];
    if (_channelHeaderBar != nil) {
        [_channelHeaderBar setHidden:!inChan];
        [_channelHeaderBar setFrame:NSMakeRect(0.0, NSHeight(b) - 84.0, NSWidth(b), 30.0)];
    }
    scrollH = NSHeight(b) - (inChan ? 92.0 : 54.0);
    if (scrollH < 40.0) {
        scrollH = 40.0;
    }
    [_resultsScroll setFrame:NSMakeRect(0.0, 0.0, NSWidth(b), scrollH)];
    if (_resultsTable != nil) {
        [_resultsTable sizeLastColumnToFit];
    }
}

- (void)_updateChannelHeader {
    BOOL inChan = [_list isInChannel];
    NSString *title = [_list channelTitle];

    if (_backButton != nil) {
        [_backButton setEnabled:[_list canGoBack]];
        [_backButton setHidden:![_list canGoBack]];
    }
    if (_channelTitleField != nil) {
        CGFloat x = [_list canGoBack] ? 74.0 : 4.0;
        CGFloat bw = (_channelHeaderBar != nil) ? NSWidth([_channelHeaderBar bounds]) : 260.0;
        [_channelTitleField setFrame:NSMakeRect(x, 4.0, bw - x - 4.0, 16.0)];
        [_channelTitleField setStringValue:(inChan && title != nil ? title : @"")];
    }
    [self _layoutLeftPaneSubviews];
}

/* --- Application & Window delegate --- */

/* The menus must exist before launching finishes: built later, Tiger has
 * already put up its own blank application menu and ours sits beside it. */
- (void)applicationWillFinishLaunching:(NSNotification *)note {
    (void)note;
    [self buildMenus];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    [self buildUI];
    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:_searchField];
    [NSApp activateIgnoringOtherApps:YES];
    [self registerIPC];
    if (![self hasUsableMPlayer]) {
        if (_launchMPlayerTimer != nil) {
            [_launchMPlayerTimer invalidate];
            [_launchMPlayerTimer release];
            _launchMPlayerTimer = nil;
        }
        _launchMPlayerTimer = [[NSTimer timerWithTimeInterval:0.05
                                                       target:self
                                                     selector:@selector(_checkMPlayerAtLaunch:)
                                                     userInfo:nil
                                                      repeats:NO] retain];
        [self _addTimerToAllModes:_launchMPlayerTimer];
    }
}

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    [self unregisterIPC];
    if (_launchMPlayerTimer != nil) {
        [_launchMPlayerTimer invalidate];
        [_launchMPlayerTimer release];
        _launchMPlayerTimer = nil;
    }
    [self cancelGettingMPlayer:nil];
    [self _cancelPendingJump];
    [self _stopPerfTimer];
    [self exitFullScreen];
    [_player stop];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

- (void)windowWillClose:(NSNotification *)note {
    if ([note object] == _window) {
        if (_launchMPlayerTimer != nil) {
            [_launchMPlayerTimer invalidate];
            [_launchMPlayerTimer release];
            _launchMPlayerTimer = nil;
        }
        [self cancelGettingMPlayer:nil];
        [self _cancelPendingJump];
        [self _stopPerfTimer];
        [self exitFullScreen];
        [_player stop];
        [NSApp terminate:nil];
    }
}

/* --- Search & Navigation --- */

- (void)searchSubmitted:(id)sender {
    NSString *raw;
    BOOL channels;

    (void)sender;
    if (_searchField == nil) {
        return;
    }
    raw = [_searchField stringValue];
    channels = (_searchKindControl != nil && [_searchKindControl selectedSegment] == 1);
    [self performSearchWithQuery:raw channels:channels];
}

- (void)searchKindChanged:(id)sender {
    NSString *raw;
    BOOL channels;

    (void)sender;
    channels = (_searchKindControl != nil && [_searchKindControl selectedSegment] == 1);
    raw = (_searchField != nil) ? [_searchField stringValue] : nil;
    if (raw == nil || [[raw stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] length] == 0) {
        raw = [_list searchQuery];
    }
    if (raw != nil && [[raw stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] length] > 0) {
        [self performSearchWithQuery:raw channels:channels];
    }
}

- (void)performSearchWithQuery:(NSString *)query {
    BOOL channels = (_searchKindControl != nil && [_searchKindControl selectedSegment] == 1);
    [self performSearchWithQuery:query channels:channels];
}

- (void)performSearchWithQuery:(NSString *)query channels:(BOOL)channels {
    NSString *trimmed;

    if (query == nil) {
        return;
    }
    trimmed = [query stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length] == 0) {
        return;
    }

    if (_searchKindControl != nil) {
        [_searchKindControl setSelectedSegment:(channels ? 1 : 0)];
    }
    if (_searchField != nil && ![[_searchField stringValue] isEqualToString:query]) {
        [_searchField setStringValue:query];
    }

    [_submittedSearchText release];
    _submittedSearchText = (_searchField != nil)
        ? [[_searchField stringValue] copy]
        : [query copy];
    _focusTableOnNextLoad = YES;

    [_list searchWithQuery:trimmed channels:channels];
    [self _updateChannelHeader];
}

- (void)goBack:(id)sender {
    (void)sender;
    if ([_list goBack]) {
        if (_searchKindControl != nil) {
            [_searchKindControl setSelectedSegment:([_list searchIsChannels] ? 1 : 0)];
        }
        [self _updateChannelHeader];
    }
}

- (void)showChannelClicked:(id)sender {
    NSDictionary *cur;
    NSString *cid;
    NSString *chName;
    NSPoint origin;
    NSInteger selRow;

    (void)sender;
    cur = [_player currentVideo];
    if (cur == nil) {
        return;
    }
    cid = [cur objectForKey:@"channel_id"];
    if (cid == nil || [cid length] == 0) {
        return;
    }
    chName = [cur objectForKey:@"channel"];
    if (_isFullScreen) {
        [self exitFullScreen];
    }
    origin = (_resultsScroll != nil)
        ? [[_resultsScroll contentView] bounds].origin
        : NSZeroPoint;
    selRow = (_resultsTable != nil) ? [_resultsTable selectedRow] : -1;
    _focusTableOnNextLoad = YES;
    [_submittedSearchText release];
    _submittedSearchText = (_searchField != nil) ? [[_searchField stringValue] copy] : nil;

    [_list openChannelID:cid
                   title:chName
            scrollOrigin:origin
             selectedRow:selRow];
    [self _updateChannelHeader];
}

/* --- VideoListDelegate --- */

- (void)videoListDidStartLoading:(VideoList *)list isMore:(BOOL)isMore {
    NSString *ellipsis;

    (void)list;
    ellipsis = [NSString stringWithUTF8String:"\xE2\x80\xA6"];
    if (isMore) {
        [self _setStatus:[NSString stringWithFormat:@"Loading more%@", ellipsis] isError:NO];
        if ([_list hasMore]) {
            [self _redrawRowIndex:[_list itemCount]];
        }
    } else {
        /* New search or channel already cleared old items; reload table immediately. */
        [_thumbs resetForNewList];
        [self _updateChannelHeader];
        if (_resultsTable != nil) {
            [_resultsTable reloadData];
            _tableReloadCount += 1;
        }
        if ([_list isInChannel]) {
            [self _setStatus:[NSString stringWithFormat:@"Loading channel%@", ellipsis] isError:NO];
        } else {
            [self _setStatus:[NSString stringWithFormat:@"Searching%@", ellipsis] isError:NO];
        }
    }
}

- (void)videoList:(VideoList *)list
    didUpdateItemsRestoreScroll:(BOOL)restoreScroll
                   scrollOrigin:(NSPoint)origin
                    selectedRow:(NSInteger)selectedRow
                       isAppend:(BOOL)isAppend {
    NSInteger count;
    BOOL shouldFocus;

    (void)list;
    [self _updateChannelHeader];

    if (_resultsTable != nil) {
        [_resultsTable reloadData];
        _tableReloadCount += 1;
        [_lastDrawnPlayingID release];
        _lastDrawnPlayingID = [_displayedPlayingID copy];
        if (restoreScroll) {
            if (_resultsScroll != nil) {
                [[_resultsScroll documentView] scrollPoint:origin];
            }
            if (selectedRow >= 0 && selectedRow < [_list numberOfRows]) {
                [_resultsTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)selectedRow]
                           byExtendingSelection:NO];
            }
        } else if (!isAppend && _resultsScroll != nil) {
            [[_resultsScroll documentView] scrollPoint:NSZeroPoint];
        }
    }

    count = [_list itemCount];
    if (count == 0) {
        if ([_list isShowingChannels]) {
            [self _setStatus:@"No channels found." isError:NO];
        } else {
            [self _setStatus:@"No videos found." isError:NO];
        }
    } else if ([_list isShowingChannels]) {
        [self _setStatus:[NSString stringWithFormat:@"%ld %@.",
            (long)count, (count == 1 ? @"channel" : @"channels")]
                 isError:NO];
    } else {
        [self _setStatus:[NSString stringWithFormat:@"%ld %@.",
            (long)count, (count == 1 ? @"video" : @"videos")]
                 isError:NO];
    }

    /* Give list keyboard focus after results arrive, only if search text did not change. */
    shouldFocus = _focusTableOnNextLoad && !isAppend && !_isFullScreen && count > 0;
    _focusTableOnNextLoad = NO;
    if (shouldFocus && _window != nil && _resultsTable != nil) {
        BOOL textUnchanged = YES;
        if (_searchField != nil && _submittedSearchText != nil) {
            textUnchanged = [[_searchField stringValue] isEqualToString:_submittedSearchText];
        }
        if (textUnchanged) {
            [_window makeFirstResponder:_resultsTable];
            if ([_resultsTable selectedRow] < 0) {
                [_resultsTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0]
                           byExtendingSelection:NO];
            }
        }
    }

    if (restoreScroll) {
        [_thumbs resetForNewList];
    }
    [self _requestThumbsForCurrentList];
}

- (void)_requestThumbsForCurrentList {
    NSArray *items;
    NSMutableArray *idList;
    NSUInteger i;
    NSUInteger count;

    if (_thumbs == nil) {
        return;
    }
    items = [_list items];
    count = [items count];
    if (count == 0) {
        return;
    }
    idList = [NSMutableArray arrayWithCapacity:count];
    for (i = 0; i < count; i++) {
        NSDictionary *it = [items objectAtIndex:i];
        NSString *iid = [it objectForKey:@"id"];
        if (iid != nil && [iid length] > 0) {
            [idList addObject:iid];
        }
    }
    [_thumbs requestThumbsForIDs:idList
                isChannelAvatars:[_list isShowingChannels]];
}

- (void)videoThumbCache:(G4VideoThumbCache *)cache
    didDecodeImageForID:(NSString *)itemID {
    NSInteger row;
    NSRect rowRect;
    NSRect visRect;

    (void)cache;
    if (_isFullScreen || _resultsTable == nil || itemID == nil) {
        return;
    }
    row = [_list rowForItemID:itemID];
    if (row == NSNotFound) {
        return;
    }
    rowRect = [_resultsTable rectOfRow:row];
    visRect = [_resultsTable visibleRect];
    if (NSIntersectsRect(rowRect, visRect)) {
        [self _redrawRowIndex:row];
    }
}

- (void)videoList:(VideoList *)list didFailWithMessage:(NSString *)message {
    (void)list;
    _focusTableOnNextLoad = NO;
    if ([_list hasMore] && _resultsTable != nil) {
        [self _redrawRowIndex:[_list itemCount]];
    }
    [self _setStatus:(message != nil ? message : @"Search failed.") isError:YES];
}

/* --- Table activation & playback --- */

- (void)tableDoubleClicked:(id)sender {
    NSInteger row;

    (void)sender;
    if (_resultsTable == nil) {
        return;
    }
    row = [_resultsTable clickedRow];
    if (row < 0) {
        row = [_resultsTable selectedRow];
    }
    [self activateRowAtIndex:row];
}

- (void)activateSelectedRow:(id)sender {
    NSInteger row;

    (void)sender;
    if (_resultsTable == nil) {
        return;
    }
    row = [_resultsTable selectedRow];
    if (row < 0) {
        return;
    }
    [self activateRowAtIndex:row];
}

- (void)activateRowAtIndex:(NSInteger)row {
    NSDictionary *item;
    NSNumber *playNum;

    if (row < 0 || row >= [_list numberOfRows]) {
        return;
    }
    if ([_list isShowMoreRow:row]) {
        [_list loadMore];
        return;
    }
    item = [_list itemAtRow:row];
    if (item == nil) {
        return;
    }
    if ([_list isShowingChannels]) {
        NSString *cid = [item objectForKey:@"id"];
        NSString *title = [item objectForKey:@"title"];
        NSPoint origin = (_resultsScroll != nil)
            ? [[_resultsScroll contentView] bounds].origin
            : NSZeroPoint;
        _focusTableOnNextLoad = YES;
        [_submittedSearchText release];
        _submittedSearchText = (_searchField != nil) ? [[_searchField stringValue] copy] : nil;
        [_list openChannelID:cid
                       title:title
                scrollOrigin:origin
                 selectedRow:row];
        [self _updateChannelHeader];
        return;
    }

    playNum = [item objectForKey:@"playable"];
    if (playNum != nil && ![playNum boolValue]) {
        [self _setStatus:@"This video is longer than 3 hours and cannot be played."
                 isError:YES];
        return;
    }

    [self _cancelPendingJump];
    if (![self hasUsableMPlayer]) {
        [self promptForMPlayerWithPendingVideo:item];
        return;
    }
    [_player playVideo:item];
}

- (void)playRowAtIndex:(NSInteger)row {
    [self activateRowAtIndex:row];
}

/* --- Transport, jump coalescing (0.6 s), and volume --- */

- (void)playPauseClicked:(id)sender {
    (void)sender;
    [self _cancelPendingJump];
    if ([_player state] == G4VideoStateStopped && ![self hasUsableMPlayer]) {
        NSDictionary *pending = [_player currentVideo];
        if (pending == nil && _resultsTable != nil) {
            NSInteger sel = [_resultsTable selectedRow];
            if (sel >= 0 && sel < [_list numberOfRows] && ![_list isShowMoreRow:sel]
                && ![_list isShowingChannels]) {
                pending = [_list itemAtRow:sel];
            }
        }
        [self promptForMPlayerWithPendingVideo:pending];
        return;
    }
    [_player togglePlayPause];
}

- (void)jumpBack10:(id)sender {
    (void)sender;
    [self _queueJumpBySeconds:-10.0];
}

- (void)jumpForward10:(id)sender {
    (void)sender;
    [self _queueJumpBySeconds:10.0];
}

- (void)_cancelPendingJump {
    if (_jumpTimer != nil) {
        [_jumpTimer invalidate];
        [_jumpTimer release];
        _jumpTimer = nil;
    }
    _pendingJumpDelta = 0.0;
}

- (void)_queueJumpBySeconds:(double)delta {
    double dur;
    double target;

    if ([_player currentVideo] == nil) {
        return;
    }
    dur = [_player duration];
    if (dur <= 0.0) {
        return;
    }
    if (_jumpTimer == nil) {
        _pendingJumpBase = [_player currentPosition];
        _pendingJumpDelta = 0.0;
    } else {
        [_jumpTimer invalidate];
        [_jumpTimer release];
        _jumpTimer = nil;
    }

    _pendingJumpDelta += delta;
    target = _pendingJumpBase + _pendingJumpDelta;
    if (target < 0.0) {
        target = 0.0;
        _pendingJumpDelta = target - _pendingJumpBase;
    } else if (target > dur) {
        target = dur;
        _pendingJumpDelta = target - _pendingJumpBase;
    }

    [self _updatePositionDisplay:target duration:dur force:NO];

    _jumpTimer = [[NSTimer timerWithTimeInterval:_jumpCoalesceInterval
                                          target:self
                                        selector:@selector(_jumpTimerFired:)
                                        userInfo:nil
                                         repeats:NO] retain];
    [self _addTimerToAllModes:_jumpTimer];
}

- (void)_jumpTimerFired:(NSTimer *)timer {
    double target;
    double dur;

    (void)timer;
    [_jumpTimer autorelease];
    _jumpTimer = nil;

    if ([_player currentVideo] == nil) {
        _pendingJumpDelta = 0.0;
        return;
    }
    dur = [_player duration];
    target = _pendingJumpBase + _pendingJumpDelta;
    _pendingJumpDelta = 0.0;
    if (target < 0.0) {
        target = 0.0;
    }
    if (dur > 0.0 && target > dur) {
        target = dur;
    }
    [_player seekToTime:target];
}

- (void)seekSliderChanged:(id)sender {
    double val;
    double dur;

    if (sender != _seekSlider && sender != _fsSeekSlider) {
        return;
    }
    [self _cancelPendingJump];
    val = [sender doubleValue];
    dur = [_player duration];
    if (sender == _seekSlider) {
        [self _setField:_elapsedField
                 string:G4VideoFormatSeconds(val)
                  cache:&_lastWinElapsed];
        [self _setField:_remainingField
                 string:G4VideoFormatRemaining(val, dur)
                  cache:&_lastWinRemaining];
    } else if (sender == _fsSeekSlider) {
        [self _setField:_fsElapsedField
                 string:G4VideoFormatSeconds(val)
                  cache:&_lastFSElapsed];
        [self _setField:_fsRemainingField
                 string:G4VideoFormatRemaining(val, dur)
                  cache:&_lastFSRemaining];
        [self _showFullScreenControls];
    }
}

- (void)seekSliderReleased:(id)sender {
    double val;

    if (sender != _seekSlider && sender != _fsSeekSlider) {
        return;
    }
    [self _cancelPendingJump];
    val = [sender doubleValue];
    [_player seekToTime:val];
}

- (void)volumeSliderChanged:(id)sender {
    float vol;

    if (sender != _volumeSlider && sender != _fsVolumeSlider) {
        return;
    }
    vol = (float)[sender doubleValue];
    [_player setVolume:vol];
    if (!_isFullScreen && _volumeSlider != nil && sender != _volumeSlider) {
        [_volumeSlider setDoubleValue:(double)[_player volume]];
    }
    if (_isFullScreen && _fsVolumeSlider != nil && sender != _fsVolumeSlider) {
        [_fsVolumeSlider setDoubleValue:(double)[_player volume]];
    }
    if (sender == _fsVolumeSlider) {
        [self _showFullScreenControls];
    }
}

- (void)volumeUp:(id)sender {
    float nextVol;

    (void)sender;
    nextVol = [_player volume] + 2.5f;
    [_player setVolume:nextVol];
    if (_isFullScreen) {
        if (_fsVolumeSlider != nil) {
            [_fsVolumeSlider setDoubleValue:(double)[_player volume]];
        }
    } else if (_volumeSlider != nil) {
        [_volumeSlider setDoubleValue:(double)[_player volume]];
    }
}

- (void)volumeDown:(id)sender {
    float nextVol;

    (void)sender;
    nextVol = [_player volume] - 2.5f;
    [_player setVolume:nextVol];
    if (_isFullScreen) {
        if (_fsVolumeSlider != nil) {
            [_fsVolumeSlider setDoubleValue:(double)[_player volume]];
        }
    } else if (_volumeSlider != nil) {
        [_volumeSlider setDoubleValue:(double)[_player volume]];
    }
}

/* --- Keyboard handling --- */

- (BOOL)handleKeyEvent:(NSEvent *)event {
    NSString *chars;
    unichar ch;
    NSUInteger flags;
    NSUInteger mods;
    NSWindow *kw;
    id fr;
    BOOL isTyping;

    if (event == nil || [event type] != NSKeyDown) {
        return NO;
    }
    chars = [event charactersIgnoringModifiers];
    if (chars == nil || [chars length] == 0) {
        return NO;
    }
    ch = [chars characterAtIndex:0];
    flags = [event modifierFlags];
    mods = flags & (NSCommandKeyMask
                    | NSControlKeyMask
                    | NSAlternateKeyMask
                    | NSShiftKeyMask);

    kw = [NSApp keyWindow];
    if (kw == nil) {
        kw = _isFullScreen ? (NSWindow *)_fullScreenWindow : _window;
    }
    fr = (kw != nil) ? [kw firstResponder] : nil;
    isTyping = (!_isFullScreen && fr != nil && [fr isKindOfClass:[NSText class]]);

    /* Cmd-Return toggles full screen everywhere. */
    if (mods == NSCommandKeyMask
        && (ch == '\r' || ch == '\n' || ch == 0x03)) {
        [self toggleFullScreen:nil];
        return YES;
    }

    /* Cmd-[ goes Back everywhere. */
    if (mods == NSCommandKeyMask && ch == '[') {
        [self goBack:nil];
        return YES;
    }

    /* Cmd-F focuses search field everywhere. */
    if (mods == NSCommandKeyMask && (ch == 'f' || ch == 'F')) {
        [self focusSearch:nil];
        return YES;
    }

    /* Cmd-Up / Cmd-Down adjust volume everywhere. */
    if (mods == NSCommandKeyMask && ch == NSUpArrowFunctionKey) {
        [self volumeUp:nil];
        return YES;
    }
    if (mods == NSCommandKeyMask && ch == NSDownArrowFunctionKey) {
        [self volumeDown:nil];
        return YES;
    }

    /* Esc leaves full screen. */
    if (mods == 0 && ch == 0x1b && _isFullScreen) {
        [self exitFullScreen];
        return YES;
    }

    /* While typing in the search field, Space, F, arrows, and Return go to text. */
    if (isTyping) {
        return NO;
    }

    /* Space toggles play / pause. */
    if (mods == 0 && ch == ' ') {
        [self handleSpaceKey];
        return YES;
    }

    /* Left / Right arrows jump 10 s back / forward. */
    if (mods == 0 && ch == NSLeftArrowFunctionKey) {
        [self jumpBack10:nil];
        return YES;
    }
    if (mods == 0 && ch == NSRightArrowFunctionKey) {
        [self jumpForward10:nil];
        return YES;
    }

    /* Up / Down arrows adjust volume in full screen (in window, table uses them). */
    if (mods == 0 && _isFullScreen && ch == NSUpArrowFunctionKey) {
        [self volumeUp:nil];
        return YES;
    }
    if (mods == 0 && _isFullScreen && ch == NSDownArrowFunctionKey) {
        [self volumeDown:nil];
        return YES;
    }

    /* F toggles full screen. */
    if ((mods == 0 || mods == NSShiftKeyMask) && (ch == 'f' || ch == 'F')) {
        [self toggleFullScreen:nil];
        return YES;
    }

    /* Return activates the selected list row (play video, open channel, Show More). */
    if (mods == 0 && !_isFullScreen && (ch == '\r' || ch == '\n' || ch == 0x03)) {
        if (_resultsTable != nil && [_resultsTable selectedRow] >= 0) {
            [self activateSelectedRow:nil];
            return YES;
        }
    }

    return NO;
}

- (void)handleSpaceKey {
    [self _cancelPendingJump];
    [_player togglePlayPause];
}

- (void)focusSearch:(id)sender {
    (void)sender;
    if (_isFullScreen) {
        [self exitFullScreen];
    }
    if (_window != nil) {
        [_window makeKeyAndOrderFront:nil];
        if (_searchField != nil) {
            [_window makeFirstResponder:_searchField];
            [_searchField selectText:nil];
        }
    }
}

/* --- Control & display updates (hidden window is never updated!) --- */

- (void)_updateControlsForState {
    G4VideoState st;
    BOOL hasVideo;
    double dur;
    BOOL canPlayPause;
    BOOL canSeek;
    BOOL pauseIcon;

    st = [_player state];
    hasVideo = ([_player currentVideo] != nil);
    dur = [_player duration];
    canPlayPause = (hasVideo && st != G4VideoStatePreparing);
    canSeek = (hasVideo && dur > 0.0);
    pauseIcon = (st == G4VideoStatePlaying || st == G4VideoStateBuffering);

    if (!_isFullScreen) {
        if (_playPauseButton != nil) {
            [_playPauseButton setEnabled:canPlayPause];
            [_playPauseButton setShowingPause:pauseIcon];
        }
        if (_back10Button != nil) {
            [_back10Button setEnabled:canSeek];
        }
        if (_fwd10Button != nil) {
            [_fwd10Button setEnabled:canSeek];
        }
        if (_seekSlider != nil) {
            [_seekSlider setEnabled:canSeek];
            if (canSeek) {
                NSInteger maxSec = (NSInteger)floor(dur + 0.5);
                if (maxSec != _lastWinSliderMaxSec) {
                    [_seekSlider setMaxValue:dur];
                    _lastWinSliderMaxSec = maxSec;
                }
            }
        }
        [self _updateNowPlayingText];
        [self _updateVideoDetails];
    } else {
        if (_fsPlayPauseButton != nil) {
            [_fsPlayPauseButton setEnabled:canPlayPause];
            [_fsPlayPauseButton setShowingPause:pauseIcon];
        }
        if (_fsBack10Button != nil) {
            [_fsBack10Button setEnabled:canSeek];
        }
        if (_fsFwd10Button != nil) {
            [_fsFwd10Button setEnabled:canSeek];
        }
        if (_fsSeekSlider != nil) {
            [_fsSeekSlider setEnabled:canSeek];
            if (canSeek) {
                NSInteger maxSec = (NSInteger)floor(dur + 0.5);
                if (maxSec != _lastFSSliderMaxSec) {
                    [_fsSeekSlider setMaxValue:dur];
                    _lastFSSliderMaxSec = maxSec;
                }
            }
        }
    }

    if (st == G4VideoStatePlaying) {
        [self _startPerfTimerIfNeeded];
    } else {
        [self _stopPerfTimer];
    }
}

- (void)_updateNowPlayingText {
    NSDictionary *cur;
    NSString *title;
    NSString *channel;
    NSString *stateWord;
    NSString *sub;
    G4VideoState st;
    NSString *ellipsis;

    cur = [_player currentVideo];
    st = [_player state];
    ellipsis = [NSString stringWithUTF8String:"\xE2\x80\xA6"];

    if (cur == nil) {
        [self _setField:_nowTitleField string:@"G4 Video" cache:&_lastNowTitle];
        [self _setField:_nowSubField string:@"Stopped" cache:&_lastNowSub];
        return;
    }

    title = [cur objectForKey:@"title"];
    if (title == nil || [title length] == 0) {
        title = @"G4 Video";
    }
    [self _setField:_nowTitleField string:title cache:&_lastNowTitle];

    if (st == G4VideoStatePreparing) {
        stateWord = [NSString stringWithFormat:@"Preparing%@", ellipsis];
    } else if (st == G4VideoStateBuffering) {
        stateWord = [NSString stringWithFormat:@"Loading more%@", ellipsis];
    } else if (st == G4VideoStatePlaying) {
        stateWord = @"Playing";
    } else if (st == G4VideoStatePaused) {
        stateWord = @"Paused";
    } else {
        stateWord = @"Stopped";
    }

    channel = [cur objectForKey:@"channel"];
    if (channel != nil && [channel length] > 0) {
        sub = [NSString stringWithFormat:@"%@ - %@", channel, stateWord];
    } else {
        sub = stateWord;
    }
    [self _setField:_nowSubField string:sub cache:&_lastNowSub];
}

- (void)_updateVideoDetails {
    NSDictionary *cur;
    NSString *title;
    NSString *channel;
    NSString *cid;
    NSNumber *viewsNum;
    NSString *age;
    NSMutableArray *parts;
    NSString *meta;

    cur = [_player currentVideo];
    if (cur == nil) {
        [self _setField:_detailTitleField string:@"" cache:&_lastDetailTitle];
        [self _setField:_detailMetaField string:@"" cache:&_lastDetailMeta];
        if (_showChannelButton != nil) {
            [_showChannelButton setEnabled:NO];
        }
        return;
    }

    title = [cur objectForKey:@"title"];
    if (title == nil) {
        title = @"";
    }
    [self _setField:_detailTitleField string:title cache:&_lastDetailTitle];

    parts = [NSMutableArray array];
    channel = [cur objectForKey:@"channel"];
    if (channel != nil && [channel length] > 0) {
        [parts addObject:channel];
    }
    viewsNum = [cur objectForKey:@"views"];
    if (viewsNum != nil && [viewsNum respondsToSelector:@selector(doubleValue)]) {
        double v = [viewsNum doubleValue];
        if (v >= 0.0) {
            [parts addObject:G4VideoFormatCount(v, @"view", @"views")];
        }
    }
    age = [cur objectForKey:@"age"];
    if (age != nil && [age isKindOfClass:[NSString class]] && [age length] > 0) {
        [parts addObject:age];
    }
    meta = [parts componentsJoinedByString:@" - "];
    [self _setField:_detailMetaField string:meta cache:&_lastDetailMeta];

    cid = [cur objectForKey:@"channel_id"];
    if (_showChannelButton != nil) {
        [_showChannelButton setEnabled:(cid != nil && [cid length] > 0)];
    }
}

- (void)_updatePositionDisplay:(double)position duration:(double)duration force:(BOOL)force {
    NSInteger posSec;
    NSInteger durSec;
    NSString *elStr;
    NSString *remStr;

    posSec = (NSInteger)floor((position > 0.0 ? position : 0.0) + 0.5);
    durSec = (NSInteger)floor((duration > 0.0 ? duration : 0.0) + 0.5);
    elStr = G4VideoFormatSeconds((double)posSec);
    remStr = G4VideoFormatRemaining((double)posSec, (double)durSec);

    if (!_isFullScreen) {
        if (_seekSlider != nil && ![_seekSlider isTracking]) {
            if (force || durSec != _lastWinSliderMaxSec) {
                if (duration > 0.0) {
                    [_seekSlider setMaxValue:duration];
                }
                _lastWinSliderMaxSec = durSec;
            }
            if (force || posSec != _lastWinSliderSec) {
                [_seekSlider setDoubleValue:(duration > 0.0 ? (double)posSec : 0.0)];
                _lastWinSliderSec = posSec;
            }
            [self _setField:_elapsedField string:elStr cache:&_lastWinElapsed];
            [self _setField:_remainingField string:remStr cache:&_lastWinRemaining];
        }
    } else if (!_fsControlsHidden || force) {
        if (_fsSeekSlider != nil && ![_fsSeekSlider isTracking]) {
            if (force || durSec != _lastFSSliderMaxSec) {
                if (duration > 0.0) {
                    [_fsSeekSlider setMaxValue:duration];
                }
                _lastFSSliderMaxSec = durSec;
            }
            if (force || posSec != _lastFSSliderSec) {
                [_fsSeekSlider setDoubleValue:(duration > 0.0 ? (double)posSec : 0.0)];
                _lastFSSliderSec = posSec;
            }
            [self _setField:_fsElapsedField string:elStr cache:&_lastFSElapsed];
            [self _setField:_fsRemainingField string:remStr cache:&_lastFSRemaining];
        }
    }
}

- (void)_redrawRowIndex:(NSInteger)row {
    NSRect r;

    if (_resultsTable == nil || row < 0 || row >= [_list numberOfRows]) {
        return;
    }
    r = [_resultsTable rectOfRow:row];
    if (NSWidth(r) > 0.0 && NSHeight(r) > 0.0) {
        [_resultsTable setNeedsDisplayInRect:r];
        _rowRedrawCount += 1;
    }
}

- (void)_redrawPlayingRowsIfNeeded {
    NSString *newID;
    G4VideoState st;
    NSString *activeID;
    BOOL drawnSame;

    st = [_player state];
    newID = [_player currentVideoID];
    activeID = (st != G4VideoStateStopped && newID != nil) ? newID : nil;

    if (!((_displayedPlayingID == nil && activeID == nil)
          || (_displayedPlayingID != nil && activeID != nil
              && [_displayedPlayingID isEqualToString:activeID]))) {
        [_displayedPlayingID release];
        _displayedPlayingID = [activeID copy];
    }

    if (_isFullScreen) {
        return;
    }

    drawnSame = ((_lastDrawnPlayingID == nil && _displayedPlayingID == nil)
                 || (_lastDrawnPlayingID != nil && _displayedPlayingID != nil
                     && [_lastDrawnPlayingID isEqualToString:_displayedPlayingID]));
    if (drawnSame) {
        return;
    }

    if (_lastDrawnPlayingID != nil) {
        NSInteger oldRow = [_list rowForVideoID:_lastDrawnPlayingID];
        if (oldRow != NSNotFound) {
            [self _redrawRowIndex:oldRow];
        }
    }
    if (_displayedPlayingID != nil) {
        NSInteger newRow = [_list rowForVideoID:_displayedPlayingID];
        if (newRow != NSNotFound) {
            [self _redrawRowIndex:newRow];
        }
    }

    [_lastDrawnPlayingID release];
    _lastDrawnPlayingID = [_displayedPlayingID copy];
}

/* --- Full screen (picture minus 56 pt top/bottom; controls in bottom 56 pt strip) --- */

- (void)_buildFullScreenControlsInView:(NSView *)fsContent {
    NSRect fb;
    CGFloat w;
    CGFloat barY;
    CGFloat sliderX;
    CGFloat sliderW;

    fb = [fsContent bounds];
    w = NSWidth(fb);
    barY = 12.0;

    _fsControlBar = [[[G4FullScreenBarView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, w, kG4VideoFullScreenBarHeight)] autorelease];
    [_fsControlBar setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    [fsContent addSubview:_fsControlBar];

    _fsBack10Button = [[[G4VideoSymbolButton alloc] initWithFrame:
        NSMakeRect(16.0, barY, 34.0, 32.0)] autorelease];
    [_fsBack10Button setSymbol:G4VideoSymbolBack10];
    [_fsBack10Button setDarkStyle:YES];
    [_fsBack10Button setTarget:self];
    [_fsBack10Button setAction:@selector(jumpBack10:)];
    [_fsBack10Button setToolTip:@"Back 10 Seconds (Left Arrow)"];
    [_fsControlBar addSubview:_fsBack10Button];

    _fsPlayPauseButton = [[[G4VideoSymbolButton alloc] initWithFrame:
        NSMakeRect(56.0, barY, 38.0, 32.0)] autorelease];
    [_fsPlayPauseButton setSymbol:G4VideoSymbolPlay];
    [_fsPlayPauseButton setDarkStyle:YES];
    [_fsPlayPauseButton setTarget:self];
    [_fsPlayPauseButton setAction:@selector(playPauseClicked:)];
    [_fsPlayPauseButton setToolTip:@"Play / Pause (Space)"];
    [_fsControlBar addSubview:_fsPlayPauseButton];

    _fsFwd10Button = [[[G4VideoSymbolButton alloc] initWithFrame:
        NSMakeRect(100.0, barY, 34.0, 32.0)] autorelease];
    [_fsFwd10Button setSymbol:G4VideoSymbolFwd10];
    [_fsFwd10Button setDarkStyle:YES];
    [_fsFwd10Button setTarget:self];
    [_fsFwd10Button setAction:@selector(jumpForward10:)];
    [_fsFwd10Button setToolTip:@"Forward 10 Seconds (Right Arrow)"];
    [_fsControlBar addSubview:_fsFwd10Button];

    _fsElapsedField = [self _makeLabelWithFrame:
        NSMakeRect(144.0, 20.0, 52.0, 16.0)
                                           font:[NSFont systemFontOfSize:11.0]
                                          align:NSRightTextAlignment];
    [_fsElapsedField setTextColor:[NSColor colorWithCalibratedWhite:0.90 alpha:1.0]];
    [_fsControlBar addSubview:_fsElapsedField];

    _fsExitButton = [[[G4VideoSymbolButton alloc] initWithFrame:
        NSMakeRect(w - 50.0, barY, 34.0, 32.0)] autorelease];
    [_fsExitButton setSymbol:G4VideoSymbolExitFullScreen];
    [_fsExitButton setDarkStyle:YES];
    [_fsExitButton setAutoresizingMask:NSViewMinXMargin];
    [_fsExitButton setTarget:self];
    [_fsExitButton setAction:@selector(toggleFullScreen:)];
    [_fsExitButton setToolTip:@"Exit Full Screen (Esc)"];
    [_fsControlBar addSubview:_fsExitButton];

    _fsVolumeSlider = [[[G4VideoSeekSlider alloc] initWithFrame:
        NSMakeRect(w - 156.0, 19.0, 94.0, 18.0)] autorelease];
    [_fsVolumeSlider setAutoresizingMask:NSViewMinXMargin];
    [_fsVolumeSlider setMinValue:0.0];
    [_fsVolumeSlider setMaxValue:25.0];
    [_fsVolumeSlider setDoubleValue:(double)[_player volume]];
    [_fsVolumeSlider setContinuous:YES];
    [_fsVolumeSlider setRefusesFirstResponder:YES];
    if ([[_fsVolumeSlider cell] respondsToSelector:@selector(setControlSize:)]) {
        [[_fsVolumeSlider cell] setControlSize:NSSmallControlSize];
    }
    [_fsVolumeSlider setTarget:self];
    [_fsVolumeSlider setAction:@selector(volumeSliderChanged:)];
    [_fsVolumeSlider setToolTip:@"Volume (Up / Down)"];
    [_fsControlBar addSubview:_fsVolumeSlider];

    _fsRemainingField = [self _makeLabelWithFrame:
        NSMakeRect(w - 216.0, 20.0, 52.0, 16.0)
                                             font:[NSFont systemFontOfSize:11.0]
                                            align:NSLeftTextAlignment];
    [_fsRemainingField setAutoresizingMask:NSViewMinXMargin];
    [_fsRemainingField setTextColor:[NSColor colorWithCalibratedWhite:0.90 alpha:1.0]];
    [_fsControlBar addSubview:_fsRemainingField];

    sliderX = 202.0;
    sliderW = (w - 222.0) - sliderX;
    if (sliderW < 100.0) {
        sliderW = 100.0;
    }
    _fsSeekSlider = [[[G4VideoSeekSlider alloc] initWithFrame:
        NSMakeRect(sliderX, 19.0, sliderW, 18.0)] autorelease];
    [_fsSeekSlider setAutoresizingMask:NSViewWidthSizable];
    [_fsSeekSlider setMinValue:0.0];
    [_fsSeekSlider setMaxValue:1.0];
    [_fsSeekSlider setDoubleValue:0.0];
    [_fsSeekSlider setContinuous:YES];
    [_fsSeekSlider setRefusesFirstResponder:YES];
    if ([[_fsSeekSlider cell] respondsToSelector:@selector(setControlSize:)]) {
        [[_fsSeekSlider cell] setControlSize:NSSmallControlSize];
    }
    [_fsSeekSlider setTarget:self];
    [_fsSeekSlider setAction:@selector(seekSliderChanged:)];
    [_fsSeekSlider setReleaseTarget:self action:@selector(seekSliderReleased:)];
    [_fsControlBar addSubview:_fsSeekSlider];

    [_lastFSElapsed release];
    _lastFSElapsed = nil;
    [_lastFSRemaining release];
    _lastFSRemaining = nil;
    _lastFSSliderSec = -1;
    _lastFSSliderMaxSec = -1;
}

- (void)_cancelFullScreenHideTimer {
    if (_fsHideTimer != nil) {
        [_fsHideTimer invalidate];
        [_fsHideTimer release];
        _fsHideTimer = nil;
    }
}

- (void)_setCursorHidden:(BOOL)hidden {
    if (_cursorHidden == hidden) {
        return;
    }
    _cursorHidden = hidden;
#ifndef G4_TESTING
    if (hidden) {
        [NSCursor hide];
    } else {
        [NSCursor unhide];
    }
#endif
}

- (void)_showFullScreenControls {
    if (!_isFullScreen) {
        return;
    }
    [self _cancelFullScreenHideTimer];
    [self _setCursorHidden:NO];
    if (_fsControlsHidden && _fsControlBar != nil) {
        _fsControlsHidden = NO;
        [_fsControlBar setHidden:NO];
        [self _updateControlsForState];
        [self _updatePositionDisplay:[_player currentPosition]
                            duration:[_player duration]
                               force:YES];
    }
    _fsHideTimer = [[NSTimer timerWithTimeInterval:_fsHideDelay
                                            target:self
                                          selector:@selector(_hideFullScreenControlsTimerFired:)
                                          userInfo:nil
                                           repeats:NO] retain];
    [self _addTimerToAllModes:_fsHideTimer];
}

- (BOOL)_isPointerOverFullScreenControls {
    NSPoint screenPt;
    NSPoint winPt;
    NSPoint barPt;

    if (_testPointerOverFSControls >= 0) {
        return (_testPointerOverFSControls != 0);
    }
    if (_fullScreenWindow == nil || _fsControlBar == nil || [_fsControlBar isHidden]) {
        return NO;
    }
    screenPt = [NSEvent mouseLocation];
    winPt = [_fullScreenWindow convertScreenToBase:screenPt];
    barPt = [_fsControlBar convertPoint:winPt fromView:nil];
    return NSPointInRect(barPt, [_fsControlBar bounds]);
}

- (void)_hideFullScreenControlsTimerFired:(NSTimer *)timer {
    (void)timer;
    [_fsHideTimer autorelease];
    _fsHideTimer = nil;
    if (!_isFullScreen) {
        return;
    }
    if ((_fsSeekSlider != nil && [_fsSeekSlider isTracking])
        || (_fsVolumeSlider != nil && [_fsVolumeSlider isTracking])
        || [self _isPointerOverFullScreenControls]) {
        [self _showFullScreenControls];
        return;
    }
    if (_fsControlBar != nil) {
        [_fsControlBar setHidden:YES];
    }
    _fsControlsHidden = YES;
    [self _setCursorHidden:YES];
}

- (void)fullScreenWindowDidDetectMouseActivity:(NSWindow *)window {
    (void)window;
    [self _showFullScreenControls];
}

- (void)enterFullScreen {
    NSScreen *scr;
    NSRect sf;
    NSView *fsContent;
    NSRect picFrame;

    if (_isFullScreen || _pictureView == nil) {
        return;
    }

    scr = (_window != nil) ? [_window screen] : nil;
    if (scr == nil) {
        scr = [NSScreen mainScreen];
    }
    sf = (scr != nil) ? [scr frame] : NSMakeRect(0.0, 0.0, 1024.0, 768.0);

    _stageFrame = [_pictureView frame];
    [_pictureView endSequence];

    _fullScreenWindow = [[G4FullScreenWindow alloc]
        initWithContentRect:sf
                  styleMask:NSBorderlessWindowMask
                    backing:NSBackingStoreBuffered
                      defer:NO];
    [_fullScreenWindow setBackgroundColor:[NSColor blackColor]];
    [_fullScreenWindow setOpaque:YES];
    [_fullScreenWindow setLevel:(NSMainMenuWindowLevel + 1)];
    [_fullScreenWindow setAcceptsMouseMovedEvents:YES];
    [_fullScreenWindow setDelegate:(id)self];
    [_fullScreenWindow setReleasedWhenClosed:NO];

    fsContent = [_fullScreenWindow contentView];
    /* Picture area is always screen minus 56 pt at top and bottom (never covered). */
    picFrame = NSMakeRect(0.0,
                          kG4VideoFullScreenBarHeight,
                          NSWidth(sf),
                          NSHeight(sf) - (2.0 * kG4VideoFullScreenBarHeight));
    if (NSHeight(picFrame) < 120.0) {
        picFrame = [fsContent bounds];
    }

    [_pictureView retain];
    [_pictureView removeFromSuperview];
    [_pictureView setEnlargeToFit:YES];
    [_pictureView setFrame:picFrame];
    [_pictureView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [fsContent addSubview:_pictureView];
    [_pictureView release];

    [self _buildFullScreenControlsInView:fsContent];
    _isFullScreen = YES;
    _fsControlsHidden = NO;
    [_thumbs setPaused:YES];

    [self _updateControlsForState];
    [self _updatePositionDisplay:[_player currentPosition]
                        duration:[_player duration]
                           force:YES];
    [self _showFullScreenControls];

#ifndef G4_TESTING
    SetSystemUIMode(kUIModeAllHidden, 0);
#endif
    [_fullScreenWindow makeKeyAndOrderFront:nil];
    [_pictureView showFrame];
    G4LogWrite(@"fullscreen enter");
}

- (void)exitFullScreen {
    NSRect rpBounds;

    if (!_isFullScreen) {
        return;
    }
    [self _cancelFullScreenHideTimer];
    [self _setCursorHidden:NO];
    _isFullScreen = NO;
    _fsControlsHidden = NO;
    [_thumbs setPaused:NO];

    if (_pictureView != nil && _rightPane != nil) {
        rpBounds = [_rightPane bounds];
        _stageFrame = NSMakeRect(0.0,
                                 kG4VideoDetailsHeight + kG4VideoPictureGap,
                                 NSWidth(rpBounds),
                                 NSHeight(rpBounds) - kG4VideoDetailsHeight - kG4VideoPictureGap);
        [_pictureView endSequence];
        [_pictureView retain];
        [_pictureView removeFromSuperview];
        [_pictureView setEnlargeToFit:YES];
        [_pictureView setFrame:_stageFrame];
        [_pictureView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
        [_rightPane addSubview:_pictureView];
        [_pictureView release];
    }

    /* Detach targets and autorelease _fullScreenWindow so clicking
     * _fsExitButton never deallocates the button/window mid-action. */
    [_fsBack10Button setTarget:nil];
    [_fsPlayPauseButton setTarget:nil];
    [_fsFwd10Button setTarget:nil];
    [_fsSeekSlider setTarget:nil];
    [_fsSeekSlider setReleaseTarget:nil action:NULL];
    [_fsVolumeSlider setTarget:nil];
    [_fsVolumeSlider setReleaseTarget:nil action:NULL];
    [_fsExitButton setTarget:nil];

    _fsControlBar = nil;
    _fsBack10Button = nil;
    _fsPlayPauseButton = nil;
    _fsFwd10Button = nil;
    _fsElapsedField = nil;
    _fsSeekSlider = nil;
    _fsRemainingField = nil;
    _fsVolumeSlider = nil;
    _fsExitButton = nil;

    if (_fullScreenWindow != nil) {
        [_fullScreenWindow setDelegate:nil];
        [_fullScreenWindow orderOut:nil];
        [_fullScreenWindow autorelease];
        _fullScreenWindow = nil;
    }
#ifndef G4_TESTING
    SetSystemUIMode(kUIModeNormal, 0);
#endif
    if (_window != nil) {
        if (_volumeSlider != nil) {
            [_volumeSlider setDoubleValue:(double)[_player volume]];
        }
        [self _updateControlsForState];
        [self _redrawPlayingRowsIfNeeded];
        [self _updatePositionDisplay:[_player currentPosition]
                            duration:[_player duration]
                               force:YES];
        [_window makeKeyAndOrderFront:nil];
    }
    if (_pictureView != nil) {
        [_pictureView showFrame];
    }
    G4LogWrite(@"fullscreen exit");
}

- (void)toggleFullScreen:(id)sender {
    (void)sender;
    if (_isFullScreen) {
        [self exitFullScreen];
    } else {
        [self enterFullScreen];
    }
}

/* --- 30-second performance logging (idle %, frames, mean draw ms, pic size) --- */

- (void)_sampleCpuInfo:(host_cpu_load_info_data_t *)outInfo {
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, (host_info_t)outInfo, &count);
}

- (void)_startPerfTimerIfNeeded {
    if (_perfTimer != nil) {
        return;
    }
    [self _sampleCpuInfo:&_lastCpuInfo];
    _hasCpuBaseline = YES;
    if (_pictureView != nil) {
        NSInteger dummyFrames = 0;
        double dummyMs = 0.0;
        [_pictureView takeDrawStatsFrames:&dummyFrames meanMs:&dummyMs];
    }
    _perfTimer = [[NSTimer timerWithTimeInterval:_perfLogInterval
                                          target:self
                                        selector:@selector(_perfTimerFired:)
                                        userInfo:nil
                                         repeats:YES] retain];
    [self _addTimerToAllModes:_perfTimer];
}

- (void)_stopPerfTimer {
    if (_perfTimer != nil) {
        [_perfTimer invalidate];
        [_perfTimer release];
        _perfTimer = nil;
    }
    _hasCpuBaseline = NO;
}

- (void)_perfTimerFired:(NSTimer *)timer {
    host_cpu_load_info_data_t cur;
    unsigned long allTicks = 0;
    unsigned long idleTicks = 0;
    double idlePct = 0.0;
    NSInteger frames = 0;
    double meanMs = 0.0;
    NSRect picRect = NSZeroRect;
    int i;

    (void)timer;
    if ([_player state] != G4VideoStatePlaying) {
        [self _stopPerfTimer];
        return;
    }

    [self _sampleCpuInfo:&cur];
    if (_hasCpuBaseline) {
        for (i = 0; i < CPU_STATE_MAX; i++) {
            allTicks += (unsigned long)(cur.cpu_ticks[i] - _lastCpuInfo.cpu_ticks[i]);
        }
        idleTicks = (unsigned long)(cur.cpu_ticks[CPU_STATE_IDLE]
                                    - _lastCpuInfo.cpu_ticks[CPU_STATE_IDLE]);
        if (allTicks > 0) {
            idlePct = (100.0 * (double)idleTicks) / (double)allTicks;
        }
    }
    _lastCpuInfo = cur;
    _hasCpuBaseline = YES;

    if (_pictureView != nil) {
        [_pictureView takeDrawStatsFrames:&frames meanMs:&meanMs];
        picRect = [_pictureView fittedPictureRect];
    }

    G4LogWrite(@"perf idle=%.0f%% frames=%ld draw_ms=%.1f pic=%.0fx%.0f fs=%d",
        idlePct,
        (long)frames,
        meanMs,
        (double)NSWidth(picRect),
        (double)NSHeight(picRect),
        (int)_isFullScreen);
}

- (void)_addTimerToAllModes:(NSTimer *)timer {
    NSRunLoop *rl = [NSRunLoop currentRunLoop];
    [rl addTimer:timer forMode:NSDefaultRunLoopMode];
    [rl addTimer:timer forMode:NSEventTrackingRunLoopMode];
    [rl addTimer:timer forMode:NSModalPanelRunLoopMode];
}

/* --- G4VideoPlayerDelegate --- */

- (void)videoPlayerDidChangeState:(G4VideoPlayer *)player {
    (void)player;
    [self _updateControlsForState];
    [self _redrawPlayingRowsIfNeeded];
}

- (void)videoPlayer:(G4VideoPlayer *)player
  didUpdatePosition:(double)position
           duration:(double)duration {
    (void)player;
    if (_jumpTimer != nil) {
        return;
    }
    [self _updatePositionDisplay:position duration:duration force:NO];
}

- (void)videoPlayer:(G4VideoPlayer *)player
     didShowMessage:(NSString *)message
            isError:(BOOL)isError {
    (void)player;
    [self _setStatus:message isError:isError];
}

/* --- NSTableDataSource --- */

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    return [_list numberOfRows];
}

- (NSDictionary *)_cellObjectForRow:(NSInteger)row {
    NSDictionary *item;
    NSMutableDictionary *d;

    if ([_list isShowMoreRow:row]) {
        NSString *ellipsis = [NSString stringWithUTF8String:"\xE2\x80\xA6"];
        NSString *lbl = [_list isLoadingMore]
            ? [NSString stringWithFormat:@"Loading%@", ellipsis]
            : @"Show More";
        return [NSDictionary dictionaryWithObjectsAndKeys:
            @"more", @"kind",
            lbl, @"title",
            nil];
    }

    item = [_list itemAtRow:row];
    if (item == nil) {
        return nil;
    }

    d = [NSMutableDictionary dictionary];
    if ([_list isShowingChannels]) {
        NSString *cid = [item objectForKey:@"id"];
        NSString *title = [item objectForKey:@"title"];
        NSNumber *subs = [item objectForKey:@"subscribers"];
        NSString *subText = @"Channel";
        NSImage *thumb = [_thumbs cachedImageForID:cid];

        if (subs != nil && [subs respondsToSelector:@selector(doubleValue)]) {
            double v = [subs doubleValue];
            if (v >= 0.0) {
                subText = G4VideoFormatCount(v, @"subscriber", @"subscribers");
            }
        }
        [d setObject:@"channel" forKey:@"kind"];
        [d setObject:(title != nil ? title : @"") forKey:@"title"];
        [d setObject:subText forKey:@"subtitle"];
        [d setObject:[NSNumber numberWithBool:YES] forKey:@"playable"];
        if (thumb != nil) {
            [d setObject:thumb forKey:@"thumbnail"];
        }
        return d;
    }

    {
        NSString *vid = [item objectForKey:@"id"];
        NSString *title = [item objectForKey:@"title"];
        NSNumber *playNum = [item objectForKey:@"playable"];
        BOOL playable = (playNum == nil) ? YES : [playNum boolValue];
        BOOL isPlaying = (_displayedPlayingID != nil && vid != nil
                          && [_displayedPlayingID isEqualToString:vid]);
        NSNumber *durNum = [item objectForKey:@"duration"];
        NSString *durText = @"";
        NSMutableArray *parts = [NSMutableArray array];
        NSNumber *viewsNum = [item objectForKey:@"views"];
        NSImage *thumb = [_thumbs cachedImageForID:vid];

        if (durNum != nil && [durNum respondsToSelector:@selector(doubleValue)]) {
            double dv = [durNum doubleValue];
            if (dv > 0.0) {
                durText = G4VideoFormatSeconds(dv);
            }
        }

        if ([_list isInChannel]) {
            NSString *age = [item objectForKey:@"age"];
            if (viewsNum != nil && [viewsNum respondsToSelector:@selector(doubleValue)]) {
                double vv = [viewsNum doubleValue];
                if (vv >= 0.0) {
                    [parts addObject:G4VideoFormatCount(vv, @"view", @"views")];
                }
            }
            if (age != nil && [age isKindOfClass:[NSString class]] && [age length] > 0) {
                [parts addObject:age];
            }
        } else {
            NSString *ch = [item objectForKey:@"channel"];
            if (ch != nil && [ch length] > 0) {
                [parts addObject:ch];
            }
            if (viewsNum != nil && [viewsNum respondsToSelector:@selector(doubleValue)]) {
                double vv = [viewsNum doubleValue];
                if (vv >= 0.0) {
                    [parts addObject:G4VideoFormatCount(vv, @"view", @"views")];
                }
            }
        }

        [d setObject:@"video" forKey:@"kind"];
        [d setObject:(title != nil ? title : @"") forKey:@"title"];
        [d setObject:[parts componentsJoinedByString:@" - "] forKey:@"subtitle"];
        [d setObject:durText forKey:@"durationText"];
        [d setObject:[NSNumber numberWithBool:playable] forKey:@"playable"];
        [d setObject:[NSNumber numberWithBool:isPlaying] forKey:@"isPlaying"];
        if (thumb != nil) {
            [d setObject:thumb forKey:@"thumbnail"];
        }
    }
    return d;
}

- (id)tableView:(NSTableView *)tableView
    objectValueForTableColumn:(NSTableColumn *)tableColumn
            row:(NSInteger)row {
    (void)tableView;
    (void)tableColumn;
    return [self _cellObjectForRow:row];
}

/* --- Distributed IPC (G4 Chat video_search) --- */

- (void)_postReadyState:(BOOL)ready {
    NSDictionary *info = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:ready], @"ready",
        nil];
    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:G4_IPC_VIDEO_STATE_NOTE
                      object:nil
                    userInfo:info
          deliverImmediately:YES];
}

- (void)registerIPC {
    NSDistributedNotificationCenter *dnc;

    if (_ipcRegistered) {
        return;
    }
    dnc = [NSDistributedNotificationCenter defaultCenter];
    [dnc addObserver:self
            selector:@selector(_handleDistributedCommandNote:)
                name:G4_IPC_VIDEO_COMMAND_NOTE
              object:nil
  suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    [dnc addObserver:self
            selector:@selector(_handleDistributedPingNote:)
                name:G4_IPC_VIDEO_PING_NOTE
              object:nil
  suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    _ipcRegistered = YES;
    [self _postReadyState:YES];
}

- (void)unregisterIPC {
    if (!_ipcRegistered) {
        return;
    }
    _ipcRegistered = NO;
    [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
    [self _postReadyState:NO];
}

- (void)_handleDistributedPingNote:(NSNotification *)note {
    (void)note;
    if (_ipcRegistered) {
        [self _postReadyState:YES];
    }
}

- (void)_handleDistributedCommandNote:(NSNotification *)note {
    if (note == nil) {
        return;
    }
    [self handleRemoteCommandDictionary:[note userInfo]];
}

- (BOOL)handleRemoteCommandDictionary:(NSDictionary *)info {
    NSString *query = nil;

    if (!G4IPCValidateVideoCommand(info, &query)) {
        return NO;
    }

    G4LogWrite(@"ipc_command action=video_search");
    if (_isFullScreen) {
        [self exitFullScreen];
    }
    [self performSearchWithQuery:query channels:NO];
    if (_window != nil) {
        [_window makeKeyAndOrderFront:nil];
    }
    return YES;
}

/* --- On-demand MPlayer installer --- */

- (BOOL)hasUsableMPlayer {
    NSFileManager *fm;
    NSString *path;

    fm = [NSFileManager defaultManager];
    path = [_player mplayerPath];
    if (path != nil && [path length] > 0 && [fm isExecutableFileAtPath:path]) {
        return YES;
    }
    path = [MPlayerTask defaultMPlayerPath];
    if (path != nil && [path length] > 0 && [fm isExecutableFileAtPath:path]) {
        [_player setMPlayerPath:path];
        return YES;
    }
    return NO;
}

- (NSWindow *)mplayerProgressWindow { return _mplayerProgressWindow; }
- (NSInteger)mplayerPromptCount { return _mplayerPromptCount; }
- (NSString *)lastMPlayerErrorCode { return _lastMPlayerErrorCode; }
- (NSString *)lastMPlayerErrorMessage { return _lastMPlayerErrorMessage; }

- (void)setTestMPlayerPromptChoice:(NSInteger)choice {
    _testMPlayerPromptChoice = choice;
}

- (BOOL)isGettingMPlayer {
    return (_mplayerInstaller != nil && [_mplayerInstaller isRunning]);
}

- (void)_checkMPlayerAtLaunch:(NSTimer *)timer {
    (void)timer;
    if (_launchMPlayerTimer != nil) {
        [_launchMPlayerTimer invalidate];
        [_launchMPlayerTimer release];
        _launchMPlayerTimer = nil;
    }
    if (![self hasUsableMPlayer]) {
        [self promptForMPlayerWithPendingVideo:nil];
    }
}

- (void)promptForMPlayerWithPendingVideo:(NSDictionary *)video {
    NSInteger answer;

    if ([self hasUsableMPlayer]) {
        if (video != nil) {
            [_player playVideo:video];
        }
        return;
    }

    if (_pendingPlayVideo != video) {
        [_pendingPlayVideo release];
        _pendingPlayVideo = [video retain];
    }

    if ([self isGettingMPlayer]) {
        if (_mplayerProgressWindow != nil) {
            [_mplayerProgressWindow makeKeyAndOrderFront:nil];
        }
        return;
    }

    _mplayerPromptCount += 1;
    if (_testMPlayerPromptChoice >= 0) {
        answer = (_testMPlayerPromptChoice > 0) ? NSAlertDefaultReturn : 0;
    } else {
        answer = (NSInteger)NSRunAlertPanel(
            @"MPlayer Required",
            @"G4 Video needs the free player MPlayer (18 MB). Your Raspberry Pi has it ready.",
            @"Get MPlayer",
            @"Not Now",
            nil);
    }

    if (answer == NSAlertDefaultReturn) {
        [self startGettingMPlayer];
    } else {
        [_pendingPlayVideo release];
        _pendingPlayVideo = nil;
        [self _setStatus:@"MPlayer is needed to play videos." isError:NO];
    }
}

- (void)_showMPlayerProgressWindowWithMessage:(NSString *)message progress:(double)pct {
    NSView *content;
    NSRect winRect;

    if (_mplayerProgressWindow == nil) {
        winRect = NSMakeRect(0.0, 0.0, 420.0, 114.0);
        _mplayerProgressWindow = [[NSWindow alloc]
            initWithContentRect:winRect
                      styleMask:(NSTitledWindowMask | NSMiniaturizableWindowMask)
                        backing:NSBackingStoreBuffered
                          defer:NO];
        [_mplayerProgressWindow setTitle:@"Getting MPlayer"];
        [_mplayerProgressWindow setReleasedWhenClosed:NO];
        [_mplayerProgressWindow center];

        content = [_mplayerProgressWindow contentView];

        _mplayerProgressLabel = [self _makeLabelWithFrame:NSMakeRect(18.0, 74.0, 384.0, 20.0)
                                                     font:[NSFont systemFontOfSize:12.0]
                                                    align:NSLeftTextAlignment];
        [_mplayerProgressLabel setTextColor:[NSColor colorWithCalibratedWhite:0.12 alpha:1.0]];
        [content addSubview:_mplayerProgressLabel];

        _mplayerProgressBar = [[[NSProgressIndicator alloc]
            initWithFrame:NSMakeRect(18.0, 48.0, 384.0, 16.0)] autorelease];
        [_mplayerProgressBar setStyle:NSProgressIndicatorBarStyle];
        [_mplayerProgressBar setIndeterminate:NO];
        [_mplayerProgressBar setMinValue:0.0];
        [_mplayerProgressBar setMaxValue:100.0];
        [_mplayerProgressBar setDoubleValue:5.0];
        [content addSubview:_mplayerProgressBar];

        _mplayerCancelButton = [[[NSButton alloc]
            initWithFrame:NSMakeRect(314.0, 14.0, 88.0, 24.0)] autorelease];
        [_mplayerCancelButton setTitle:@"Cancel"];
        [_mplayerCancelButton setButtonType:NSMomentaryPushInButton];
        [_mplayerCancelButton setBezelStyle:NSTexturedRoundedBezelStyle];
        [_mplayerCancelButton setTarget:self];
        [_mplayerCancelButton setAction:@selector(cancelGettingMPlayer:)];
        [content addSubview:_mplayerCancelButton];
    }

    if (message != nil) {
        [_mplayerProgressLabel setStringValue:message];
    }
    [_mplayerProgressBar setDoubleValue:pct];
    [_mplayerProgressWindow makeKeyAndOrderFront:nil];
}

- (void)_closeMPlayerProgressWindow {
    if (_mplayerProgressWindow != nil) {
        [_mplayerProgressWindow orderOut:nil];
        [_mplayerProgressWindow release];
        _mplayerProgressWindow = nil;
        _mplayerProgressLabel = nil;
        _mplayerProgressBar = nil;
        _mplayerCancelButton = nil;
    }
}

- (void)startGettingMPlayer {
    NSString *scriptPath;
    NSString *supportDir;
    NSString *baseURL;

    if ([self isGettingMPlayer]) {
        return;
    }
    [_lastMPlayerErrorCode release];
    _lastMPlayerErrorCode = nil;
    [_lastMPlayerErrorMessage release];
    _lastMPlayerErrorMessage = nil;

    scriptPath = [G4MPlayerInstaller defaultScriptPath];
    supportDir = [MPlayerTask mplayerSupportDirectory];
    baseURL = [_api baseURL];

    [_mplayerInstaller setDelegate:nil];
    [_mplayerInstaller release];
    _mplayerInstaller = [[G4MPlayerInstaller alloc] initWithBaseURL:baseURL
                                                         scriptPath:scriptPath
                                                         supportDir:supportDir];
    [_mplayerInstaller setDelegate:self];

    [self _showMPlayerProgressWindowWithMessage:@"Starting MPlayer download..."
                                       progress:5.0];
    [self _setStatus:@"Downloading MPlayer from Raspberry Pi..." isError:NO];
    [_mplayerInstaller start];
}

- (void)cancelGettingMPlayer:(id)sender {
    (void)sender;
    if (_mplayerInstaller != nil) {
        [_mplayerInstaller cancel];
    }
}

- (void)mplayerInstaller:(G4MPlayerInstaller *)installer
          didUpdateStage:(NSString *)stage
                 message:(NSString *)message
                progress:(double)progress {
    (void)stage;
    if (installer != _mplayerInstaller) {
        return;
    }
    [self _showMPlayerProgressWindowWithMessage:message progress:progress];
    [self _setStatus:message isError:NO];
}

- (void)mplayerInstaller:(G4MPlayerInstaller *)installer
       didFinishWithPath:(NSString *)mplayerPath {
    NSDictionary *pending;

    if (installer != _mplayerInstaller) {
        return;
    }
    [self _closeMPlayerProgressWindow];
    [_mplayerInstaller setDelegate:nil];
    [_mplayerInstaller release];
    _mplayerInstaller = nil;

    [_player setMPlayerPath:mplayerPath];
    [self _setStatus:@"MPlayer is ready." isError:NO];

    pending = _pendingPlayVideo;
    _pendingPlayVideo = nil;
    if (pending != nil) {
        [_player playVideo:pending];
        [pending release];
    }
}

- (void)mplayerInstaller:(G4MPlayerInstaller *)installer
         didFailWithCode:(NSString *)code
                 message:(NSString *)message {
    NSString *msg;

    if (installer != _mplayerInstaller) {
        return;
    }
    [self _closeMPlayerProgressWindow];
    [_mplayerInstaller setDelegate:nil];
    [_mplayerInstaller release];
    _mplayerInstaller = nil;

    [_pendingPlayVideo release];
    _pendingPlayVideo = nil;

    msg = (message != nil && [message length] > 0) ? message : @"Could not install MPlayer.";
    [_lastMPlayerErrorCode release];
    _lastMPlayerErrorCode = [code copy];
    [_lastMPlayerErrorMessage release];
    _lastMPlayerErrorMessage = [msg copy];

    [self _setStatus:msg isError:YES];
    if (_testMPlayerPromptChoice < 0) {
        NSRunAlertPanel(@"Could Not Get MPlayer", @"%@", @"OK", nil, nil, msg);
    }
}

- (void)mplayerInstallerDidCancel:(G4MPlayerInstaller *)installer {
    if (installer != _mplayerInstaller) {
        return;
    }
    [self _closeMPlayerProgressWindow];
    [_mplayerInstaller setDelegate:nil];
    [_mplayerInstaller release];
    _mplayerInstaller = nil;

    [_pendingPlayVideo release];
    _pendingPlayVideo = nil;
    [self _setStatus:@"MPlayer download cancelled." isError:NO];
}

@end
