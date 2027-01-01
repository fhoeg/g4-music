/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef G4_VIDEO_APP_CONTROLLER_H
#define G4_VIDEO_APP_CONTROLLER_H

#import "Compat.h"
#import "Api.h"
#import "PictureView.h"
#import "VideoPlayer.h"
#import "VideoControls.h"
#import "VideoList.h"
#import "VideoThumbs.h"
#import "MPlayerInstaller.h"
#include <mach/mach.h>

@interface VideoAppController : NSObject {
    G4Api *_api;
    G4VideoPlayer *_player;
    VideoList *_list;
    G4VideoThumbCache *_thumbs;

    NSWindow *_window;
    NSSplitView *_splitView;
    NSView *_leftPane;
    NSView *_rightPane;
    NSView *_detailArea;

    /* Top bar */
    G4VideoSymbolButton *_back10Button;
    G4VideoSymbolButton *_playPauseButton;
    G4VideoSymbolButton *_fwd10Button;
    G4VideoSymbolButton *_fullScreenButton;
    NSTextField *_nowTitleField;
    NSTextField *_nowSubField;
    NSTextField *_elapsedField;
    G4VideoSeekSlider *_seekSlider;
    NSTextField *_remainingField;
    NSSlider *_volumeSlider;

    /* Left pane */
    NSSearchField *_searchField;
    NSSegmentedControl *_searchKindControl;
    NSView *_channelHeaderBar;
    NSButton *_backButton;
    NSTextField *_channelTitleField;
    NSScrollView *_resultsScroll;
    NSTableView *_resultsTable;

    /* Right pane */
    PictureView *_pictureView;
    NSRect _stageFrame;
    NSTextField *_detailTitleField;
    NSTextField *_detailMetaField;
    NSButton *_showChannelButton;

    /* Bottom status */
    NSTextField *_statusField;

    /* Full screen */
    G4FullScreenWindow *_fullScreenWindow;
    G4FullScreenBarView *_fsControlBar;
    G4VideoSymbolButton *_fsBack10Button;
    G4VideoSymbolButton *_fsPlayPauseButton;
    G4VideoSymbolButton *_fsFwd10Button;
    NSTextField *_fsElapsedField;
    G4VideoSeekSlider *_fsSeekSlider;
    NSTextField *_fsRemainingField;
    G4VideoSeekSlider *_fsVolumeSlider;
    G4VideoSymbolButton *_fsExitButton;
    BOOL _isFullScreen;
    BOOL _fsControlsHidden;
    BOOL _cursorHidden;
    NSTimer *_fsHideTimer;
    NSTimeInterval _fsHideDelay;
    NSInteger _testPointerOverFSControls;

    /* Jump coalescing (0.6 s) */
    NSTimer *_jumpTimer;
    NSTimeInterval _jumpCoalesceInterval;
    double _pendingJumpBase;
    double _pendingJumpDelta;

    /* Focus tracking */
    NSString *_submittedSearchText;
    BOOL _focusTableOnNextLoad;

    /* Minimal-redraw caches */
    NSString *_displayedPlayingID;
    NSString *_lastDrawnPlayingID;
    NSString *_lastStatusStr;
    BOOL _lastStatusIsError;
    NSString *_lastNowTitle;
    NSString *_lastNowSub;
    NSString *_lastDetailTitle;
    NSString *_lastDetailMeta;
    NSString *_lastWinElapsed;
    NSString *_lastWinRemaining;
    NSInteger _lastWinSliderSec;
    NSInteger _lastWinSliderMaxSec;
    NSString *_lastFSElapsed;
    NSString *_lastFSRemaining;
    NSInteger _lastFSSliderSec;
    NSInteger _lastFSSliderMaxSec;

    /* 30-second performance measurement */
    NSTimer *_perfTimer;
    NSTimeInterval _perfLogInterval;
    BOOL _hasCpuBaseline;
    host_cpu_load_info_data_t _lastCpuInfo;

    /* Test inspection counters */
    NSInteger _textSetCount;
    NSInteger _tableReloadCount;
    NSInteger _rowRedrawCount;

    BOOL _ipcRegistered;

    /* On-demand MPlayer installer */
    G4MPlayerInstaller *_mplayerInstaller;
    NSDictionary *_pendingPlayVideo;
    NSTimer *_launchMPlayerTimer;
    NSWindow *_mplayerProgressWindow;
    NSTextField *_mplayerProgressLabel;
    NSProgressIndicator *_mplayerProgressBar;
    NSButton *_mplayerCancelButton;
    NSInteger _mplayerPromptCount;
    NSInteger _testMPlayerPromptChoice;
    NSString *_lastMPlayerErrorCode;
    NSString *_lastMPlayerErrorMessage;
}

