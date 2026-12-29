/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef G4_APP_CONTROLLER_H
#define G4_APP_CONTROLLER_H

#import "Compat.h"
#import "Api.h"
#import "Player.h"

NSImage *G4MakeSquareCroppedImage(NSImage *source, CGFloat targetSide);

typedef enum {
    G4SymbolPlay  = 0,
    G4SymbolPause = 1,
    G4SymbolNext  = 2,
    G4SymbolPrev  = 3
} G4ButtonSymbol;

@interface G4SymbolButton : NSButton {
    G4ButtonSymbol _symbol;
}

- (G4ButtonSymbol)symbol;
- (void)setSymbol:(G4ButtonSymbol)symbol;

@end

@interface G4SeekSlider : NSSlider {
    BOOL _isTracking;
}

- (BOOL)isTracking;
- (void)setTrackingForTest:(BOOL)tracking;

@end

@interface G4CoverView : NSView {
    NSImage *_sourceImage;
    NSImage *_cachedImage;
    CGFloat _cachedSide;
    BOOL _drawsBorder;
    BOOL _mousePressed;
    id _target;
    SEL _action;
}

- (void)setSourceImage:(NSImage *)image;
- (NSImage *)sourceImage;
- (NSImage *)cachedImage;
- (void)setDrawsBorder:(BOOL)drawsBorder;
- (void)setTarget:(id)target;
- (void)setAction:(SEL)action;

@end

@interface AppController : NSObject {
    G4Api *_api;
    G4Player *_player;

    NSWindow *_window;
    NSWindow *_coverWindow;
    G4CoverView *_coverPreviewView;
    G4SymbolButton *_prevButton;
    G4SymbolButton *_playButton;
    G4SymbolButton *_nextButton;
    G4CoverView *_coverView;
    NSTextField *_nowTitleField;
    NSTextField *_nowSubField;
    NSTextField *_elapsedField;
    NSTextField *_remainingField;
    G4SeekSlider *_progressSlider;
    NSSlider *_volumeSlider;

    NSSplitView *_splitView;
    NSView *_leftPane;
    NSSearchField *_searchField;
    NSSegmentedControl *_searchKindControl;
    NSTableView *_playlistTable;
    NSTableView *_trackTable;
    NSTextField *_statusField;

    NSMutableArray *_playlists;
    NSMutableArray *_tracks;
    NSMutableArray *_albums;
    NSMutableArray *_searchResultsTracks;
    NSMutableArray *_searchResultsAlbums;
    NSString *_searchResultsKind;
    NSString *_lastSearchQuery;
    BOOL _hasSearchResults;
    BOOL _showingAlbums;
    BOOL _viewingOpenedAlbum;
    BOOL _searchInFlight;

    NSString *_sortColumnID;
    BOOL _sortAscending;

    NSString *_selectedPlaylistID;
    NSString *_loadedCoverURL;
    NSImage *_currentRawCover;
    BOOL _loadingPlaylists;
    BOOL _loadingTracks;
    BOOL _suppressSelectionLoad;
    BOOL _refreshAfterPlaylists;
}

- (id)initWithApi:(G4Api *)api player:(G4Player *)player;
- (void)buildUI;
- (void)buildMenus;
- (void)loadInitialPlaylists;

- (void)reloadLibrary:(id)sender;
- (void)focusSearch:(id)sender;
- (void)searchSubmitted:(id)sender;
- (void)searchKindChanged:(id)sender;
- (void)playlistClicked:(id)sender;
- (void)coverClicked:(id)sender;
- (void)previousClicked:(id)sender;
- (void)playPauseClicked:(id)sender;
- (void)nextClicked:(id)sender;
- (void)progressSliderChanged:(id)sender;
- (void)volumeSliderChanged:(id)sender;
- (void)trackDoubleClicked:(id)sender;
- (void)handleSpaceKey;

- (void)performSearchQuery:(NSString *)query kind:(NSString *)kind;
- (void)openAlbumAtRow:(NSInteger)row;
- (void)showSearchResults;
- (void)sortByColumnIdentifier:(NSString *)ident;

- (NSWindow *)window;
- (NSWindow *)coverWindow;
- (G4CoverView *)coverView;
- (G4CoverView *)coverPreviewView;
- (G4Api *)api;
- (G4Player *)player;
- (NSArray *)playlists;
- (NSArray *)tracks;
- (NSArray *)albums;
- (BOOL)showingAlbums;
- (BOOL)hasSearchResults;
- (NSString *)sortColumnID;
- (BOOL)sortAscending;
- (NSString *)statusMessage;
- (NSString *)elapsedText;
- (NSString *)remainingText;
- (NSImage *)currentCoverImage;
- (NSSearchField *)searchField;
- (NSSegmentedControl *)searchKindControl;
- (NSView *)leftPane;
- (G4SeekSlider *)progressSlider;
- (NSSlider *)volumeSlider;
- (NSTableView *)playlistTable;
- (NSTableView *)trackTable;

@end

@interface NSObject (G4AppSpaceDelegate)
- (void)handleSpaceKey;
@end

#endif
