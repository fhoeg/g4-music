/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef G4_APP_CONTROLLER_H
#define G4_APP_CONTROLLER_H

#import "Compat.h"
#import "Api.h"
#import "Player.h"
#import "LocalPlaylists.h"
#import "PlaylistBuilder.h"

NSImage *G4MakeSquareCroppedImage(NSImage *source, CGFloat targetSide);

typedef enum {
    G4SymbolPlay  = 0,
    G4SymbolPause = 1,
    G4SymbolNext  = 2,
    G4SymbolPrev  = 3
} G4ButtonSymbol;

typedef enum {
    G4ListModeSongs   = 0,
    G4ListModeAlbums  = 1,
    G4ListModeArtists = 2
} G4ListMode;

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

@interface G4TableView : NSTableView
@end

@interface AppController : NSObject {
    G4Api *_api;
    G4Player *_player;
    G4LocalPlaylistStore *_localPlaylists;
    G4PlaylistBuilder *_playlistBuilder;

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
    NSScrollView *_leftScroll;
    NSBox *_buildBox;
    NSTextField *_buildTitleField;
    NSProgressIndicator *_buildProgressBar;
    NSTextField *_buildDetailField;
    NSButton *_buildCancelButton;
    NSView *_rightPane;
    NSView *_rightHeaderBar;
    NSButton *_rightBackButton;
    NSTextField *_rightHeaderTitleField;
    NSSegmentedControl *_artistTabControl;
    NSButton *_saveToYouTubeButton;
    NSScrollView *_rightScroll;
    NSSearchField *_searchField;
    NSSegmentedControl *_searchKindControl;
    NSTableView *_playlistTable;
    NSTableView *_trackTable;
    NSTextField *_statusField;

    NSMutableArray *_playlists;
    NSMutableArray *_sidebarRows;
    NSMutableArray *_tracks;
    NSMutableArray *_albums;
    NSMutableArray *_artists;
    NSMutableArray *_searchResultsTracks;
    NSMutableArray *_searchResultsAlbums;
    NSMutableArray *_searchResultsArtists;
    NSString *_searchResultsKind;
    NSString *_lastSearchQuery;
    BOOL _hasSearchResults;
    G4ListMode _listMode;
    BOOL _viewingArtist;
    BOOL _artistShowingAlbums;
    BOOL _viewingOpenedAlbum;
    BOOL _openedAlbumFromArtist;
    BOOL _pendingAlbumFromArtist;
    NSString *_pendingAlbumTitle;
    NSString *_openedAlbumTitle;
    NSString *_currentArtistID;
    NSString *_currentArtistName;
    NSMutableArray *_artistTracks;
    NSMutableArray *_artistAlbums;
    NSString *_viewingLocalPlaylistID;
    NSString *_lastChatLocalPlaylistID;
    BOOL _canSavePlaylists;
    NSString *_accountName;
    BOOL _savingPlaylist;
    NSString *_savingLocalPlaylistID;
    NSUInteger _savingRequestedCount;
    BOOL _preserveStatusAfterReload;
    BOOL _deferSidebarRefreshAfterEdit;
    NSInteger _testConfirmSaveResult;
    NSString *_lastSaveDialogText;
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
    BOOL _ipcRegistered;
    BOOL _playFirstOnNextSearch;
    NSString *_lastBroadcastStateKey;
}

- (id)initWithApi:(G4Api *)api player:(G4Player *)player;
- (id)initWithApi:(G4Api *)api
           player:(G4Player *)player
localPlaylistsPath:(NSString *)localPlaylistsPath;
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
- (void)openArtistAtRow:(NSInteger)row;
- (void)rightBackClicked:(id)sender;
- (void)artistTabChanged:(id)sender;
- (void)showSearchResults;
- (void)sortByColumnIdentifier:(NSString *)ident;

- (BOOL)startPlaylistBuildWithTitle:(NSString *)title
                            minutes:(NSInteger)minutes
                              songs:(NSArray *)songs;
- (BOOL)startPlaylistAddWithTitle:(NSString *)title
                       hasMinutes:(BOOL)hasMinutes
                          minutes:(NSInteger)minutes
                            songs:(NSArray *)songs;
- (void)cancelPlaylistBuild:(id)sender;
- (void)renameSelectedLocalPlaylist:(id)sender;
- (void)deleteSelectedLocalPlaylist:(id)sender;
- (void)removeSelectedSongFromLocalPlaylist:(id)sender;
- (NSString *)renameLocalPlaylistID:(NSString *)playlistID toTitle:(NSString *)newTitle;
- (BOOL)deleteLocalPlaylistID:(NSString *)playlistID confirm:(BOOL)confirm;
- (BOOL)removeTrackFromCurrentLocalPlaylist:(NSDictionary *)track;
- (void)selectLocalPlaylistWithID:(NSString *)playlistID;
- (void)refreshServerStatus;
- (void)saveToYouTubeClicked:(id)sender;
- (void)setTestConfirmSaveResult:(NSInteger)result;

- (void)registerIPC;
- (void)unregisterIPC;
- (NSDictionary *)currentPlaybackStateDictionary;
- (BOOL)handleRemoteCommandDictionary:(NSDictionary *)info;

- (NSWindow *)window;
- (NSWindow *)coverWindow;
- (G4CoverView *)coverView;
- (G4CoverView *)coverPreviewView;
- (G4Api *)api;
- (G4Player *)player;
- (G4LocalPlaylistStore *)localPlaylists;
- (G4PlaylistBuilder *)playlistBuilder;
- (NSArray *)playlists;
- (NSArray *)sidebarRows;
- (NSArray *)tracks;
- (NSArray *)albums;
- (NSArray *)artists;
- (G4ListMode)listMode;
- (BOOL)showingAlbums;
- (BOOL)viewingArtist;
- (BOOL)viewingOpenedAlbum;
- (NSString *)viewingLocalPlaylistID;
- (NSString *)lastChatLocalPlaylistID;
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
- (NSBox *)buildBox;
- (NSProgressIndicator *)buildProgressBar;
- (NSTextField *)buildDetailField;
- (NSView *)rightPane;
- (NSView *)rightHeaderBar;
- (NSButton *)rightBackButton;
- (NSTextField *)rightHeaderTitleField;
- (NSSegmentedControl *)artistTabControl;
- (NSButton *)saveToYouTubeButton;
- (BOOL)canSavePlaylists;
- (NSString *)accountName;
- (BOOL)savingPlaylist;
- (NSString *)lastSaveDialogText;
- (G4SeekSlider *)progressSlider;
- (NSSlider *)volumeSlider;
- (NSTableView *)playlistTable;
- (NSTableView *)trackTable;

@end

@interface NSObject (G4TableViewExtraDelegate)
- (NSMenu *)tableView:(NSTableView *)tableView contextMenuForRow:(NSInteger)row;
- (BOOL)tableViewDidPressDeleteKey:(NSTableView *)tableView;
@end

@interface NSObject (G4AppSpaceDelegate)
- (void)handleSpaceKey;
@end

#endif