- (id)initWithApi:(G4Api *)api player:(G4VideoPlayer *)player;

- (void)buildMenus;
- (void)buildUI;

/* Window & view accessors */
- (NSWindow *)window;
- (NSWindow *)fullScreenWindow;
- (BOOL)isFullScreen;
- (NSSplitView *)splitView;
- (NSView *)leftPane;
- (NSView *)rightPane;
- (NSSearchField *)searchField;
- (NSSegmentedControl *)searchKindControl;
- (NSView *)channelHeaderBar;
- (NSButton *)backButton;
- (NSTextField *)channelTitleField;
- (PictureView *)pictureView;
- (G4VideoSymbolButton *)back10Button;
- (G4VideoSymbolButton *)playPauseButton;
- (G4VideoSymbolButton *)fwd10Button;
- (G4VideoSymbolButton *)fullScreenButton;
- (G4VideoSeekSlider *)seekSlider;
- (NSSlider *)volumeSlider;
- (NSTextField *)nowTitleField;
- (NSTextField *)nowSubField;
- (NSTextField *)elapsedField;
- (NSTextField *)remainingField;
- (NSTextField *)detailTitleField;
- (NSTextField *)detailMetaField;
- (NSButton *)showChannelButton;
- (NSTableView *)resultsTable;
- (NSScrollView *)resultsScroll;
- (VideoList *)videoList;
- (G4VideoThumbCache *)thumbCache;
- (NSArray *)videos;
- (NSString *)statusMessage;

/* Full screen accessors */
- (G4FullScreenBarView *)fsControlBar;
- (G4VideoSymbolButton *)fsBack10Button;
- (G4VideoSymbolButton *)fsPlayPauseButton;
- (G4VideoSymbolButton *)fsFwd10Button;
- (G4VideoSeekSlider *)fsSeekSlider;
- (G4VideoSeekSlider *)fsVolumeSlider;
- (G4VideoSymbolButton *)fsExitButton;
- (BOOL)isFullScreenControlsHidden;
- (BOOL)isCursorHidden;

/* Timing & test helpers */
- (void)setJumpCoalesceInterval:(NSTimeInterval)seconds;
- (void)setFullScreenHideDelay:(NSTimeInterval)seconds;
- (void)setTestPointerOverFSControls:(NSInteger)state;
- (void)setPerfLogInterval:(NSTimeInterval)seconds;
- (NSInteger)textSetCount;
- (NSInteger)tableReloadCount;
- (NSInteger)rowRedrawCount;
- (void)resetRedrawCounters;

/* Actions */
- (void)searchSubmitted:(id)sender;
- (void)searchKindChanged:(id)sender;
- (void)performSearchWithQuery:(NSString *)query;
- (void)performSearchWithQuery:(NSString *)query channels:(BOOL)channels;
- (void)tableDoubleClicked:(id)sender;
- (void)activateRowAtIndex:(NSInteger)row;
- (void)activateSelectedRow:(id)sender;
- (void)playRowAtIndex:(NSInteger)row;
- (void)goBack:(id)sender;
- (void)showChannelClicked:(id)sender;
- (void)playPauseClicked:(id)sender;
- (void)jumpBack10:(id)sender;
- (void)jumpForward10:(id)sender;
- (void)seekSliderChanged:(id)sender;
- (void)seekSliderReleased:(id)sender;
- (void)volumeSliderChanged:(id)sender;
- (void)volumeUp:(id)sender;
- (void)volumeDown:(id)sender;

- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)handleSpaceKey;
- (void)focusSearch:(id)sender;
- (void)enterFullScreen;
- (void)exitFullScreen;
- (void)toggleFullScreen:(id)sender;
- (void)registerIPC;
- (void)unregisterIPC;
- (BOOL)handleRemoteCommandDictionary:(NSDictionary *)info;

/* On-demand MPlayer installer */
- (BOOL)hasUsableMPlayer;
- (void)promptForMPlayerWithPendingVideo:(NSDictionary *)video;
- (void)startGettingMPlayer;
- (void)cancelGettingMPlayer:(id)sender;
- (BOOL)isGettingMPlayer;
- (NSWindow *)mplayerProgressWindow;
- (NSInteger)mplayerPromptCount;
- (void)setTestMPlayerPromptChoice:(NSInteger)choice;
- (NSString *)lastMPlayerErrorCode;
- (NSString *)lastMPlayerErrorMessage;

@end

#endif
