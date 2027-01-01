/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "AppController.h"
#import "G4IPC.h"

NSImage *G4MakeSquareCroppedImage(NSImage *source, CGFloat targetSide) {
    NSSize srcSize;
    CGFloat cropSide;
    NSRect srcRect;
    NSImage *outImg;
    NSGraphicsContext *ctx;

    if (source == nil || targetSide <= 0.0) {
        return nil;
    }
    srcSize = [source size];
    if (srcSize.width <= 0.0 || srcSize.height <= 0.0) {
        return nil;
    }

    cropSide = (srcSize.width < srcSize.height) ? srcSize.width : srcSize.height;
    srcRect = NSMakeRect((srcSize.width - cropSide) * 0.5,
                         (srcSize.height - cropSide) * 0.5,
                         cropSide,
                         cropSide);

    outImg = [[[NSImage alloc] initWithSize:NSMakeSize(targetSide, targetSide)] autorelease];
    if (outImg == nil) {
        return nil;
    }
    [outImg lockFocus];
    ctx = [NSGraphicsContext currentContext];
    if (ctx != nil) {
        [ctx setImageInterpolation:NSImageInterpolationHigh];
    }
    [source drawInRect:NSMakeRect(0.0, 0.0, targetSide, targetSide)
              fromRect:srcRect
             operation:NSCompositeCopy
              fraction:1.0];
    [outImg unlockFocus];
    return outImg;
}

@implementation G4SymbolButton

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _symbol = G4SymbolPlay;
        [self setTitle:@""];
        [self setButtonType:NSMomentaryPushInButton];
        [self setBezelStyle:NSTexturedRoundedBezelStyle];
        [self setImagePosition:NSNoImage];
        [self setRefusesFirstResponder:YES];
    }
    return self;
}

- (G4ButtonSymbol)symbol {
    return _symbol;
}

- (void)setSymbol:(G4ButtonSymbol)symbol {
    if (_symbol != symbol) {
        _symbol = symbol;
        [self setNeedsDisplay:YES];
    }
}

- (void)drawRect:(NSRect)rect {
    NSRect b;
    CGFloat cx;
    CGFloat cy;
    NSBezierPath *path;
    NSColor *glyphColor;
    id btnCell;
    BOOL highlighted;

    [super drawRect:rect];

    b = [self bounds];
    if (NSWidth(b) <= 0.0 || NSHeight(b) <= 0.0) {
        return;
    }
    cx = NSMidX(b);
    cy = NSMidY(b);

    highlighted = NO;
    btnCell = [self cell];
    if (btnCell != nil && [btnCell respondsToSelector:@selector(isHighlighted)]) {
        highlighted = [btnCell isHighlighted];
    }

    if (![self isEnabled]) {
        glyphColor = [NSColor disabledControlTextColor];
    } else if (highlighted) {
        glyphColor = [NSColor blackColor];
    } else {
        glyphColor = [NSColor colorWithCalibratedWhite:0.18 alpha:1.0];
    }
    [glyphColor set];

    if (_symbol == G4SymbolPlay) {
        path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(cx - 4.0, cy - 6.0)];
        [path lineToPoint:NSMakePoint(cx - 4.0, cy + 6.0)];
        [path lineToPoint:NSMakePoint(cx + 6.0, cy)];
        [path closePath];
        [path fill];
    } else if (_symbol == G4SymbolPause) {
        NSRectFill(NSMakeRect(cx - 5.0, cy - 5.5, 3.5, 11.0));
        NSRectFill(NSMakeRect(cx + 1.5, cy - 5.5, 3.5, 11.0));
    } else if (_symbol == G4SymbolNext) {
        path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(cx - 6.0, cy - 5.0)];
        [path lineToPoint:NSMakePoint(cx - 6.0, cy + 5.0)];
        [path lineToPoint:NSMakePoint(cx + 2.5, cy)];
        [path closePath];
        [path fill];
        NSRectFill(NSMakeRect(cx + 3.5, cy - 5.0, 2.5, 10.0));
    } else if (_symbol == G4SymbolPrev) {
        NSRectFill(NSMakeRect(cx - 6.0, cy - 5.0, 2.5, 10.0));
        path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(cx + 6.0, cy - 5.0)];
        [path lineToPoint:NSMakePoint(cx + 6.0, cy + 5.0)];
        [path lineToPoint:NSMakePoint(cx - 2.5, cy)];
        [path closePath];
        [path fill];
    }
}

@end

@implementation G4SeekSlider

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _isTracking = NO;
    }
    return self;
}

- (BOOL)isTracking {
    return _isTracking;
}

- (void)setTrackingForTest:(BOOL)tracking {
    _isTracking = tracking;
}

- (void)mouseDown:(NSEvent *)theEvent {
    _isTracking = YES;
    [super mouseDown:theEvent];
    _isTracking = NO;
}

@end

@implementation G4CoverView

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _sourceImage = nil;
        _cachedImage = nil;
        _cachedSide = 0.0;
        _drawsBorder = YES;
        _mousePressed = NO;
        _target = nil;
        _action = NULL;
    }
    return self;
}

- (void)dealloc {
    [_sourceImage release];
    [_cachedImage release];
    [super dealloc];
}

- (void)_rebuildCacheForBounds {
    NSRect b;
    CGFloat side;

    b = [self bounds];
    side = (NSWidth(b) < NSHeight(b)) ? NSWidth(b) : NSHeight(b);
    if (_sourceImage == nil || side <= 0.0) {
        [_cachedImage release];
        _cachedImage = nil;
        _cachedSide = 0.0;
        return;
    }
    if (_cachedImage != nil && _cachedSide == side) {
        return;
    }
    [_cachedImage release];
    _cachedImage = [G4MakeSquareCroppedImage(_sourceImage, side) retain];
    _cachedSide = side;
}

- (void)setSourceImage:(NSImage *)image {
    if (_sourceImage == image) {
        return;
    }
    [_sourceImage release];
    _sourceImage = [image retain];
    [_cachedImage release];
    _cachedImage = nil;
    _cachedSide = 0.0;
    [self _rebuildCacheForBounds];
    [self setNeedsDisplay:YES];
}

- (NSImage *)sourceImage {
    return _sourceImage;
}

- (NSImage *)cachedImage {
    return _cachedImage;
}

- (void)setDrawsBorder:(BOOL)drawsBorder {
    _drawsBorder = drawsBorder;
    [self setNeedsDisplay:YES];
}

- (void)setTarget:(id)target {
    _target = target;
}

- (void)setAction:(SEL)action {
    _action = action;
}

- (void)setFrame:(NSRect)frameRect {
    [super setFrame:frameRect];
    if (_sourceImage != nil) {
        [self _rebuildCacheForBounds];
    }
}

- (BOOL)acceptsFirstMouse:(NSEvent *)theEvent {
    (void)theEvent;
    return YES;
}

- (BOOL)mouseDownCanMoveWindow {
    return NO;
}

- (void)mouseDown:(NSEvent *)theEvent {
    (void)theEvent;
    _mousePressed = (_sourceImage != nil && _target != nil && _action != NULL);
}

- (void)mouseUp:(NSEvent *)theEvent {
    NSPoint pt;
    BOOL wasPressed;

    wasPressed = _mousePressed;
    _mousePressed = NO;
    if (!wasPressed || _target == nil || _action == NULL || _sourceImage == nil) {
        return;
    }
    pt = [self convertPoint:[theEvent locationInWindow] fromView:nil];
    if (NSPointInRect(pt, [self bounds])) {
        if ([_target respondsToSelector:_action]) {
            [_target performSelector:_action withObject:self];
        }
    }
}

- (void)drawRect:(NSRect)rect {
    NSRect b;

    (void)rect;
    b = [self bounds];
    if (NSWidth(b) <= 0.0 || NSHeight(b) <= 0.0) {
        return;
    }
    if (_sourceImage != nil && _cachedImage == nil) {
        [self _rebuildCacheForBounds];
    }

    if (_cachedImage != nil) {
        [_cachedImage drawInRect:b
                        fromRect:NSZeroRect
                       operation:NSCompositeCopy
                        fraction:1.0];
    } else {
        [[NSColor colorWithCalibratedWhite:0.78 alpha:1.0] set];
        NSRectFill(b);
    }

    if (_drawsBorder) {
        [[NSColor colorWithCalibratedWhite:0.45 alpha:1.0] set];
        NSFrameRect(b);
    }
}

@end

typedef struct {
    NSString *key;
    BOOL numeric;
    BOOL ascending;
} G4SortContext;

static NSInteger G4CompareDictRows(id objA, id objB, void *rawCtx) {
    G4SortContext *ctx = (G4SortContext *)rawCtx;
    NSDictionary *a = (NSDictionary *)objA;
    NSDictionary *b = (NSDictionary *)objB;
    id valA = [a objectForKey:ctx->key];
    id valB = [b objectForKey:ctx->key];

    if (ctx->numeric) {
        int numA = (valA != nil && [valA respondsToSelector:@selector(intValue)]) ? [valA intValue] : 0;
        int numB = (valB != nil && [valB respondsToSelector:@selector(intValue)]) ? [valB intValue] : 0;
        BOOL missA = (numA <= 0);
        BOOL missB = (numB <= 0);
        if (missA && missB) {
            return NSOrderedSame;
        }
        if (missA) {
            return NSOrderedDescending;
        }
        if (missB) {
            return NSOrderedAscending;
        }
        if (numA < numB) {
            return (ctx->ascending ? NSOrderedAscending : NSOrderedDescending);
        }
        if (numA > numB) {
            return (ctx->ascending ? NSOrderedDescending : NSOrderedAscending);
        }
        return NSOrderedSame;
    } else {
        NSString *strA = (valA != nil && [valA isKindOfClass:[NSString class]]) ? (NSString *)valA : @"";
        NSString *strB = (valB != nil && [valB isKindOfClass:[NSString class]]) ? (NSString *)valB : @"";
        BOOL missA = ([strA length] == 0);
        BOOL missB = ([strB length] == 0);
        NSInteger cmp;
        if (missA && missB) {
            return NSOrderedSame;
        }
        if (missA) {
            return NSOrderedDescending;
        }
        if (missB) {
            return NSOrderedAscending;
        }
        cmp = (NSInteger)[strA localizedCaseInsensitiveCompare:strB];
        if (!ctx->ascending) {
            cmp = -cmp;
        }
        return cmp;
    }
}

@implementation G4TableView

- (NSMenu *)menuForEvent:(NSEvent *)theEvent {
    id del = [self delegate];
    NSPoint pt;
    NSInteger row;

    if (theEvent == nil || del == nil
        || ![del respondsToSelector:@selector(tableView:contextMenuForRow:)]) {
        return nil;
    }
    pt = [self convertPoint:[theEvent locationInWindow] fromView:nil];
    row = [self rowAtPoint:pt];
    return [del tableView:self contextMenuForRow:row];
}

- (void)keyDown:(NSEvent *)theEvent {
    NSString *chars;
    NSUInteger flags;
    NSUInteger mods;

    if (theEvent != nil) {
        chars = [theEvent charactersIgnoringModifiers];
        flags = [theEvent modifierFlags];
        mods = flags & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask);
        if (mods == 0 && chars != nil && [chars length] == 1) {
            unichar ch = [chars characterAtIndex:0];
            if (ch == NSDeleteCharacter
                || ch == NSBackspaceCharacter
                || ch == NSDeleteFunctionKey) {
                id del = [self delegate];
                if (del != nil
                    && [del respondsToSelector:@selector(tableViewDidPressDeleteKey:)]
                    && [del tableViewDidPressDeleteKey:self]) {
                    return;
                }
            }
        }
    }
    [super keyDown:theEvent];
}

@end

@interface AppController (Private)
- (NSTextField *)_makeLabelWithFrame:(NSRect)frame font:(NSFont *)font align:(NSTextAlignment)align;
- (void)_setStatus:(NSString *)text isError:(BOOL)isError;
- (void)_setListMode:(G4ListMode)mode;
- (void)_layoutLeftPane;
- (void)_layoutRightPane;
- (void)_updateRightHeaderBar;
- (void)_rebuildSidebarRows;
- (NSDictionary *)_sidebarRowAtIndex:(NSInteger)row;
- (NSInteger)_sidebarRowIndexForPlaylistID:(NSString *)pid;
- (NSInteger)_sidebarRowIndexForSearchResults;
- (NSInteger)_sidebarRowIndexForFirstYouTubePlaylist;
- (void)_displayLocalPlaylistID:(NSString *)playlistID;
- (BOOL)_hasPendingViewNavigation;
- (BOOL)_isEditingPlaylistName;
- (void)_refreshSidebarPreservingSelection;
- (void)_contextRenameLocalPlaylist:(id)sender;
- (void)_contextDeleteLocalPlaylist:(id)sender;
- (void)_contextRemoveLocalTrack:(id)sender;
- (void)_showCurrentArtistView;
- (void)_resetSortState;
- (void)_applyCurrentSort;
- (void)_updateNowPlayingDisplay;
- (void)_updateProgressDisplayForce:(BOOL)force;
- (void)_updateCoverArt;
- (void)_updateCoverPreviewWindow;
- (CGFloat)_previewSideForScreen;
- (void)_playlistsFinished:(G4ApiResult *)result;
- (void)_statusFinished:(G4ApiResult *)result;
- (void)_savePlaylistFinished:(G4ApiResult *)result;
- (void)_playlistTracksFinished:(G4ApiResult *)result;
- (void)_searchFinished:(G4ApiResult *)result;
- (void)_artistFinished:(G4ApiResult *)result;
- (void)_albumTracksFinished:(G4ApiResult *)result;
- (void)_coverFinished:(G4ApiResult *)result;
- (void)_loadSelectedPlaylistRefresh:(BOOL)refresh;
- (NSString *)_selectedSearchKind;
- (NSString *)_formatDuration:(id)durObj;
- (NSString *)_formatClockSeconds:(double)seconds negative:(BOOL)negative;
- (void)_broadcastPlaybackStateForce:(BOOL)force;
- (void)_handleDistributedCommandNote:(NSNotification *)note;
- (void)_handleDistributedPingNote:(NSNotification *)note;
@end

@implementation AppController

- (id)initWithApi:(G4Api *)api player:(G4Player *)player {
    return [self initWithApi:api player:player localPlaylistsPath:nil];
}

- (id)initWithApi:(G4Api *)api
           player:(G4Player *)player
localPlaylistsPath:(NSString *)localPlaylistsPath {
    self = [super init];
    if (self != nil) {
        _api = [api retain];
        _player = [player retain];
        [_player setDelegate:self];
        _localPlaylists = [[G4LocalPlaylistStore alloc] initWithFilePath:localPlaylistsPath];
        [_localPlaylists load];
        _playlistBuilder = [[G4PlaylistBuilder alloc] initWithApi:api delegate:self];
        _playlists = [[NSMutableArray alloc] init];
        _sidebarRows = [[NSMutableArray alloc] init];
        _tracks = [[NSMutableArray alloc] init];
        _albums = [[NSMutableArray alloc] init];
        _artists = [[NSMutableArray alloc] init];
        _searchResultsTracks = [[NSMutableArray alloc] init];
        _searchResultsAlbums = [[NSMutableArray alloc] init];
        _searchResultsArtists = [[NSMutableArray alloc] init];
        _searchResultsKind = [@"songs" copy];
        _lastSearchQuery = nil;
        _hasSearchResults = NO;
        _listMode = G4ListModeSongs;
        _viewingArtist = NO;
        _artistShowingAlbums = NO;
        _viewingOpenedAlbum = NO;
        _openedAlbumFromArtist = NO;
        _pendingAlbumFromArtist = NO;
        _pendingAlbumTitle = nil;
        _openedAlbumTitle = nil;
        _currentArtistID = nil;
        _currentArtistName = nil;
        _artistTracks = [[NSMutableArray alloc] init];
        _artistAlbums = [[NSMutableArray alloc] init];
        _viewingLocalPlaylistID = nil;
        _lastChatLocalPlaylistID = [[_localPlaylists lastChatPlaylistID] copy];
        _canSavePlaylists = NO;
        _accountName = nil;
        _savingPlaylist = NO;
        _savingLocalPlaylistID = nil;
        _savingRequestedCount = 0;
        _preserveStatusAfterReload = NO;
        _deferSidebarRefreshAfterEdit = NO;
        _testConfirmSaveResult = -1;
        _lastSaveDialogText = nil;
        _searchInFlight = NO;
        _sortColumnID = nil;
        _sortAscending = YES;
        _selectedPlaylistID = nil;
        _loadedCoverURL = nil;
        _currentRawCover = nil;
        _coverWindow = nil;
        _coverPreviewView = nil;
        _loadingPlaylists = NO;
        _loadingTracks = NO;
        _suppressSelectionLoad = NO;
        _refreshAfterPlaylists = NO;
        _ipcRegistered = NO;
        _playFirstOnNextSearch = NO;
        _lastBroadcastStateKey = nil;
        [self _rebuildSidebarRows];
    }
    return self;
}

- (void)dealloc {
    [self unregisterIPC];
    [_playlistBuilder setDelegate:nil];
    [_playlistBuilder cancel];
    [_playlistBuilder release];
    [_localPlaylists release];
    [_lastBroadcastStateKey release];
    [_player setDelegate:nil];
    [_player release];
    [_api release];
    [_playlists release];
    [_sidebarRows release];
    [_tracks release];
    [_albums release];
    [_artists release];
    [_searchResultsTracks release];
    [_searchResultsAlbums release];
    [_searchResultsArtists release];
    [_searchResultsKind release];
    [_lastSearchQuery release];
    [_pendingAlbumTitle release];
    [_openedAlbumTitle release];
    [_currentArtistID release];
    [_currentArtistName release];
    [_artistTracks release];
    [_artistAlbums release];
    [_viewingLocalPlaylistID release];
    [_lastChatLocalPlaylistID release];
    [_accountName release];
    [_savingLocalPlaylistID release];
    [_lastSaveDialogText release];
    [_sortColumnID release];
    [_selectedPlaylistID release];
    [_loadedCoverURL release];
    [_currentRawCover release];
    [_coverWindow release];
    [_window release];
    [super dealloc];
}

- (NSWindow *)window { return _window; }
- (NSWindow *)coverWindow { return _coverWindow; }
- (G4CoverView *)coverView { return _coverView; }
- (G4CoverView *)coverPreviewView { return _coverPreviewView; }
- (G4Api *)api { return _api; }
- (G4Player *)player { return _player; }
- (G4LocalPlaylistStore *)localPlaylists { return _localPlaylists; }
- (G4PlaylistBuilder *)playlistBuilder { return _playlistBuilder; }
- (NSArray *)playlists { return _playlists; }
- (NSArray *)sidebarRows { return _sidebarRows; }
- (NSArray *)tracks { return _tracks; }
- (NSArray *)albums { return _albums; }
- (NSArray *)artists { return _artists; }
- (G4ListMode)listMode { return _listMode; }
- (BOOL)showingAlbums { return (_listMode == G4ListModeAlbums); }
- (BOOL)viewingArtist { return _viewingArtist; }
- (BOOL)viewingOpenedAlbum { return _viewingOpenedAlbum; }
- (NSString *)viewingLocalPlaylistID { return _viewingLocalPlaylistID; }
- (NSString *)lastChatLocalPlaylistID { return _lastChatLocalPlaylistID; }
- (BOOL)hasSearchResults { return _hasSearchResults; }
- (NSString *)sortColumnID { return _sortColumnID; }
- (BOOL)sortAscending { return _sortAscending; }
- (NSSearchField *)searchField { return _searchField; }
- (NSSegmentedControl *)searchKindControl { return _searchKindControl; }
- (NSView *)leftPane { return _leftPane; }
- (NSBox *)buildBox { return _buildBox; }
- (NSProgressIndicator *)buildProgressBar { return _buildProgressBar; }
- (NSTextField *)buildDetailField { return _buildDetailField; }
- (NSView *)rightPane { return _rightPane; }
- (NSView *)rightHeaderBar { return _rightHeaderBar; }
- (NSButton *)rightBackButton { return _rightBackButton; }
- (NSTextField *)rightHeaderTitleField { return _rightHeaderTitleField; }
- (NSSegmentedControl *)artistTabControl { return _artistTabControl; }
- (NSButton *)saveToYouTubeButton { return _saveToYouTubeButton; }
- (BOOL)canSavePlaylists { return _canSavePlaylists; }
- (NSString *)accountName { return _accountName; }
- (BOOL)savingPlaylist { return _savingPlaylist; }
- (NSString *)lastSaveDialogText { return _lastSaveDialogText; }
- (G4SeekSlider *)progressSlider { return _progressSlider; }
- (NSSlider *)volumeSlider { return _volumeSlider; }
- (NSTableView *)playlistTable { return _playlistTable; }
- (NSTableView *)trackTable { return _trackTable; }

- (NSImage *)currentCoverImage {
    if (_coverView == nil) {
        return nil;
    }
    return [_coverView cachedImage];
}

- (NSString *)statusMessage {
    if (_statusField == nil) {
        return @"";
    }
    return [_statusField stringValue];
}

- (NSString *)elapsedText {
    if (_elapsedField == nil) {
        return @"";
    }
    return [_elapsedField stringValue];
}

- (NSString *)remainingText {
    if (_remainingField == nil) {
        return @"";
    }
    return [_remainingField stringValue];
}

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
    NSRect lpBounds;
    NSRect rpBounds;
    NSView *buildContent;
    NSRect bb;
    NSString *backLabel;
    NSSearchFieldCell *sfc;
    NSTableColumn *col;
    NSTextFieldCell *cell;
    CGFloat topHeight = 76.0;
    CGFloat bottomHeight = 24.0;
    CGFloat splitHeight;
    CGFloat leftWidth = 212.0;

    if (_window != nil) {
        return;
    }

    winRect = NSMakeRect(120.0, 120.0, 760.0, 520.0);
    styleMask = NSTitledWindowMask
        | NSClosableWindowMask
        | NSMiniaturizableWindowMask
        | NSResizableWindowMask
        | NSTexturedBackgroundWindowMask;

    _window = [[NSWindow alloc] initWithContentRect:winRect
                                          styleMask:styleMask
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    [_window setTitle:@"G4 Music"];
    [_window setMinSize:NSMakeSize(640.0, 400.0)];
    [_window setReleasedWhenClosed:NO];
    [_window setDelegate:(id)self];
    [_window center];

    content = [_window contentView];
    cb = [content bounds];
    splitHeight = NSHeight(cb) - topHeight - bottomHeight;

    /* Top control bar */
    topBar = [[[NSView alloc] initWithFrame:
        NSMakeRect(0.0, NSHeight(cb) - topHeight, NSWidth(cb), topHeight)] autorelease];
    [topBar setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [content addSubview:topBar];

    _prevButton = [[[G4SymbolButton alloc] initWithFrame:
        NSMakeRect(12.0, 22.0, 34.0, 32.0)] autorelease];
    [_prevButton setSymbol:G4SymbolPrev];
    [_prevButton setTarget:self];
    [_prevButton setAction:@selector(previousClicked:)];
    [_prevButton setToolTip:@"Previous Song"];
    [topBar addSubview:_prevButton];

    _playButton = [[[G4SymbolButton alloc] initWithFrame:
        NSMakeRect(50.0, 22.0, 38.0, 32.0)] autorelease];
    [_playButton setSymbol:G4SymbolPlay];
    [_playButton setTarget:self];
    [_playButton setAction:@selector(playPauseClicked:)];
    [_playButton setToolTip:@"Play / Pause (Space)"];
    [topBar addSubview:_playButton];

    _nextButton = [[[G4SymbolButton alloc] initWithFrame:
        NSMakeRect(92.0, 22.0, 34.0, 32.0)] autorelease];
    [_nextButton setSymbol:G4SymbolNext];
    [_nextButton setTarget:self];
    [_nextButton setAction:@selector(nextClicked:)];
    [_nextButton setToolTip:@"Next Song"];
    [topBar addSubview:_nextButton];

    /* 64 x 64 square centre-cropped cover art, fills box edge-to-edge */
    _coverView = [[[G4CoverView alloc] initWithFrame:
        NSMakeRect(134.0, 6.0, 64.0, 64.0)] autorelease];
    [_coverView setDrawsBorder:YES];
    [_coverView setTarget:self];
    [_coverView setAction:@selector(coverClicked:)];
    [_coverView setToolTip:@"Click for large cover"];
    [_coverView setAutoresizingMask:NSViewMaxXMargin];
    [topBar addSubview:_coverView];

    /* Center LCD info + progress bar */
    lcdBox = [[[NSBox alloc] initWithFrame:
        NSMakeRect(206.0, 6.0, NSWidth(cb) - 322.0, 64.0)] autorelease];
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
    [_nowTitleField setStringValue:@"G4 Music"];
    [lcdContent addSubview:_nowTitleField];

    _nowSubField = [self _makeLabelWithFrame:
        NSMakeRect(6.0, NSHeight(lcdBounds) - 34.0, NSWidth(lcdBounds) - 12.0, 15.0)
                                        font:[NSFont systemFontOfSize:11.0]
                                       align:NSCenterTextAlignment];
    [_nowSubField setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_nowSubField setTextColor:[NSColor colorWithCalibratedWhite:0.25 alpha:1.0]];
    [_nowSubField setStringValue:@"Stopped"];
    [lcdContent addSubview:_nowSubField];

    _elapsedField = [self _makeLabelWithFrame:
        NSMakeRect(4.0, 1.0, 38.0, 15.0)
                                         font:[NSFont systemFontOfSize:10.0]
                                        align:NSRightTextAlignment];
    [_elapsedField setAutoresizingMask:(NSViewMaxXMargin | NSViewMaxYMargin)];
    [_elapsedField setTextColor:[NSColor colorWithCalibratedWhite:0.25 alpha:1.0]];
    [_elapsedField setStringValue:@"0:00"];
    [lcdContent addSubview:_elapsedField];

    _progressSlider = [[[G4SeekSlider alloc] initWithFrame:
        NSMakeRect(46.0, 1.0, NSWidth(lcdBounds) - 92.0, 16.0)] autorelease];
    [_progressSlider setMinValue:0.0];
    [_progressSlider setMaxValue:1.0];
    [_progressSlider setDoubleValue:0.0];
    [_progressSlider setContinuous:NO];
    [_progressSlider setEnabled:NO];
    [_progressSlider setRefusesFirstResponder:YES];
    if ([[_progressSlider cell] respondsToSelector:@selector(setControlSize:)]) {
        [[_progressSlider cell] setControlSize:NSSmallControlSize];
    }
    [_progressSlider setTarget:self];
    [_progressSlider setAction:@selector(progressSliderChanged:)];
    [_progressSlider setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    [lcdContent addSubview:_progressSlider];

    _remainingField = [self _makeLabelWithFrame:
        NSMakeRect(NSWidth(lcdBounds) - 42.0, 1.0, 38.0, 15.0)
                                           font:[NSFont systemFontOfSize:10.0]
                                          align:NSLeftTextAlignment];
    [_remainingField setAutoresizingMask:(NSViewMinXMargin | NSViewMaxYMargin)];
    [_remainingField setTextColor:[NSColor colorWithCalibratedWhite:0.25 alpha:1.0]];
    [_remainingField setStringValue:@"-0:00"];
    [lcdContent addSubview:_remainingField];

    /* Right volume slider */
    volLabel = [self _makeLabelWithFrame:
        NSMakeRect(NSWidth(cb) - 106.0, 44.0, 94.0, 14.0)
                                    font:[NSFont systemFontOfSize:10.0]
                                   align:NSCenterTextAlignment];
    [volLabel setAutoresizingMask:NSViewMinXMargin];
    [volLabel setTextColor:[NSColor colorWithCalibratedWhite:0.20 alpha:1.0]];
    [volLabel setStringValue:@"Volume"];
    [topBar addSubview:volLabel];

    _volumeSlider = [[[NSSlider alloc] initWithFrame:
        NSMakeRect(NSWidth(cb) - 106.0, 22.0, 94.0, 18.0)] autorelease];
    [_volumeSlider setMinValue:0.0];
    [_volumeSlider setMaxValue:1.0];
    [_volumeSlider setFloatValue:[_player volume]];
    [_volumeSlider setContinuous:YES];
    [_volumeSlider setRefusesFirstResponder:YES];
    if ([[_volumeSlider cell] respondsToSelector:@selector(setControlSize:)]) {
        [[_volumeSlider cell] setControlSize:NSSmallControlSize];
    }
    [_volumeSlider setTarget:self];
    [_volumeSlider setAction:@selector(volumeSliderChanged:)];
    [_volumeSlider setAutoresizingMask:NSViewMinXMargin];
    [_volumeSlider setToolTip:@"Volume"];
    [topBar addSubview:_volumeSlider];

    /* Middle split view: search + playlists on left, songs/albums on right */
    _splitView = [[[NSSplitView alloc] initWithFrame:
        NSMakeRect(8.0, bottomHeight, NSWidth(cb) - 16.0, splitHeight)] autorelease];
    [_splitView setVertical:YES];
    [_splitView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [_splitView setDelegate:(id)self];
    [content addSubview:_splitView];

    /* Left pane (kept >= 212 px via NSSplitView delegate) */
    _leftPane = [[[NSView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, leftWidth, splitHeight)] autorelease];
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
            [sfc setPlaceholderString:@"Search YouTube Music"];
        }
    }
    [_searchField setTarget:self];
    [_searchField setAction:@selector(searchSubmitted:)];
    [_leftPane addSubview:_searchField];

    _searchKindControl = [[[NSSegmentedControl alloc] initWithFrame:
        NSMakeRect(2.0, NSHeight(lpBounds) - 50.0, NSWidth(lpBounds) - 4.0, 21.0)] autorelease];
    [_searchKindControl setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_searchKindControl setSegmentCount:3];
    [_searchKindControl setLabel:@"Songs" forSegment:0];
    [_searchKindControl setLabel:@"Albums" forSegment:1];
    [_searchKindControl setLabel:@"Artists" forSegment:2];
    [_searchKindControl setWidth:62.0 forSegment:0];
    [_searchKindControl setWidth:64.0 forSegment:1];
    [_searchKindControl setWidth:62.0 forSegment:2];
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

    _leftScroll = [[[NSScrollView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(lpBounds), NSHeight(lpBounds) - 56.0)] autorelease];
    [_leftScroll setHasVerticalScroller:YES];
    [_leftScroll setHasHorizontalScroller:NO];
    [_leftScroll setAutohidesScrollers:YES];
    [_leftScroll setBorderType:NSBezelBorder];
    [_leftScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    _playlistTable = [[[G4TableView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(lpBounds) - 2.0, NSHeight(lpBounds) - 56.0)] autorelease];
    [_playlistTable setAllowsMultipleSelection:NO];
    [_playlistTable setAllowsEmptySelection:YES];
    [_playlistTable setAllowsColumnReordering:NO];
    [_playlistTable setAllowsColumnSelection:NO];
    [_playlistTable setRowHeight:20.0];
    [_playlistTable setUsesAlternatingRowBackgroundColors:NO];
    [_playlistTable setColumnAutoresizingStyle:NSTableViewUniformColumnAutoresizingStyle];
    [_playlistTable setFocusRingType:NSFocusRingTypeNone];

    col = [[[NSTableColumn alloc] initWithIdentifier:@"title"] autorelease];
    [[col headerCell] setStringValue:@"Playlists"];
    [col setWidth:198.0];
    [col setMinWidth:110.0];
    [col setEditable:YES];
    [col setResizingMask:NSTableColumnAutoresizingMask];
    cell = [col dataCell];
    if (cell != nil) {
        [cell setFont:[NSFont systemFontOfSize:12.0]];
        if ([cell respondsToSelector:@selector(setLineBreakMode:)]) {
            [cell setLineBreakMode:NSLineBreakByTruncatingTail];
        }
    }
    [_playlistTable addTableColumn:col];
    [_playlistTable setDataSource:(id)self];
    [_playlistTable setDelegate:(id)self];
    [_playlistTable setTarget:self];
    [_playlistTable setAction:@selector(playlistClicked:)];
    [_leftScroll setDocumentView:_playlistTable];
    [_leftPane addSubview:_leftScroll];

    /* Progress box below sidebar (visible only while building a playlist) */
    _buildBox = [[[NSBox alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(lpBounds), 84.0)] autorelease];
    [_buildBox setTitlePosition:NSNoTitle];
    [_buildBox setBorderType:NSBezelBorder];
    [_buildBox setContentViewMargins:NSMakeSize(4.0, 3.0)];
    [_buildBox setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    [_buildBox setHidden:YES];

    buildContent = [_buildBox contentView];
    bb = [buildContent bounds];

    _buildTitleField = [self _makeLabelWithFrame:
        NSMakeRect(4.0, NSHeight(bb) - 17.0, NSWidth(bb) - 8.0, 15.0)
                                            font:[NSFont boldSystemFontOfSize:11.0]
                                           align:NSLeftTextAlignment];
    [_buildTitleField setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_buildTitleField setTextColor:[NSColor colorWithCalibratedWhite:0.12 alpha:1.0]];
    [buildContent addSubview:_buildTitleField];

    _buildProgressBar = [[[NSProgressIndicator alloc] initWithFrame:
        NSMakeRect(4.0, NSHeight(bb) - 32.0, NSWidth(bb) - 8.0, 12.0)] autorelease];
    [_buildProgressBar setIndeterminate:NO];
    [_buildProgressBar setStyle:NSProgressIndicatorBarStyle];
    [_buildProgressBar setControlSize:NSSmallControlSize];
    [_buildProgressBar setDisplayedWhenStopped:YES];
    [_buildProgressBar setMinValue:0.0];
    [_buildProgressBar setMaxValue:1.0];
    [_buildProgressBar setDoubleValue:0.0];
    [_buildProgressBar setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [buildContent addSubview:_buildProgressBar];

    _buildDetailField = [self _makeLabelWithFrame:
        NSMakeRect(4.0, 24.0, NSWidth(bb) - 8.0, 14.0)
                                             font:[NSFont systemFontOfSize:10.0]
                                            align:NSLeftTextAlignment];
    [_buildDetailField setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    [_buildDetailField setTextColor:[NSColor colorWithCalibratedWhite:0.25 alpha:1.0]];
    [buildContent addSubview:_buildDetailField];

    _buildCancelButton = [[[NSButton alloc] initWithFrame:
        NSMakeRect(NSWidth(bb) - 66.0, 2.0, 62.0, 20.0)] autorelease];
    [_buildCancelButton setTitle:@"Cancel"];
    [_buildCancelButton setButtonType:NSMomentaryPushInButton];
    [_buildCancelButton setBezelStyle:NSTexturedSquareBezelStyle];
    [_buildCancelButton setFont:[NSFont systemFontOfSize:10.0]];
    [_buildCancelButton setRefusesFirstResponder:YES];
    [_buildCancelButton setAutoresizingMask:(NSViewMinXMargin | NSViewMaxYMargin)];
    [_buildCancelButton setTarget:self];
    [_buildCancelButton setAction:@selector(cancelPlaylistBuild:)];
    [buildContent addSubview:_buildCancelButton];

    [_leftPane addSubview:_buildBox];
    [_splitView addSubview:_leftPane];

    /* Right pane: optional 26 px header bar + Tracks / Albums / Artists table */
    _rightPane = [[[NSView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(cb) - leftWidth - 24.0, splitHeight)] autorelease];
    [_rightPane setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    rpBounds = [_rightPane bounds];

    _rightHeaderBar = [[[NSView alloc] initWithFrame:
        NSMakeRect(0.0, NSHeight(rpBounds) - 26.0, NSWidth(rpBounds), 26.0)] autorelease];
    [_rightHeaderBar setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [_rightHeaderBar setHidden:YES];

    backLabel = [NSString stringWithUTF8String:"\xE2\x80\xB9 Back"];
    _rightBackButton = [[[NSButton alloc] initWithFrame:
        NSMakeRect(0.0, 2.0, 62.0, 22.0)] autorelease];
    [_rightBackButton setTitle:backLabel];
    [_rightBackButton setButtonType:NSMomentaryPushInButton];
    [_rightBackButton setBezelStyle:NSTexturedSquareBezelStyle];
    [_rightBackButton setFont:[NSFont systemFontOfSize:11.0]];
    [_rightBackButton setRefusesFirstResponder:YES];
    [_rightBackButton setAutoresizingMask:NSViewMaxXMargin];
    [_rightBackButton setTarget:self];
    [_rightBackButton setAction:@selector(rightBackClicked:)];
    [_rightHeaderBar addSubview:_rightBackButton];

    _artistTabControl = [[[NSSegmentedControl alloc] initWithFrame:
        NSMakeRect(NSWidth(rpBounds) - 152.0, 2.0, 152.0, 21.0)] autorelease];
    [_artistTabControl setAutoresizingMask:NSViewMinXMargin];
    [_artistTabControl setSegmentCount:2];
    [_artistTabControl setLabel:@"Top Songs" forSegment:0];
    [_artistTabControl setLabel:@"Albums" forSegment:1];
    [_artistTabControl setWidth:76.0 forSegment:0];
    [_artistTabControl setWidth:60.0 forSegment:1];
    if ([[_artistTabControl cell] respondsToSelector:@selector(setTrackingMode:)]) {
        [[_artistTabControl cell] setTrackingMode:NSSegmentSwitchTrackingSelectOne];
    }
    if ([[_artistTabControl cell] respondsToSelector:@selector(setControlSize:)]) {
        [[_artistTabControl cell] setControlSize:NSSmallControlSize];
    }
    [_artistTabControl setFont:[NSFont systemFontOfSize:11.0]];
    [_artistTabControl setSelectedSegment:0];
    [_artistTabControl setRefusesFirstResponder:YES];
    [_artistTabControl setTarget:self];
    [_artistTabControl setAction:@selector(artistTabChanged:)];
    [_rightHeaderBar addSubview:_artistTabControl];

    _saveToYouTubeButton = [[[NSButton alloc] initWithFrame:
        NSMakeRect(NSWidth(rpBounds) - 172.0, 2.0, 172.0, 22.0)] autorelease];
    [_saveToYouTubeButton setTitle:@"Save to YouTube Music..."];
    [_saveToYouTubeButton setButtonType:NSMomentaryPushInButton];
    [_saveToYouTubeButton setBezelStyle:NSTexturedSquareBezelStyle];
    [_saveToYouTubeButton setFont:[NSFont systemFontOfSize:11.0]];
    [_saveToYouTubeButton setRefusesFirstResponder:YES];
    [_saveToYouTubeButton setAutoresizingMask:NSViewMinXMargin];
    [_saveToYouTubeButton setTarget:self];
    [_saveToYouTubeButton setAction:@selector(saveToYouTubeClicked:)];
    [_saveToYouTubeButton setHidden:YES];
    [_saveToYouTubeButton setEnabled:NO];
    [_rightHeaderBar addSubview:_saveToYouTubeButton];

    _rightHeaderTitleField = [self _makeLabelWithFrame:
        NSMakeRect(70.0, 5.0, NSWidth(rpBounds) - 228.0, 16.0)
                                                  font:[NSFont boldSystemFontOfSize:12.0]
                                                 align:NSLeftTextAlignment];
    [_rightHeaderTitleField setAutoresizingMask:NSViewWidthSizable];
    [_rightHeaderTitleField setTextColor:[NSColor colorWithCalibratedWhite:0.12 alpha:1.0]];
    [_rightHeaderBar addSubview:_rightHeaderTitleField];
    [_rightPane addSubview:_rightHeaderBar];

    _rightScroll = [[[NSScrollView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(rpBounds), NSHeight(rpBounds))] autorelease];
    [_rightScroll setHasVerticalScroller:YES];
    [_rightScroll setHasHorizontalScroller:NO];
    [_rightScroll setAutohidesScrollers:YES];
    [_rightScroll setBorderType:NSBezelBorder];
    [_rightScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    _trackTable = [[[G4TableView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(rpBounds) - 2.0, NSHeight(rpBounds))] autorelease];
    [_trackTable setAllowsMultipleSelection:NO];
    [_trackTable setAllowsEmptySelection:YES];
    [_trackTable setAllowsColumnReordering:NO];
    [_trackTable setAllowsColumnSelection:NO];
    [_trackTable setRowHeight:19.0];
    [_trackTable setUsesAlternatingRowBackgroundColors:YES];
    [_trackTable setColumnAutoresizingStyle:NSTableViewUniformColumnAutoresizingStyle];
    [_trackTable setFocusRingType:NSFocusRingTypeNone];

    col = [[[NSTableColumn alloc] initWithIdentifier:@"mark"] autorelease];
    [[col headerCell] setStringValue:@""];
    [col setWidth:22.0];
    [col setMinWidth:22.0];
    [col setMaxWidth:24.0];
    [col setEditable:NO];
    [col setResizingMask:NSTableColumnNoResizing];
    cell = [col dataCell];
    if (cell != nil) {
        [cell setAlignment:NSCenterTextAlignment];
        [cell setFont:[NSFont systemFontOfSize:11.0]];
    }
    [_trackTable addTableColumn:col];

    col = [[[NSTableColumn alloc] initWithIdentifier:@"title"] autorelease];
    [[col headerCell] setStringValue:@"Title"];
    [col setWidth:162.0];
    [col setMinWidth:85.0];
    [col setEditable:NO];
    [col setResizingMask:(NSTableColumnAutoresizingMask | NSTableColumnUserResizingMask)];
    cell = [col dataCell];
    if (cell != nil) {
        [cell setFont:[NSFont systemFontOfSize:12.0]];
        if ([cell respondsToSelector:@selector(setLineBreakMode:)]) {
            [cell setLineBreakMode:NSLineBreakByTruncatingTail];
        }
    }
    [_trackTable addTableColumn:col];

    col = [[[NSTableColumn alloc] initWithIdentifier:@"artist"] autorelease];
    [[col headerCell] setStringValue:@"Artist"];
    [col setWidth:112.0];
    [col setMinWidth:60.0];
    [col setEditable:NO];
    [col setResizingMask:(NSTableColumnAutoresizingMask | NSTableColumnUserResizingMask)];
    cell = [col dataCell];
    if (cell != nil) {
        [cell setFont:[NSFont systemFontOfSize:12.0]];
        if ([cell respondsToSelector:@selector(setLineBreakMode:)]) {
            [cell setLineBreakMode:NSLineBreakByTruncatingTail];
        }
    }
    [_trackTable addTableColumn:col];

    col = [[[NSTableColumn alloc] initWithIdentifier:@"album"] autorelease];
    [[col headerCell] setStringValue:@"Album"];
    [col setWidth:92.0];
    [col setMinWidth:50.0];
    [col setEditable:NO];
    [col setResizingMask:(NSTableColumnAutoresizingMask | NSTableColumnUserResizingMask)];
    cell = [col dataCell];
    if (cell != nil) {
        [cell setFont:[NSFont systemFontOfSize:12.0]];
        if ([cell respondsToSelector:@selector(setLineBreakMode:)]) {
            [cell setLineBreakMode:NSLineBreakByTruncatingTail];
        }
    }
    [_trackTable addTableColumn:col];

    col = [[[NSTableColumn alloc] initWithIdentifier:@"duration"] autorelease];
    [[col headerCell] setStringValue:@"Time"];
    [col setWidth:48.0];
    [col setMinWidth:40.0];
    [col setMaxWidth:60.0];
    [col setEditable:NO];
    [col setResizingMask:NSTableColumnNoResizing];
    cell = [col dataCell];
    if (cell != nil) {
        [cell setAlignment:NSRightTextAlignment];
        [cell setFont:[NSFont systemFontOfSize:11.0]];
    }
    [_trackTable addTableColumn:col];

    [_trackTable setDataSource:(id)self];
    [_trackTable setDelegate:(id)self];
    [_trackTable setTarget:self];
    [_trackTable setDoubleAction:@selector(trackDoubleClicked:)];
    [_rightScroll setDocumentView:_trackTable];
    [_rightPane addSubview:_rightScroll];
    [_splitView addSubview:_rightPane];
    [_splitView adjustSubviews];
    [self _layoutLeftPane];
    [self _layoutRightPane];

    /* Bottom status line */
    _statusField = [self _makeLabelWithFrame:
        NSMakeRect(12.0, 4.0, NSWidth(cb) - 24.0, 16.0)
                                        font:[NSFont systemFontOfSize:11.0]
                                       align:NSLeftTextAlignment];
    [_statusField setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    [_statusField setStringValue:@"Connecting to Pi..."];
    [content addSubview:_statusField];
}

- (void)buildMenus {
    NSMenu *mainMenu;
    NSMenuItem *appItem;
    NSMenu *appMenu;
    NSMenuItem *editItem;
    NSMenu *editMenu;
    NSMenuItem *libItem;
    NSMenu *libMenu;
    NSMenuItem *plItem;
    NSMenu *plMenu;
    NSMenuItem *ctrlItem;
    NSMenu *ctrlMenu;
    NSMenuItem *mi;
    SEL appleMenuSel;
    unichar leftArrow;
    unichar rightArrow;
    NSString *leftKey;
    NSString *rightKey;

    mainMenu = [[[NSMenu alloc] initWithTitle:@"MainMenu"] autorelease];

    /* Application menu */
    /* Both titles stay empty: Tiger writes the app's name itself, and a
     * titled item here shows up as a blank slot next to the Apple menu. */
    appItem = [[[NSMenuItem alloc] initWithTitle:@""
                                          action:NULL
                                   keyEquivalent:@""] autorelease];
    appMenu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [appMenu addItemWithTitle:@"About G4 Music"
                       action:@selector(orderFrontStandardAboutPanel:)
                keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Hide G4 Music"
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
    [appMenu addItemWithTitle:@"Quit G4 Music"
                       action:@selector(terminate:)
                keyEquivalent:@"q"];
    [appItem setSubmenu:appMenu];
    [mainMenu addItem:appItem];

    /* Edit menu (standard clipboard shortcuts + Find Cmd-F) */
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

    /* Library menu */
    libItem = [[[NSMenuItem alloc] initWithTitle:@"Library"
                                          action:NULL
                                   keyEquivalent:@""] autorelease];
    libMenu = [[[NSMenu alloc] initWithTitle:@"Library"] autorelease];
    mi = [libMenu addItemWithTitle:@"Reload"
                            action:@selector(reloadLibrary:)
                     keyEquivalent:@"r"];
    [mi setTarget:self];
    [libMenu addItem:[NSMenuItem separatorItem]];
    [libMenu addItemWithTitle:@"Close Window"
                       action:@selector(performClose:)
                keyEquivalent:@"w"];
    [libItem setSubmenu:libMenu];
    [mainMenu addItem:libItem];

    /* Playlist menu (local playlists on this iMac) */
    plItem = [[[NSMenuItem alloc] initWithTitle:@"Playlist"
                                        action:NULL
                                 keyEquivalent:@""] autorelease];
    plMenu = [[[NSMenu alloc] initWithTitle:@"Playlist"] autorelease];
    mi = [plMenu addItemWithTitle:@"Rename Playlist"
                           action:@selector(renameSelectedLocalPlaylist:)
                    keyEquivalent:@""];
    [mi setTarget:self];
    mi = [plMenu addItemWithTitle:@"Delete Playlist..."
                           action:@selector(deleteSelectedLocalPlaylist:)
                    keyEquivalent:@""];
    [mi setTarget:self];
    [plMenu addItem:[NSMenuItem separatorItem]];
    mi = [plMenu addItemWithTitle:@"Remove Song"
                           action:@selector(removeSelectedSongFromLocalPlaylist:)
                    keyEquivalent:@""];
    [mi setTarget:self];
    [plItem setSubmenu:plMenu];
    [mainMenu addItem:plItem];

    /* Controls menu (Space handled via sendEvent:, not a menu shortcut) */
    ctrlItem = [[[NSMenuItem alloc] initWithTitle:@"Controls"
                                           action:NULL
                                    keyEquivalent:@""] autorelease];
    ctrlMenu = [[[NSMenu alloc] initWithTitle:@"Controls"] autorelease];
    mi = [ctrlMenu addItemWithTitle:@"Play / Pause"
                             action:@selector(playPauseClicked:)
                      keyEquivalent:@""];
    [mi setTarget:self];

    leftArrow = NSLeftArrowFunctionKey;
    leftKey = [NSString stringWithCharacters:&leftArrow length:1];
    mi = [ctrlMenu addItemWithTitle:@"Previous Song"
                             action:@selector(previousClicked:)
                      keyEquivalent:leftKey];
    [mi setKeyEquivalentModifierMask:NSCommandKeyMask];
    [mi setTarget:self];

    rightArrow = NSRightArrowFunctionKey;
    rightKey = [NSString stringWithCharacters:&rightArrow length:1];
    mi = [ctrlMenu addItemWithTitle:@"Next Song"
                             action:@selector(nextClicked:)
                      keyEquivalent:rightKey];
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
    [NSApp activateIgnoringOtherApps:YES];
    [self registerIPC];
    [self loadInitialPlaylists];
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
    SEL act = [menuItem action];

    if (act == @selector(renameSelectedLocalPlaylist:)
        || act == @selector(deleteSelectedLocalPlaylist:)) {
        NSInteger row = (_playlistTable != nil ? [_playlistTable selectedRow] : -1);
        NSDictionary *entry = [self _sidebarRowAtIndex:row];
        return (entry != nil && [[entry objectForKey:@"kind"] isEqualToString:@"local"]);
    }
    if (act == @selector(removeSelectedSongFromLocalPlaylist:)) {
        NSInteger row = (_trackTable != nil ? [_trackTable selectedRow] : -1);
        return (_viewingLocalPlaylistID != nil
                && _listMode == G4ListModeSongs
                && row >= 0
                && row < (NSInteger)[_tracks count]);
    }
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    [_playlistBuilder cancel];
    [self unregisterIPC];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)theApplication
                    hasVisibleWindows:(BOOL)flag {
    (void)theApplication;
    (void)flag;
    if (_window != nil && ![_window isVisible]) {
        [_window makeKeyAndOrderFront:nil];
    }
    return YES;
}

- (void)windowWillClose:(NSNotification *)note {
    if ([note object] == _coverWindow && _coverPreviewView != nil) {
        [_coverPreviewView setSourceImage:nil];
    }
}

- (void)loadInitialPlaylists {
    _loadingPlaylists = YES;
    _refreshAfterPlaylists = NO;
    [self _setStatus:@"Loading playlists..." isError:NO];
    G4LogWrite(@"load_playlists refresh=0");
    [_api fetchPlaylistsRefresh:NO
                         target:self
                         action:@selector(_playlistsFinished:)];
}

- (void)reloadLibrary:(id)sender {
    (void)sender;
    _loadingPlaylists = YES;
    _refreshAfterPlaylists = YES;
    [self _setStatus:@"Reloading library..." isError:NO];
    G4LogWrite(@"load_playlists refresh=1");
    [_api fetchPlaylistsRefresh:YES
                         target:self
                         action:@selector(_playlistsFinished:)];
}

- (void)focusSearch:(id)sender {
    (void)sender;
    if (_window != nil && _searchField != nil) {
        [_window makeKeyAndOrderFront:nil];
        [_window makeFirstResponder:_searchField];
        [_searchField selectText:nil];
    }
}

- (NSString *)_selectedSearchKind {
    NSInteger seg = (_searchKindControl != nil ? [_searchKindControl selectedSegment] : 0);
    if (seg == 1) {
        return @"albums";
    }
    if (seg == 2) {
        return @"artists";
    }
    return @"songs";
}

- (void)searchSubmitted:(id)sender {
    NSString *q;

    (void)sender;
    q = (_searchField != nil ? [_searchField stringValue] : @"");
    q = [q stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([q length] == 0) {
        return;
    }
    [self performSearchQuery:q kind:[self _selectedSearchKind]];
}

- (void)searchKindChanged:(id)sender {
    NSString *q;

    (void)sender;
    q = (_searchField != nil ? [_searchField stringValue] : @"");
    q = [q stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([q length] > 0 && _hasSearchResults) {
        [self performSearchQuery:q kind:[self _selectedSearchKind]];
    }
}

- (void)performSearchQuery:(NSString *)query kind:(NSString *)kind {
    NSString *useKind;

    if (query == nil || [query length] == 0) {
        return;
    }
    useKind = (kind != nil && [kind length] > 0) ? kind : @"songs";
    _playFirstOnNextSearch = NO;
    [_lastSearchQuery release];
    _lastSearchQuery = [query copy];
    _searchInFlight = YES;
    _loadingTracks = YES;
    [self _setStatus:@"Searching..." isError:NO];
    /* Never log search query text */
    G4LogWrite(@"search kind=%@ len=%ld", useKind, (long)[query length]);
    [_api searchWithQuery:query
                     kind:useKind
                   target:self
                   action:@selector(_searchFinished:)];
}

- (void)_searchFinished:(G4ApiResult *)result {
    NSDictionary *plist;
    NSString *kind;
    BOOL shouldAutoPlay = _playFirstOnNextSearch;

    _searchInFlight = NO;
    _loadingTracks = NO;
    _playFirstOnNextSearch = NO;
    if (![result ok]) {
        G4LogWrite(@"search_error kind=%@ code=%@ http=%ld",
            ([result contextID] != nil ? [result contextID] : @"songs"),
            ([result errorCode] != nil ? [result errorCode] : @"unknown"),
            (long)[result httpStatus]);
        [self _setStatus:[result errorMessage] isError:YES];
        return;
    }

    plist = [result plist];
    kind = [plist objectForKey:@"kind"];
    if (kind == nil || [kind length] == 0) {
        kind = [result contextID];
    }
    if (kind == nil || [kind length] == 0) {
        kind = @"songs";
    }

    [_searchResultsKind release];
    _searchResultsKind = [kind copy];
    [_searchResultsTracks removeAllObjects];
    [_searchResultsAlbums removeAllObjects];
    [_searchResultsArtists removeAllObjects];

    if ([kind isEqualToString:@"albums"]) {
        NSArray *list = [plist objectForKey:@"albums"];
        if (list != nil && [list isKindOfClass:[NSArray class]]) {
            [_searchResultsAlbums addObjectsFromArray:list];
        }
        G4LogWrite(@"search_loaded kind=albums count=%ld",
            (long)[_searchResultsAlbums count]);
    } else if ([kind isEqualToString:@"artists"]) {
        NSArray *list = [plist objectForKey:@"artists"];
        if (list != nil && [list isKindOfClass:[NSArray class]]) {
            [_searchResultsArtists addObjectsFromArray:list];
        }
        G4LogWrite(@"search_loaded kind=artists count=%ld",
            (long)[_searchResultsArtists count]);
    } else {
        NSArray *list = [plist objectForKey:@"tracks"];
        if (list != nil && [list isKindOfClass:[NSArray class]]) {
            [_searchResultsTracks addObjectsFromArray:list];
        }
        G4LogWrite(@"search_loaded kind=%@ count=%ld",
            kind, (long)[_searchResultsTracks count]);
    }

    _hasSearchResults = YES;
    _viewingArtist = NO;
    _viewingOpenedAlbum = NO;
    _openedAlbumFromArtist = NO;
    [_viewingLocalPlaylistID release];
    _viewingLocalPlaylistID = nil;
    if ([self _isEditingPlaylistName]) {
        _deferSidebarRefreshAfterEdit = YES;
    } else {
        [self _rebuildSidebarRows];
        [_playlistTable reloadData];
        _suppressSelectionLoad = YES;
        [_playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0]
                    byExtendingSelection:NO];
        _suppressSelectionLoad = NO;
    }
    [self showSearchResults];

    if (shouldAutoPlay && _listMode == G4ListModeSongs && [_tracks count] > 0) {
        NSUInteger i;
        NSInteger playIdx = 0;
        for (i = 0; i < [_tracks count]; i++) {
            NSDictionary *t = [_tracks objectAtIndex:i];
            NSNumber *pl = [t objectForKey:@"playable"];
            if (pl == nil || [pl boolValue]) {
                playIdx = (NSInteger)i;
                break;
            }
        }
        [_player playTracks:_tracks startingAtIndex:playIdx];
    }
}

- (void)showSearchResults {
    if (!_hasSearchResults) {
        return;
    }
    [_api invalidatePendingListRequests];
    _searchInFlight = NO;
    _playFirstOnNextSearch = NO;
    _viewingArtist = NO;
    _viewingOpenedAlbum = NO;
    _openedAlbumFromArtist = NO;
    [_viewingLocalPlaylistID release];
    _viewingLocalPlaylistID = nil;
    [self _resetSortState];
    if ([_searchResultsKind isEqualToString:@"albums"]) {
        [_albums removeAllObjects];
        [_albums addObjectsFromArray:_searchResultsAlbums];
        [self _setListMode:G4ListModeAlbums];
        [self _updateRightHeaderBar];
        [_trackTable reloadData];
        [self _setStatus:[NSString stringWithFormat:@"%ld albums (double-click to open)",
            (long)[_albums count]] isError:NO];
    } else if ([_searchResultsKind isEqualToString:@"artists"]) {
        [_artists removeAllObjects];
        [_artists addObjectsFromArray:_searchResultsArtists];
        [self _setListMode:G4ListModeArtists];
        [self _updateRightHeaderBar];
        [_trackTable reloadData];
        [self _setStatus:[NSString stringWithFormat:@"%ld artists (double-click to open)",
            (long)[_artists count]] isError:NO];
    } else {
        [_tracks removeAllObjects];
        [_tracks addObjectsFromArray:_searchResultsTracks];
        [self _setListMode:G4ListModeSongs];
        [self _updateRightHeaderBar];
        [_trackTable reloadData];
        [self _setStatus:[NSString stringWithFormat:@"%ld results",
            (long)[_tracks count]] isError:NO];
    }
}

- (void)openArtistAtRow:(NSInteger)row {
    NSDictionary *artist;
    NSString *artistID;

    if (_listMode != G4ListModeArtists || row < 0 || row >= (NSInteger)[_artists count]) {
        return;
    }
    artist = [_artists objectAtIndex:(NSUInteger)row];
    artistID = [artist objectForKey:@"id"];
    if (artistID == nil || [artistID length] == 0) {
        return;
    }
    _searchInFlight = NO;
    _playFirstOnNextSearch = NO;
    _loadingTracks = YES;
    [self _setStatus:@"Loading artist..." isError:NO];
    G4LogWrite(@"open_artist id=%@", artistID);
    [_api fetchArtistWithID:artistID
                     target:self
                     action:@selector(_artistFinished:)];
}

- (void)_artistFinished:(G4ApiResult *)result {
    NSDictionary *plist;
    NSString *aid;
    NSString *name;
    NSArray *trackList;
    NSArray *albumList;

    _loadingTracks = NO;
    if (![result ok]) {
        G4LogWrite(@"artist_error id=%@ code=%@ http=%ld",
            ([result contextID] != nil ? [result contextID] : @"none"),
            ([result errorCode] != nil ? [result errorCode] : @"unknown"),
            (long)[result httpStatus]);
        [self _setStatus:[result errorMessage] isError:YES];
        return;
    }

    plist = [result plist];
    aid = [plist objectForKey:@"id"];
    if (aid == nil || [aid length] == 0) {
        aid = [result contextID];
    }
    name = [plist objectForKey:@"name"];
    if (name == nil || [name length] == 0) {
        name = (aid != nil ? aid : @"Artist");
    }
    [_currentArtistID release];
    _currentArtistID = [aid copy];
    [_currentArtistName release];
    _currentArtistName = [name copy];

    [_artistTracks removeAllObjects];
    trackList = [plist objectForKey:@"tracks"];
    if (trackList != nil && [trackList isKindOfClass:[NSArray class]]) {
        [_artistTracks addObjectsFromArray:trackList];
    }
    [_artistAlbums removeAllObjects];
    albumList = [plist objectForKey:@"albums"];
    if (albumList != nil && [albumList isKindOfClass:[NSArray class]]) {
        [_artistAlbums addObjectsFromArray:albumList];
    }

    _viewingArtist = YES;
    _artistShowingAlbums = NO;
    _viewingOpenedAlbum = NO;
    _openedAlbumFromArtist = NO;
    [_viewingLocalPlaylistID release];
    _viewingLocalPlaylistID = nil;

    G4LogWrite(@"artist_loaded id=%@ tracks=%ld albums=%ld",
        (aid != nil ? aid : @"none"),
        (long)[_artistTracks count],
        (long)[_artistAlbums count]);
    [self _showCurrentArtistView];
}

- (void)_showCurrentArtistView {
    [self _resetSortState];
    if (_artistShowingAlbums) {
        [_albums removeAllObjects];
        [_albums addObjectsFromArray:_artistAlbums];
        [self _setListMode:G4ListModeAlbums];
        [self _updateRightHeaderBar];
        [_trackTable reloadData];
        [self _setStatus:[NSString stringWithFormat:@"%ld albums (double-click to open)",
            (long)[_albums count]] isError:NO];
    } else {
        [_tracks removeAllObjects];
        [_tracks addObjectsFromArray:_artistTracks];
        [self _setListMode:G4ListModeSongs];
        [self _updateRightHeaderBar];
        [_trackTable reloadData];
        [self _setStatus:[NSString stringWithFormat:@"%ld top songs",
            (long)[_tracks count]] isError:NO];
    }
}

- (void)artistTabChanged:(id)sender {
    NSInteger seg;

    (void)sender;
    if (!_viewingArtist || _artistTabControl == nil) {
        return;
    }
    [_api invalidatePendingListRequests];
    _loadingTracks = NO;
    seg = [_artistTabControl selectedSegment];
    _artistShowingAlbums = (seg == 1);
    [self _showCurrentArtistView];
}

- (void)rightBackClicked:(id)sender {
    (void)sender;
    [_api invalidatePendingListRequests];
    _loadingTracks = NO;
    if (_viewingOpenedAlbum) {
        if (_openedAlbumFromArtist && _currentArtistID != nil) {
            _viewingOpenedAlbum = NO;
            _openedAlbumFromArtist = NO;
            _viewingArtist = YES;
            _artistShowingAlbums = YES;
            [self _showCurrentArtistView];
            return;
        }
        [self showSearchResults];
        return;
    }
    if (_viewingArtist) {
        [self showSearchResults];
    }
}

- (void)openAlbumAtRow:(NSInteger)row {
    NSDictionary *album;
    NSString *albumID;
    NSString *albumTitle;

    if (_listMode != G4ListModeAlbums || row < 0 || row >= (NSInteger)[_albums count]) {
        return;
    }
    album = [_albums objectAtIndex:(NSUInteger)row];
    albumID = [album objectForKey:@"id"];
    if (albumID == nil || [albumID length] == 0) {
        return;
    }
    albumTitle = [album objectForKey:@"title"];
    [_pendingAlbumTitle release];
    _pendingAlbumTitle = (albumTitle != nil ? [albumTitle copy] : nil);
    _pendingAlbumFromArtist = _viewingArtist;
    _searchInFlight = NO;
    _playFirstOnNextSearch = NO;
    _loadingTracks = YES;
    [self _setStatus:@"Loading album..." isError:NO];
    G4LogWrite(@"open_album id=%@", albumID);
    [_api fetchPlaylistWithID:albumID
                      refresh:NO
                       target:self
                       action:@selector(_albumTracksFinished:)];
}

- (void)_albumTracksFinished:(G4ApiResult *)result {
    NSArray *list;
    NSString *title;

    _loadingTracks = NO;
    if (![result ok]) {
        G4LogWrite(@"album_error id=%@ code=%@ http=%ld",
            ([result contextID] != nil ? [result contextID] : @"none"),
            ([result errorCode] != nil ? [result errorCode] : @"unknown"),
            (long)[result httpStatus]);
        [self _setStatus:[result errorMessage] isError:YES];
        return;
    }

    list = [[result plist] objectForKey:@"tracks"];
    [_tracks removeAllObjects];
    if (list != nil && [list isKindOfClass:[NSArray class]]) {
        [_tracks addObjectsFromArray:list];
    }
    title = [[result plist] objectForKey:@"title"];
    if (title == nil || [title length] == 0) {
        title = _pendingAlbumTitle;
    }
    [_openedAlbumTitle release];
    _openedAlbumTitle = (title != nil ? [title copy] : nil);
    _viewingOpenedAlbum = YES;
    _openedAlbumFromArtist = _pendingAlbumFromArtist;
    _viewingArtist = NO;
    [_viewingLocalPlaylistID release];
    _viewingLocalPlaylistID = nil;
    [self _resetSortState];
    [self _setListMode:G4ListModeSongs];
    [self _updateRightHeaderBar];
    [_trackTable reloadData];
    G4LogWrite(@"album_loaded id=%@ tracks=%ld",
        ([result contextID] != nil ? [result contextID] : @"none"),
        (long)[_tracks count]);
    if (_openedAlbumFromArtist) {
        [self _setStatus:[NSString stringWithFormat:@"%ld songs in album",
            (long)[_tracks count]] isError:NO];
    } else {
        [self _setStatus:[NSString stringWithFormat:@"%ld songs in album (click Search Results to go back)",
            (long)[_tracks count]] isError:NO];
    }
}

- (void)_playlistsFinished:(G4ApiResult *)result {
    NSArray *list;
    NSInteger selectRow;
    NSInteger searchRow;
    BOOL keepingLocal;

    _loadingPlaylists = NO;
    if (![result ok]) {
        _refreshAfterPlaylists = NO;
        G4LogWrite(@"playlists_error code=%@ http=%ld",
            ([result errorCode] != nil ? [result errorCode] : @"unknown"),
            (long)[result httpStatus]);
        [self _setStatus:[result errorMessage] isError:YES];
        return;
    }

    list = [[result plist] objectForKey:@"playlists"];
    [_playlists removeAllObjects];
    if (list != nil && [list isKindOfClass:[NSArray class]]) {
        [_playlists addObjectsFromArray:list];
    }
    G4LogWrite(@"playlists_loaded count=%ld", (long)[_playlists count]);
    [self refreshServerStatus];
    if ([self _isEditingPlaylistName]) {
        _deferSidebarRefreshAfterEdit = YES;
        _refreshAfterPlaylists = NO;
        _preserveStatusAfterReload = NO;
        return;
    }
    [self _rebuildSidebarRows];
    [_playlistTable reloadData];

    if (_searchInFlight) {
        /* Do not overwrite or cancel a search started while playlists were loading */
        _refreshAfterPlaylists = NO;
        _preserveStatusAfterReload = NO;
        return;
    }

    keepingLocal = (_viewingLocalPlaylistID != nil
        && [_localPlaylists playlistWithID:_viewingLocalPlaylistID] != nil);
    if (keepingLocal) {
        selectRow = [self _sidebarRowIndexForPlaylistID:_viewingLocalPlaylistID];
        if (selectRow >= 0) {
            _suppressSelectionLoad = YES;
            [_playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)selectRow]
                        byExtendingSelection:NO];
            _suppressSelectionLoad = NO;
        }
        _refreshAfterPlaylists = NO;
        if (!_preserveStatusAfterReload) {
            [self _setStatus:[NSString stringWithFormat:@"Library reloaded (%ld playlists)",
                (long)[_playlists count]] isError:NO];
        }
        _preserveStatusAfterReload = NO;
        return;
    }
    _preserveStatusAfterReload = NO;

    if ([_playlists count] == 0) {
        NSNumber *signedOutNum = [[result plist] objectForKey:@"signed_out"];
        NSString *msg = [[result plist] objectForKey:@"message"];
        _refreshAfterPlaylists = NO;
        if (signedOutNum != nil && [signedOutNum boolValue]) {
            if (msg == nil || [msg length] == 0) {
                msg = @"Playlists need a login. Use Search to play songs, or run ./setup.sh login on the Pi.";
            }
            if (!_hasSearchResults) {
                [_tracks removeAllObjects];
                [_trackTable reloadData];
                [self _setStatus:msg isError:NO];
            } else {
                [self _setStatus:msg isError:NO];
            }
            return;
        }
        if (!_hasSearchResults) {
            [_tracks removeAllObjects];
            [_trackTable reloadData];
            [self _setStatus:@"No playlists found." isError:NO];
        } else {
            [self _setStatus:@"Library reloaded (0 playlists)" isError:NO];
        }
        return;
    }

    searchRow = [self _sidebarRowIndexForSearchResults];
    if (_hasSearchResults && searchRow >= 0 && [_playlistTable selectedRow] == searchRow) {
        _refreshAfterPlaylists = NO;
        [self _setStatus:[NSString stringWithFormat:@"Library reloaded (%ld playlists)",
            (long)[_playlists count]] isError:NO];
        return;
    }

    selectRow = -1;
    if (_selectedPlaylistID != nil) {
        selectRow = [self _sidebarRowIndexForPlaylistID:_selectedPlaylistID];
    }
    if (selectRow < 0) {
        selectRow = [self _sidebarRowIndexForFirstYouTubePlaylist];
    }
    if (selectRow < 0) {
        _refreshAfterPlaylists = NO;
        return;
    }

    _suppressSelectionLoad = YES;
    [_playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)selectRow]
                byExtendingSelection:NO];
    _suppressSelectionLoad = NO;
    [self _loadSelectedPlaylistRefresh:_refreshAfterPlaylists];
    _refreshAfterPlaylists = NO;
}

- (void)_loadSelectedPlaylistRefresh:(BOOL)refresh {
    NSInteger row;
    NSDictionary *entry;
    NSString *kind;
    NSString *pid;

    row = [_playlistTable selectedRow];
    entry = [self _sidebarRowAtIndex:row];
    if (entry == nil) {
        return;
    }
    kind = [entry objectForKey:@"kind"];
    if ([kind isEqualToString:@"heading"]) {
        return;
    }
    if ([kind isEqualToString:@"search"]) {
        [self showSearchResults];
        return;
    }
    pid = [entry objectForKey:@"id"];
    if (pid == nil || [pid length] == 0) {
        return;
    }
    if ([kind isEqualToString:@"local"] || [G4LocalPlaylistStore isLocalPlaylistID:pid]) {
        [self _displayLocalPlaylistID:pid];
        return;
    }

    [_selectedPlaylistID release];
    _selectedPlaylistID = [pid copy];
    [_viewingLocalPlaylistID release];
    _viewingLocalPlaylistID = nil;
    _searchInFlight = NO;
    _playFirstOnNextSearch = NO;
    _viewingArtist = NO;
    _viewingOpenedAlbum = NO;
    _openedAlbumFromArtist = NO;
    _loadingTracks = YES;
    [self _updateRightHeaderBar];
    [self _setStatus:@"Loading songs..." isError:NO];
    G4LogWrite(@"load_playlist id=%@ refresh=%d", pid, (refresh ? 1 : 0));
    [_api fetchPlaylistWithID:pid
                      refresh:refresh
                       target:self
                       action:@selector(_playlistTracksFinished:)];
}

- (void)_playlistTracksFinished:(G4ApiResult *)result {
    NSArray *list;

    _loadingTracks = NO;
    if (![result ok]) {
        G4LogWrite(@"playlist_error id=%@ code=%@ http=%ld",
            ([result contextID] != nil ? [result contextID] : @"none"),
            ([result errorCode] != nil ? [result errorCode] : @"unknown"),
            (long)[result httpStatus]);
        [self _setStatus:[result errorMessage] isError:YES];
        return;
    }

    list = [[result plist] objectForKey:@"tracks"];
    [_tracks removeAllObjects];
    if (list != nil && [list isKindOfClass:[NSArray class]]) {
        [_tracks addObjectsFromArray:list];
    }
    [_viewingLocalPlaylistID release];
    _viewingLocalPlaylistID = nil;
    _viewingArtist = NO;
    _viewingOpenedAlbum = NO;
    _openedAlbumFromArtist = NO;
    [self _resetSortState];
    [self _setListMode:G4ListModeSongs];
    [self _updateRightHeaderBar];
    G4LogWrite(@"playlist_loaded id=%@ tracks=%ld",
        ([result contextID] != nil ? [result contextID] : @"none"),
        (long)[_tracks count]);
    [_trackTable reloadData];
    [self _setStatus:[NSString stringWithFormat:@"%ld songs", (long)[_tracks count]]
             isError:NO];
}

- (void)playlistClicked:(id)sender {
    NSInteger row;
    NSDictionary *entry;

    (void)sender;
    row = [_playlistTable clickedRow];
    entry = [self _sidebarRowAtIndex:row];
    if (entry != nil && [[entry objectForKey:@"kind"] isEqualToString:@"search"]
        && (_viewingOpenedAlbum || _viewingArtist)) {
        [self showSearchResults];
    }
}

/* --- Local playlists & playlist builder --- */

- (void)_rebuildSidebarRows {
    NSArray *localList;
    NSUInteger i;

    [_sidebarRows removeAllObjects];
    if (_hasSearchResults) {
        [_sidebarRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"search", @"kind",
            @"Search Results", @"title",
            nil]];
    }

    localList = [_localPlaylists playlists];
    if ([localList count] > 0) {
        [_sidebarRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"heading", @"kind",
            @"On this iMac", @"title",
            nil]];
        for (i = 0; i < [localList count]; i++) {
            NSDictionary *lp = [localList objectAtIndex:i];
            NSString *pid = [lp objectForKey:@"id"];
            NSString *title = [lp objectForKey:@"title"];
            if (pid != nil) {
                [_sidebarRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"local", @"kind",
                    pid, @"id",
                    (title != nil ? title : pid), @"title",
                    nil]];
            }
        }
        [_sidebarRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"heading", @"kind",
            @"YouTube Music", @"title",
            nil]];
    }

    for (i = 0; i < [_playlists count]; i++) {
        NSDictionary *yp = [_playlists objectAtIndex:i];
        NSString *pid = [yp objectForKey:@"id"];
        NSString *title = [yp objectForKey:@"title"];
        if (pid != nil) {
            [_sidebarRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"youtube", @"kind",
                pid, @"id",
                (title != nil ? title : pid), @"title",
                nil]];
        }
    }
}

- (NSDictionary *)_sidebarRowAtIndex:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)[_sidebarRows count]) {
        return nil;
    }
    return [_sidebarRows objectAtIndex:(NSUInteger)row];
}

- (NSInteger)_sidebarRowIndexForPlaylistID:(NSString *)pid {
    NSUInteger i;

    if (pid == nil || [pid length] == 0) {
        return -1;
    }
    for (i = 0; i < [_sidebarRows count]; i++) {
        NSDictionary *entry = [_sidebarRows objectAtIndex:i];
        NSString *eid = [entry objectForKey:@"id"];
        if (eid != nil && [eid isEqualToString:pid]) {
            return (NSInteger)i;
        }
    }
    return -1;
}

- (NSInteger)_sidebarRowIndexForSearchResults {
    NSUInteger i;

    for (i = 0; i < [_sidebarRows count]; i++) {
        NSDictionary *entry = [_sidebarRows objectAtIndex:i];
        if ([[entry objectForKey:@"kind"] isEqualToString:@"search"]) {
            return (NSInteger)i;
        }
    }
    return -1;
}

- (NSInteger)_sidebarRowIndexForFirstYouTubePlaylist {
    NSUInteger i;

    for (i = 0; i < [_sidebarRows count]; i++) {
        NSDictionary *entry = [_sidebarRows objectAtIndex:i];
        if ([[entry objectForKey:@"kind"] isEqualToString:@"youtube"]) {
            return (NSInteger)i;
        }
    }
    return -1;
}

- (void)_displayLocalPlaylistID:(NSString *)playlistID {
    NSArray *list;
    NSInteger durSec;
    int mins;

    if (playlistID == nil || [_localPlaylists playlistWithID:playlistID] == nil) {
        return;
    }
    [_api invalidatePendingListRequests];
    [_selectedPlaylistID release];
    _selectedPlaylistID = [playlistID copy];
    [_viewingLocalPlaylistID release];
    _viewingLocalPlaylistID = [playlistID copy];
    _searchInFlight = NO;
    _playFirstOnNextSearch = NO;
    _viewingArtist = NO;
    _viewingOpenedAlbum = NO;
    _openedAlbumFromArtist = NO;
    _loadingTracks = NO;

    list = [_localPlaylists tracksForPlaylistID:playlistID];
    [_tracks removeAllObjects];
    [_tracks addObjectsFromArray:list];
    [self _resetSortState];
    [self _setListMode:G4ListModeSongs];
    [self _updateRightHeaderBar];
    [_trackTable reloadData];

    durSec = [_localPlaylists totalDurationSecondsForPlaylistID:playlistID];
    mins = (int)((durSec + 30) / 60);
    [self _setStatus:[NSString stringWithFormat:@"%ld songs, %d min",
        (long)[_tracks count], mins] isError:NO];
}

- (void)selectLocalPlaylistWithID:(NSString *)playlistID {
    NSInteger row;

    [self _rebuildSidebarRows];
    [_playlistTable reloadData];
    row = [self _sidebarRowIndexForPlaylistID:playlistID];
    if (row >= 0) {
        _suppressSelectionLoad = YES;
        [_playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
                    byExtendingSelection:NO];
        _suppressSelectionLoad = NO;
    }
    [self _displayLocalPlaylistID:playlistID];
}

- (BOOL)_hasPendingViewNavigation {
    return (_searchInFlight || _loadingTracks || _loadingPlaylists || _playFirstOnNextSearch);
}

- (BOOL)_isEditingPlaylistName {
    return (_playlistTable != nil && [_playlistTable editedRow] >= 0);
}

- (void)_refreshSidebarPreservingSelection {
    NSInteger selectRow = -1;

    [self _rebuildSidebarRows];
    [_playlistTable reloadData];
    if (_viewingLocalPlaylistID != nil) {
        selectRow = [self _sidebarRowIndexForPlaylistID:_viewingLocalPlaylistID];
    } else if (_selectedPlaylistID != nil) {
        selectRow = [self _sidebarRowIndexForPlaylistID:_selectedPlaylistID];
    } else if (_hasSearchResults) {
        selectRow = [self _sidebarRowIndexForSearchResults];
    }
    if (selectRow >= 0) {
        _suppressSelectionLoad = YES;
        [_playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)selectRow]
                    byExtendingSelection:NO];
        _suppressSelectionLoad = NO;
    }
}

- (BOOL)startPlaylistBuildWithTitle:(NSString *)title
                            minutes:(NSInteger)minutes
                              songs:(NSArray *)songs {
    if ([_playlistBuilder isBuilding]) {
        [self _setStatus:@"Already building a playlist. Wait or cancel it first." isError:YES];
        return NO;
    }
    if ([_localPlaylists hasUnmovedDamagedFile]) {
        NSString *err = [_localPlaylists lastErrorMessage];
        [self _setStatus:(err != nil ? err : @"Playlists.plist is damaged. Saving is disabled.")
                 isError:YES];
        return NO;
    }
    if ([[_localPlaylists playlists] count] >= G4_LOCAL_PLAYLIST_MAX_COUNT) {
        [self _setStatus:@"Maximum of 50 local playlists reached. Delete one first." isError:YES];
        return NO;
    }
    if (![_playlistBuilder startBuildWithTitle:title minutes:minutes songs:songs]) {
        return NO;
    }
    if (_buildTitleField != nil) {
        [_buildTitleField setStringValue:[_playlistBuilder title]];
    }
    if (_buildProgressBar != nil) {
        [_buildProgressBar setDoubleValue:0.0];
    }
    if (_buildDetailField != nil) {
        [_buildDetailField setStringValue:[_playlistBuilder progressText]];
    }
    if (_buildBox != nil) {
        [_buildBox setHidden:NO];
    }
    if ([self _isEditingPlaylistName]) {
        _deferSidebarRefreshAfterEdit = YES;
    } else {
        [self _layoutLeftPane];
    }
    return YES;
}

- (BOOL)startPlaylistAddWithTitle:(NSString *)title
                       hasMinutes:(BOOL)hasMinutes
                          minutes:(NSInteger)minutes
                            songs:(NSArray *)songs {
    NSDictionary *targetPl = nil;
    NSString *targetPID;
    NSString *targetTitle;
    NSArray *existingTracks;

    if ([_playlistBuilder isBuilding]) {
        [self _setStatus:@"Already building a playlist. Wait or cancel it first." isError:YES];
        return NO;
    }
    if ([_localPlaylists hasUnmovedDamagedFile]) {
        NSString *err = [_localPlaylists lastErrorMessage];
        [self _setStatus:(err != nil ? err : @"Playlists.plist is damaged. Saving is disabled.")
                 isError:YES];
        return NO;
    }

    if (title != nil && [title length] > 0) {
        NSArray *matches = [_localPlaylists playlistsMatchingTitle:title];
        if ([matches count] == 0) {
            [self _setStatus:[NSString stringWithFormat:@"Local playlist \"%@\" not found.", title]
                     isError:YES];
            return NO;
        }
        if ([matches count] > 1) {
            [self _setStatus:[NSString stringWithFormat:@"Multiple local playlists match \"%@\".", title]
                     isError:YES];
            return NO;
        }
        targetPl = [matches objectAtIndex:0];
    } else {
        if (_lastChatLocalPlaylistID != nil) {
            targetPl = [_localPlaylists playlistWithID:_lastChatLocalPlaylistID];
        }
        if (targetPl == nil && _viewingLocalPlaylistID != nil) {
            targetPl = [_localPlaylists playlistWithID:_viewingLocalPlaylistID];
        }
        if (targetPl == nil && [[_localPlaylists playlists] count] == 1) {
            targetPl = [[_localPlaylists playlists] objectAtIndex:0];
        }
        if (targetPl == nil) {
            [self _setStatus:@"No target local playlist selected. Name or select a playlist first."
                     isError:YES];
            return NO;
        }
    }

    targetPID = [targetPl objectForKey:@"id"];
    targetTitle = [targetPl objectForKey:@"title"];
    existingTracks = [_localPlaylists tracksForPlaylistID:targetPID];
    if ([existingTracks count] >= G4_LOCAL_PLAYLIST_MAX_TRACKS) {
        [self _setStatus:@"Playlist already has the maximum of 100 songs." isError:YES];
        return NO;
    }

    if (![_playlistBuilder startAppendToPlaylistID:targetPID
                                             title:targetTitle
                                    existingTracks:existingTracks
                                           minutes:(hasMinutes ? minutes : 0)
                                             songs:songs]) {
        return NO;
    }
    if (_buildTitleField != nil) {
        [_buildTitleField setStringValue:[NSString stringWithFormat:@"Adding to %@", targetTitle]];
    }
    if (_buildProgressBar != nil) {
        [_buildProgressBar setDoubleValue:0.0];
    }
    if (_buildDetailField != nil) {
        [_buildDetailField setStringValue:[_playlistBuilder progressText]];
    }
    if (_buildBox != nil) {
        [_buildBox setHidden:NO];
    }
    if ([self _isEditingPlaylistName]) {
        _deferSidebarRefreshAfterEdit = YES;
    } else {
        [self _layoutLeftPane];
    }
    return YES;
}

- (void)cancelPlaylistBuild:(id)sender {
    (void)sender;
    [_playlistBuilder cancel];
}

- (void)playlistBuilderDidUpdateProgress:(G4PlaylistBuilder *)builder {
    if (_buildTitleField != nil) {
        if ([builder isAppendMode]) {
            [_buildTitleField setStringValue:[NSString stringWithFormat:@"Adding to %@", [builder title]]];
        } else {
            [_buildTitleField setStringValue:[builder title]];
        }
    }
    if (_buildProgressBar != nil) {
        [_buildProgressBar setDoubleValue:[builder progressFraction]];
    }
    if (_buildDetailField != nil) {
        [_buildDetailField setStringValue:[builder progressText]];
    }
}

- (void)playlistBuilder:(G4PlaylistBuilder *)builder
     didFinishWithTitle:(NSString *)title
                 tracks:(NSArray *)tracks
                message:(NSString *)message
                isError:(BOOL)isError {
    NSDictionary *created;
    NSString *errMsg = nil;
    BOOL editingName;
    BOOL pendingNav;

    (void)builder;
    editingName = [self _isEditingPlaylistName];
    pendingNav = [self _hasPendingViewNavigation];
    if (_buildBox != nil) {
        [_buildBox setHidden:YES];
    }
    if (editingName) {
        _deferSidebarRefreshAfterEdit = YES;
    } else {
        [self _layoutLeftPane];
    }

    if (tracks == nil || [tracks count] == 0) {
        [self _setStatus:(message != nil && [message length] > 0
            ? message
            : @"No matching songs found.")
                 isError:YES];
        return;
    }

    created = [_localPlaylists addPlaylistWithTitle:title
                                             tracks:tracks
                                       errorMessage:&errMsg];
    if (created == nil) {
        [self _setStatus:(errMsg != nil ? errMsg : @"Could not save playlist.")
                 isError:YES];
        return;
    }

    [_lastChatLocalPlaylistID release];
    _lastChatLocalPlaylistID = [[created objectForKey:@"id"] copy];
    [_localPlaylists setLastChatPlaylistID:_lastChatLocalPlaylistID];
    [self _broadcastPlaybackStateForce:YES];

    if (editingName) {
        _deferSidebarRefreshAfterEdit = YES;
        if (message != nil && [message length] > 0) {
            [self _setStatus:message isError:isError];
        } else {
            [self _setStatus:@"Playlist saved to On this iMac." isError:NO];
        }
        return;
    }

    if (pendingNav) {
        [self _refreshSidebarPreservingSelection];
        if (message != nil && [message length] > 0) {
            [self _setStatus:message isError:isError];
        } else {
            [self _setStatus:@"Playlist saved to On this iMac." isError:NO];
        }
        return;
    }

    [self selectLocalPlaylistWithID:[created objectForKey:@"id"]];
    if (message != nil && [message length] > 0) {
        [self _setStatus:message isError:isError];
    }
}

- (void)playlistBuilder:(G4PlaylistBuilder *)builder
didFinishAppendingToPlaylistID:(NSString *)playlistID
                  title:(NSString *)title
                 tracks:(NSArray *)tracks
                message:(NSString *)message
                isError:(BOOL)isError {
    NSDictionary *targetPl;
    NSString *actualTitle;
    BOOL alreadySaved;
    NSUInteger addedCount = 0;
    NSString *errMsg = nil;
    NSString *statusMsg;
    BOOL editingName;
    BOOL pendingNav;

    (void)builder;
    editingName = [self _isEditingPlaylistName];
    pendingNav = [self _hasPendingViewNavigation];
    if (_buildBox != nil) {
        [_buildBox setHidden:YES];
    }
    if (editingName) {
        _deferSidebarRefreshAfterEdit = YES;
    } else {
        [self _layoutLeftPane];
    }

    if (tracks == nil || [tracks count] == 0) {
        [self _setStatus:(message != nil && [message length] > 0
            ? message
            : @"No new matching songs found.")
                 isError:YES];
        return;
    }

    targetPl = [_localPlaylists playlistWithID:playlistID];
    if (targetPl == nil) {
        [self _setStatus:@"Target local playlist no longer exists." isError:YES];
        return;
    }
    actualTitle = [targetPl objectForKey:@"title"];
    if (actualTitle == nil || [actualTitle length] == 0) {
        actualTitle = (title != nil ? title : @"Playlist");
    }
    alreadySaved = ([_localPlaylists isPlaylistSavedToYouTube:playlistID]
                    || [_localPlaylists isPlaylistSaveUncertain:playlistID]);

    if (![_localPlaylists appendTracks:tracks
                          toPlaylistID:playlistID
                            addedCount:&addedCount
                          errorMessage:&errMsg]) {
        [self _setStatus:(errMsg != nil ? errMsg : @"Could not update playlist.")
                 isError:YES];
        return;
    }
    if (addedCount == 0) {
        [self _setStatus:@"No new songs to add (already in playlist)." isError:NO];
        return;
    }

    [_lastChatLocalPlaylistID release];
    _lastChatLocalPlaylistID = [playlistID copy];
    [_localPlaylists setLastChatPlaylistID:_lastChatLocalPlaylistID];
    [self _broadcastPlaybackStateForce:YES];

    if (message != nil && [message length] > 0) {
        statusMsg = message;
    } else {
        statusMsg = [NSString stringWithFormat:@"Added %lu %@ to \"%@\".",
            (unsigned long)addedCount,
            (addedCount == 1 ? @"song" : @"songs"),
            actualTitle];
    }
    if (alreadySaved) {
        if ([statusMsg hasSuffix:@"."]) {
            statusMsg = [statusMsg stringByAppendingString:
                @" YouTube copy not updated; use Save Again for a new copy."];
        } else {
            statusMsg = [statusMsg stringByAppendingString:
                @". YouTube copy not updated; use Save Again for a new copy."];
        }
    }

    if (editingName) {
        _deferSidebarRefreshAfterEdit = YES;
        if (_viewingLocalPlaylistID != nil && [_viewingLocalPlaylistID isEqualToString:playlistID]) {
            [_tracks removeAllObjects];
            [_tracks addObjectsFromArray:[_localPlaylists tracksForPlaylistID:playlistID]];
            [self _resetSortState];
            [self _updateRightHeaderBar];
            [_trackTable reloadData];
        }
        [self _setStatus:statusMsg isError:isError];
        return;
    }

    if (pendingNav) {
        [self _refreshSidebarPreservingSelection];
        [self _setStatus:statusMsg isError:isError];
        return;
    }

    [self selectLocalPlaylistWithID:playlistID];
    [self _setStatus:statusMsg isError:isError];
}

- (void)playlistBuilderDidCancel:(G4PlaylistBuilder *)builder {
    BOOL wasAppend = [builder isAppendMode];
    if (_buildBox != nil) {
        [_buildBox setHidden:YES];
    }
    if ([self _isEditingPlaylistName]) {
        _deferSidebarRefreshAfterEdit = YES;
    } else {
        [self _layoutLeftPane];
    }
    [self _setStatus:(wasAppend ? @"Adding songs cancelled." : @"Playlist creation cancelled.")
             isError:NO];
}

- (NSString *)renameLocalPlaylistID:(NSString *)playlistID toTitle:(NSString *)newTitle {
    NSString *finalTitle;
    NSInteger row;

    finalTitle = [_localPlaylists renamePlaylistID:playlistID toTitle:newTitle];
    if (finalTitle == nil) {
        NSString *err = [_localPlaylists lastErrorMessage];
        [self _setStatus:(err != nil ? err : @"Could not rename playlist.") isError:YES];
        if (![self _isEditingPlaylistName]) {
            [self _refreshSidebarPreservingSelection];
        } else {
            _deferSidebarRefreshAfterEdit = YES;
        }
        return nil;
    }
    [self _rebuildSidebarRows];
    [_playlistTable reloadData];
    row = [self _sidebarRowIndexForPlaylistID:playlistID];
    if (row >= 0) {
        _suppressSelectionLoad = YES;
        [_playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
                    byExtendingSelection:NO];
        _suppressSelectionLoad = NO;
    }
    [self _broadcastPlaybackStateForce:YES];
    return finalTitle;
}

- (void)renameSelectedLocalPlaylist:(id)sender {
    NSInteger row;
    NSDictionary *entry;

    (void)sender;
    if (_playlistTable == nil) {
        return;
    }
    row = [_playlistTable selectedRow];
    entry = [self _sidebarRowAtIndex:row];
    if (entry == nil || ![[entry objectForKey:@"kind"] isEqualToString:@"local"]) {
        return;
    }
    [_playlistTable editColumn:0 row:row withEvent:nil select:YES];
}

- (BOOL)deleteLocalPlaylistID:(NSString *)playlistID confirm:(BOOL)confirm {
    NSDictionary *pl;
    NSString *title;
    BOOL wasViewing;

    pl = [_localPlaylists playlistWithID:playlistID];
    if (pl == nil) {
        return NO;
    }
    title = [pl objectForKey:@"title"];
    if (confirm) {
        NSInteger btn = NSRunAlertPanel(
            @"Delete Playlist?",
            @"Delete \"%@\" from this iMac? This cannot be undone.",
            @"Delete",
            @"Cancel",
            nil,
            (title != nil ? title : @"Untitled Playlist"));
        if (btn != NSAlertDefaultReturn) {
            return NO;
        }
    }

    wasViewing = (_viewingLocalPlaylistID != nil
        && [_viewingLocalPlaylistID isEqualToString:playlistID]);
    if (![_localPlaylists deletePlaylistID:playlistID]) {
        NSString *err = [_localPlaylists lastErrorMessage];
        [self _setStatus:(err != nil ? err : @"Could not delete playlist.") isError:YES];
        return NO;
    }
    if (_lastChatLocalPlaylistID != nil && [_lastChatLocalPlaylistID isEqualToString:playlistID]) {
        [_lastChatLocalPlaylistID release];
        _lastChatLocalPlaylistID = nil;
    }
    [self _rebuildSidebarRows];
    [_playlistTable reloadData];

    if (wasViewing) {
        [_viewingLocalPlaylistID release];
        _viewingLocalPlaylistID = nil;
        [_selectedPlaylistID release];
        _selectedPlaylistID = nil;
        [_tracks removeAllObjects];
        [self _resetSortState];
        [self _setListMode:G4ListModeSongs];
        [self _updateRightHeaderBar];
        [_trackTable reloadData];
        _suppressSelectionLoad = YES;
        [_playlistTable deselectAll:nil];
        _suppressSelectionLoad = NO;
        [self _setStatus:@"Playlist deleted." isError:NO];
    } else if (_selectedPlaylistID != nil) {
        NSInteger selRow = [self _sidebarRowIndexForPlaylistID:_selectedPlaylistID];
        if (selRow >= 0) {
            _suppressSelectionLoad = YES;
            [_playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)selRow]
                        byExtendingSelection:NO];
            _suppressSelectionLoad = NO;
        }
    }
    [self _broadcastPlaybackStateForce:YES];
    return YES;
}

- (void)deleteSelectedLocalPlaylist:(id)sender {
    NSInteger row;
    NSDictionary *entry;

    (void)sender;
    if (_playlistTable == nil) {
        return;
    }
    row = [_playlistTable selectedRow];
    entry = [self _sidebarRowAtIndex:row];
    if (entry == nil || ![[entry objectForKey:@"kind"] isEqualToString:@"local"]) {
        return;
    }
    [self deleteLocalPlaylistID:[entry objectForKey:@"id"] confirm:YES];
}

- (BOOL)removeTrackFromCurrentLocalPlaylist:(NSDictionary *)track {
    NSInteger durSec;
    int mins;

    if (_viewingLocalPlaylistID == nil || _listMode != G4ListModeSongs || track == nil) {
        return NO;
    }
    if (![_localPlaylists removeTrack:track fromPlaylistID:_viewingLocalPlaylistID]) {
        NSString *err = [_localPlaylists lastErrorMessage];
        [self _setStatus:(err != nil ? err : @"Could not save playlist change.") isError:YES];
        return NO;
    }
    [_tracks removeObjectIdenticalTo:track];
    [_trackTable reloadData];
    [self _updateRightHeaderBar];
    durSec = [_localPlaylists totalDurationSecondsForPlaylistID:_viewingLocalPlaylistID];
    mins = (int)((durSec + 30) / 60);
    [self _setStatus:[NSString stringWithFormat:@"%ld songs, %d min",
        (long)[_tracks count], mins] isError:NO];
    return YES;
}

- (void)setTestConfirmSaveResult:(NSInteger)result {
    _testConfirmSaveResult = result;
}

- (void)refreshServerStatus {
    [_api fetchStatusWithTarget:self action:@selector(_statusFinished:)];
}

- (void)_statusFinished:(G4ApiResult *)result {
    NSDictionary *plist;
    NSNumber *canSaveNum;
    id acctObj;

    if (![result ok] || [result plist] == nil) {
        _canSavePlaylists = NO;
        [_accountName release];
        _accountName = nil;
        [self _updateRightHeaderBar];
        return;
    }
    plist = [result plist];
    canSaveNum = [plist objectForKey:@"can_save_playlists"];
    acctObj = [plist objectForKey:@"account_name"];
    [_accountName release];
    _accountName = (acctObj != nil && [acctObj isKindOfClass:[NSString class]]
                    && [(NSString *)acctObj length] > 0)
        ? [(NSString *)acctObj copy]
        : nil;
    _canSavePlaylists = (canSaveNum != nil && [canSaveNum boolValue] && _accountName != nil);
    [self _updateRightHeaderBar];
}

- (void)saveToYouTubeClicked:(id)sender {
    NSString *confirmedPID;
    NSDictionary *pl;
    NSString *confirmedTitle;
    NSString *confirmedAccount;
    NSArray *storedTracks;
    NSMutableArray *videoIDs;
    NSMutableSet *seenIDs;
    NSUInteger i;
    BOOL alreadySaved;
    BOOL saveUncertain;
    NSString *dialogTitle;
    NSString *dialogMsg;
    NSInteger choice;
    NSString *reqID;

    (void)sender;
    if (_savingPlaylist || !_canSavePlaylists || _viewingLocalPlaylistID == nil
        || _accountName == nil || [_accountName length] == 0) {
        return;
    }
    confirmedPID = [[_viewingLocalPlaylistID copy] autorelease];
    confirmedAccount = [[_accountName copy] autorelease];
    pl = [_localPlaylists playlistWithID:confirmedPID];
    if (pl == nil) {
        return;
    }
    confirmedTitle = [[[pl objectForKey:@"title"] copy] autorelease];
    if (confirmedTitle == nil || [confirmedTitle length] == 0) {
        return;
    }

    /* Always collect IDs in canonical stored playlist order (never sorted screen order). */
    storedTracks = [_localPlaylists tracksForPlaylistID:confirmedPID];
    videoIDs = [NSMutableArray arrayWithCapacity:[storedTracks count]];
    seenIDs = [NSMutableSet set];
    for (i = 0; i < [storedTracks count] && [videoIDs count] < G4_LOCAL_PLAYLIST_MAX_TRACKS; i++) {
        NSDictionary *t = [storedTracks objectAtIndex:i];
        id tid = [t objectForKey:@"id"];
        if (tid != nil && [tid isKindOfClass:[NSString class]]
            && [(NSString *)tid length] > 0 && ![seenIDs containsObject:tid]) {
            [seenIDs addObject:tid];
            [videoIDs addObject:tid];
        }
    }
    if ([videoIDs count] == 0) {
        return;
    }

    alreadySaved = [_localPlaylists isPlaylistSavedToYouTube:confirmedPID];
    saveUncertain = [_localPlaylists isPlaylistSaveUncertain:confirmedPID];
    if (alreadySaved) {
        dialogTitle = @"Save Playlist Again?";
        dialogMsg = [NSString stringWithFormat:
            @"Create the private playlist \"%@\" with %lu %@ in the YouTube Music account \"%@\"? This makes a second playlist.",
            confirmedTitle,
            (unsigned long)[videoIDs count],
            ([videoIDs count] == 1 ? @"song" : @"songs"),
            confirmedAccount];
    } else if (saveUncertain) {
        dialogTitle = @"Save Playlist Again?";
        dialogMsg = [NSString stringWithFormat:
            @"A previous save of \"%@\" was not confirmed and may already exist in YouTube Music. Create the private playlist with %lu %@ in the YouTube Music account \"%@\" anyway? This may make a duplicate playlist.",
            confirmedTitle,
            (unsigned long)[videoIDs count],
            ([videoIDs count] == 1 ? @"song" : @"songs"),
            confirmedAccount];
    } else {
        dialogTitle = @"Save to YouTube Music?";
        dialogMsg = [NSString stringWithFormat:
            @"Create the private playlist \"%@\" with %lu %@ in the YouTube Music account \"%@\"?",
            confirmedTitle,
            (unsigned long)[videoIDs count],
            ([videoIDs count] == 1 ? @"song" : @"songs"),
            confirmedAccount];
    }
    [_lastSaveDialogText release];
    _lastSaveDialogText = [dialogMsg copy];

    /* Cancel is the default button (Return key), never Save. */
    if (_testConfirmSaveResult >= 0) {
        choice = (_testConfirmSaveResult == 1 ? NSAlertAlternateReturn : NSAlertDefaultReturn);
    } else {
        choice = NSRunAlertPanel(dialogTitle, @"%@", @"Cancel", @"Save", nil, dialogMsg);
    }
    if (choice != NSAlertAlternateReturn) {
        return;
    }

    reqID = [_localPlaylists generateAndStoreSaveRequestIDForPlaylistID:confirmedPID];
    if (reqID == nil) {
        NSString *err = [_localPlaylists lastErrorMessage];
        [self _setStatus:(err != nil ? err : @"Could not save request state to disk.") isError:YES];
        return;
    }

    _savingPlaylist = YES;
    [_savingLocalPlaylistID release];
    _savingLocalPlaylistID = [confirmedPID copy];
    _savingRequestedCount = [videoIDs count];
    [self _updateRightHeaderBar];
    [self _setStatus:@"Saving playlist to YouTube Music..." isError:NO];
    G4LogWrite(@"save_playlist start songs=%ld", (long)_savingRequestedCount);
    [_api createYouTubePlaylistWithTitle:confirmedTitle
                                videoIDs:videoIDs
                                 account:confirmedAccount
                               requestID:reqID
                                  target:self
                                  action:@selector(_savePlaylistFinished:)];
}

- (void)_savePlaylistFinished:(G4ApiResult *)result {
    NSDictionary *plist;
    NSString *newID;
    int savedCount;
    int reqCount;

    _savingPlaylist = NO;
    if (![result ok]) {
        NSString *code = [result errorCode];
        BOOL isDefiniteRefusal = (code != nil
            && ([code isEqualToString:@"save_refused"]
                || [code isEqualToString:@"bad_request"]
                || [code isEqualToString:@"login_required"]
                || [code isEqualToString:@"paused"]
                || [code isEqualToString:@"not_available"]));
        BOOL isSaveUnknown = (code != nil && [code isEqualToString:@"save_unknown"]);
        NSString *statusMsg;

        G4LogWrite(@"save_playlist error code=%@ http=%ld",
            (code != nil ? code : @"unknown"),
            (long)[result httpStatus]);
        if (!isDefiniteRefusal) {
            if (_savingLocalPlaylistID != nil) {
                [_localPlaylists markPlaylistSaveUncertain:_savingLocalPlaylistID];
            }
            if (isSaveUnknown && [result errorMessage] != nil && [[result errorMessage] length] > 0) {
                statusMsg = [result errorMessage];
            } else {
                statusMsg = @"Connection lost or timed out while saving. Check YouTube Music before saving again.";
            }
        } else {
            statusMsg = [result errorMessage];
        }
        [self _updateRightHeaderBar];
        [self _setStatus:statusMsg isError:YES];
        return;
    }

    plist = [result plist];
    newID = (plist != nil ? [plist objectForKey:@"id"] : nil);
    savedCount = (plist != nil && [plist objectForKey:@"saved_count"] != nil)
        ? [[plist objectForKey:@"saved_count"] intValue]
        : (int)_savingRequestedCount;
    reqCount = (plist != nil && [plist objectForKey:@"requested_count"] != nil)
        ? [[plist objectForKey:@"requested_count"] intValue]
        : (int)_savingRequestedCount;

    if (_savingLocalPlaylistID != nil && newID != nil && [newID length] > 0) {
        [_localPlaylists markPlaylistID:_savingLocalPlaylistID savedYouTubeID:newID];
    }
    [self _updateRightHeaderBar];

    G4LogWrite(@"save_playlist ok saved=%d requested=%d", savedCount, reqCount);
    if (savedCount < reqCount) {
        [self _setStatus:[NSString stringWithFormat:@"%d of %d songs saved",
            savedCount, reqCount] isError:NO];
    } else {
        [self _setStatus:[NSString stringWithFormat:@"Saved to YouTube Music (%d %@)",
            savedCount, (savedCount == 1 ? @"song" : @"songs")] isError:NO];
    }

    _preserveStatusAfterReload = YES;
    _loadingPlaylists = YES;
    [_api fetchPlaylistsRefresh:YES
                         target:self
                         action:@selector(_playlistsFinished:)];
}

- (void)removeSelectedSongFromLocalPlaylist:(id)sender {
    NSInteger row;

    (void)sender;
    if (_viewingLocalPlaylistID == nil || _listMode != G4ListModeSongs || _trackTable == nil) {
        return;
    }
    row = [_trackTable selectedRow];
    if (row < 0 || row >= (NSInteger)[_tracks count]) {
        return;
    }
    [self removeTrackFromCurrentLocalPlaylist:[_tracks objectAtIndex:(NSUInteger)row]];
}

- (void)_contextRenameLocalPlaylist:(id)sender {
    NSString *pid = [sender representedObject];
    NSInteger row = [self _sidebarRowIndexForPlaylistID:pid];

    if (row >= 0 && _playlistTable != nil) {
        [_playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
                    byExtendingSelection:NO];
        [_playlistTable editColumn:0 row:row withEvent:nil select:YES];
    }
}

- (void)_contextDeleteLocalPlaylist:(id)sender {
    NSString *pid = [sender representedObject];

    if (pid != nil) {
        [self deleteLocalPlaylistID:pid confirm:YES];
    }
}

- (void)_contextRemoveLocalTrack:(id)sender {
    NSDictionary *track = [sender representedObject];

    if (track != nil) {
        [self removeTrackFromCurrentLocalPlaylist:track];
    }
}

- (CGFloat)_previewSideForScreen {
    NSScreen *scr;
    NSRect vf;
    CGFloat maxW;
    CGFloat maxH;
    CGFloat side;

    side = 600.0;
    scr = [NSScreen mainScreen];
    if (scr != nil) {
        vf = [scr visibleFrame];
        maxW = NSWidth(vf) - 40.0;
        maxH = NSHeight(vf) - 60.0;
        if (maxW > 0.0 && maxW < side) {
            side = maxW;
        }
        if (maxH > 0.0 && maxH < side) {
            side = maxH;
        }
    }
    if (side < 200.0) {
        side = 200.0;
    }
    return side;
}

- (void)_updateCoverPreviewWindow {
    NSDictionary *track;
    NSString *title;

    if (_coverWindow == nil || _coverPreviewView == nil || ![_coverWindow isVisible]) {
        return;
    }
    track = [_player currentTrack];
    title = (track != nil ? [track objectForKey:@"title"] : nil);
    [_coverWindow setTitle:(title != nil && [title length] > 0 ? title : @"Cover Art")];
    [_coverPreviewView setSourceImage:_currentRawCover];
}

- (void)coverClicked:(id)sender {
    CGFloat side;

    (void)sender;
    if (_currentRawCover == nil) {
        return;
    }
    if (_coverWindow == nil) {
        side = [self _previewSideForScreen];
        _coverWindow = [[NSWindow alloc]
            initWithContentRect:NSMakeRect(0.0, 0.0, side, side)
                      styleMask:(NSTitledWindowMask | NSClosableWindowMask)
                        backing:NSBackingStoreBuffered
                          defer:NO];
        [_coverWindow setReleasedWhenClosed:NO];
        [_coverWindow setDelegate:(id)self];
        _coverPreviewView = [[[G4CoverView alloc]
            initWithFrame:NSMakeRect(0.0, 0.0, side, side)] autorelease];
        [_coverPreviewView setDrawsBorder:NO];
        [_coverPreviewView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
        [_coverWindow setContentView:_coverPreviewView];
        [_coverWindow center];
    }
    [_coverWindow makeKeyAndOrderFront:nil];
    [self _updateCoverPreviewWindow];
}

- (void)previousClicked:(id)sender {
    (void)sender;
    [_player previousTrack];
}

- (void)playPauseClicked:(id)sender {
    NSInteger row;

    (void)sender;
    if ([_player state] == G4PlayerStateStopped) {
        if ([_player canRetryCurrentTrack]) {
            [_player retryCurrentTrack];
            return;
        }
        if (_listMode != G4ListModeSongs) {
            return;
        }
        row = [_trackTable selectedRow];
        if (row < 0 && [_tracks count] > 0) {
            row = 0;
        }
        if (row >= 0 && row < (NSInteger)[_tracks count]) {
            [_player playTracks:_tracks startingAtIndex:row];
        }
        return;
    }
    [_player togglePlayPause];
}

- (void)handleSpaceKey {
    [self playPauseClicked:nil];
}

- (void)nextClicked:(id)sender {
    (void)sender;
    [_player nextTrack];
}

- (void)progressSliderChanged:(id)sender {
    double targetSec;

    (void)sender;
    if (_progressSlider == nil) {
        return;
    }
    targetSec = [_progressSlider doubleValue];
    [_player seekToSeconds:targetSec];
    [self _updateProgressDisplayForce:YES];
}

- (void)volumeSliderChanged:(id)sender {
    (void)sender;
    if (_volumeSlider == nil) {
        return;
    }
    [_player setVolume:[_volumeSlider floatValue]];
    [self _broadcastPlaybackStateForce:NO];
}

- (void)trackDoubleClicked:(id)sender {
    NSInteger row;

    (void)sender;
    row = [_trackTable clickedRow];
    if (row < 0) {
        return;
    }
    if (_listMode == G4ListModeAlbums) {
        [self openAlbumAtRow:row];
        return;
    }
    if (_listMode == G4ListModeArtists) {
        [self openArtistAtRow:row];
        return;
    }
    if (row >= (NSInteger)[_tracks count]) {
        return;
    }
    [_player playTracks:_tracks startingAtIndex:row];
}

- (void)_resetSortState {
    NSArray *cols;
    NSUInteger i;

    [_sortColumnID release];
    _sortColumnID = nil;
    _sortAscending = YES;
    if (_trackTable == nil) {
        return;
    }
    cols = [_trackTable tableColumns];
    for (i = 0; i < [cols count]; i++) {
        [_trackTable setIndicatorImage:nil inTableColumn:[cols objectAtIndex:i]];
    }
    [_trackTable setHighlightedTableColumn:nil];
}

- (void)_applyCurrentSort {
    G4SortContext ctx;
    NSArray *sorted;
    NSArray *cols;
    NSUInteger i;
    NSTableColumn *activeCol;
    NSImage *ind;
    NSInteger selRow;
    id selectedObj;
    NSMutableArray *activeList;

    if (_sortColumnID == nil) {
        return;
    }

    if (_listMode == G4ListModeAlbums) {
        activeList = _albums;
    } else if (_listMode == G4ListModeArtists) {
        activeList = _artists;
    } else {
        activeList = _tracks;
    }
    selectedObj = nil;
    if (_trackTable != nil) {
        selRow = [_trackTable selectedRow];
        if (selRow >= 0 && selRow < (NSInteger)[activeList count]) {
            selectedObj = [activeList objectAtIndex:(NSUInteger)selRow];
        }
    }

    ctx.ascending = _sortAscending;
    if (_listMode == G4ListModeAlbums) {
        if ([_sortColumnID isEqualToString:@"album"]) {
            ctx.key = @"year";
            ctx.numeric = YES;
        } else {
            ctx.key = _sortColumnID;
            ctx.numeric = NO;
        }
        sorted = [_albums sortedArrayUsingFunction:G4CompareDictRows context:&ctx];
        [_albums setArray:sorted];
    } else if (_listMode == G4ListModeArtists) {
        ctx.key = @"name";
        ctx.numeric = NO;
        sorted = [_artists sortedArrayUsingFunction:G4CompareDictRows context:&ctx];
        [_artists setArray:sorted];
    } else {
        ctx.key = _sortColumnID;
        ctx.numeric = [_sortColumnID isEqualToString:@"duration"];
        sorted = [_tracks sortedArrayUsingFunction:G4CompareDictRows context:&ctx];
        [_tracks setArray:sorted];
    }

    if (_trackTable != nil) {
        cols = [_trackTable tableColumns];
        for (i = 0; i < [cols count]; i++) {
            [_trackTable setIndicatorImage:nil inTableColumn:[cols objectAtIndex:i]];
        }
        activeCol = [_trackTable tableColumnWithIdentifier:_sortColumnID];
        if (activeCol != nil) {
            ind = [NSImage imageNamed:(_sortAscending
                ? @"NSAscendingSortIndicator"
                : @"NSDescendingSortIndicator")];
            [_trackTable setIndicatorImage:ind inTableColumn:activeCol];
            [_trackTable setHighlightedTableColumn:activeCol];
        }
        [_trackTable reloadData];
        if (selectedObj != nil) {
            NSUInteger newIdx = [activeList indexOfObjectIdenticalTo:selectedObj];
            if (newIdx != NSNotFound) {
                [_trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:newIdx]
                         byExtendingSelection:NO];
            }
        }
    }
}

- (void)sortByColumnIdentifier:(NSString *)ident {
    if (ident == nil || [ident isEqualToString:@"mark"]) {
        return;
    }
    if (_listMode == G4ListModeAlbums && [ident isEqualToString:@"duration"]) {
        return;
    }
    if (_listMode == G4ListModeArtists && ![ident isEqualToString:@"title"]) {
        return;
    }
    if (_sortColumnID != nil && [_sortColumnID isEqualToString:ident]) {
        _sortAscending = !_sortAscending;
    } else {
        [_sortColumnID release];
        _sortColumnID = [ident copy];
        _sortAscending = YES;
    }
    [self _applyCurrentSort];
}

- (void)_setListMode:(G4ListMode)mode {
    NSTableColumn *titleCol;
    NSTableColumn *artistCol;
    NSTableColumn *albumCol;
    NSTableColumn *durCol;

    _listMode = mode;
    if (_trackTable == nil) {
        return;
    }
    titleCol = [_trackTable tableColumnWithIdentifier:@"title"];
    artistCol = [_trackTable tableColumnWithIdentifier:@"artist"];
    albumCol = [_trackTable tableColumnWithIdentifier:@"album"];
    durCol = [_trackTable tableColumnWithIdentifier:@"duration"];

    if (mode == G4ListModeAlbums) {
        [[titleCol headerCell] setStringValue:@"Album"];
        [[artistCol headerCell] setStringValue:@"Artist"];
        [[albumCol headerCell] setStringValue:@"Year"];
        [[durCol headerCell] setStringValue:@""];
    } else if (mode == G4ListModeArtists) {
        [[titleCol headerCell] setStringValue:@"Artist"];
        [[artistCol headerCell] setStringValue:@""];
        [[albumCol headerCell] setStringValue:@""];
        [[durCol headerCell] setStringValue:@""];
    } else {
        [[titleCol headerCell] setStringValue:@"Title"];
        [[artistCol headerCell] setStringValue:@"Artist"];
        [[albumCol headerCell] setStringValue:@"Album"];
        [[durCol headerCell] setStringValue:@"Time"];
    }
    [[_trackTable headerView] setNeedsDisplay:YES];
}

- (void)_layoutLeftPane {
    NSRect lpBounds;
    CGFloat w;
    CGFloat h;
    CGFloat topSpace = 56.0;
    CGFloat boxH = 84.0;
    CGFloat gap = 4.0;
    CGFloat scrollY;
    CGFloat scrollH;

    if (_leftPane == nil || _leftScroll == nil) {
        return;
    }
    lpBounds = [_leftPane bounds];
    w = NSWidth(lpBounds);
    h = NSHeight(lpBounds);
    if (_buildBox != nil && ![_buildBox isHidden]) {
        [_buildBox setFrame:NSMakeRect(0.0, 0.0, w, boxH)];
        scrollY = boxH + gap;
        scrollH = h - topSpace - scrollY;
    } else {
        scrollY = 0.0;
        scrollH = h - topSpace;
    }
    if (scrollH < 0.0) {
        scrollH = 0.0;
    }
    [_leftScroll setFrame:NSMakeRect(0.0, scrollY, w, scrollH)];
}

- (void)_layoutRightPane {
    NSRect rpBounds;
    CGFloat barH;
    CGFloat w;
    CGFloat h;
    CGFloat titleX;
    CGFloat titleW;
    CGFloat tabW = 152.0;
    CGFloat saveW;

    if (_rightPane == nil || _rightScroll == nil) {
        return;
    }
    rpBounds = [_rightPane bounds];
    w = NSWidth(rpBounds);
    h = NSHeight(rpBounds);
    barH = (_rightHeaderBar != nil && ![_rightHeaderBar isHidden]) ? 26.0 : 0.0;

    if (_rightHeaderBar != nil && barH > 0.0) {
        [_rightHeaderBar setFrame:NSMakeRect(0.0, h - barH, w, barH)];
        if (_artistTabControl != nil) {
            [_artistTabControl setFrame:NSMakeRect(w - tabW, 2.0, tabW, 21.0)];
        }
        saveW = (_saveToYouTubeButton != nil
                 && [[_saveToYouTubeButton title] isEqualToString:@"Save Again..."])
            ? 116.0
            : 172.0;
        if (_saveToYouTubeButton != nil) {
            [_saveToYouTubeButton setFrame:NSMakeRect(w - saveW, 2.0, saveW, 22.0)];
        }
        if (_rightHeaderTitleField != nil) {
            titleX = (_rightBackButton != nil && ![_rightBackButton isHidden]) ? 70.0 : 6.0;
            if (_artistTabControl != nil && ![_artistTabControl isHidden]) {
                titleW = w - titleX - tabW - 6.0;
            } else if (_saveToYouTubeButton != nil && ![_saveToYouTubeButton isHidden]) {
                titleW = w - titleX - saveW - 8.0;
            } else {
                titleW = w - titleX - 4.0;
            }
            if (titleW < 20.0) {
                titleW = 20.0;
            }
            [_rightHeaderTitleField setFrame:NSMakeRect(titleX, 5.0, titleW, 16.0)];
        }
    }
    [_rightScroll setFrame:NSMakeRect(0.0, 0.0, w, (h > barH ? (h - barH) : 0.0))];
}

- (void)_updateRightHeaderBar {
    BOOL showLocal;
    BOOL showBar;
    BOOL showTabs;
    BOOL showBack;
    NSString *title;

    [self _broadcastPlaybackStateForce:NO];
    if (_rightHeaderBar == nil) {
        return;
    }
    showLocal = (_viewingLocalPlaylistID != nil
                 && [_localPlaylists playlistWithID:_viewingLocalPlaylistID] != nil);
    showBar = (_viewingArtist || _viewingOpenedAlbum || showLocal);
    showTabs = _viewingArtist;
    showBack = (_viewingArtist || _viewingOpenedAlbum);

    [_rightHeaderBar setHidden:!showBar];
    if (_rightBackButton != nil) {
        [_rightBackButton setHidden:!showBack];
    }
    if (_artistTabControl != nil) {
        [_artistTabControl setHidden:!showTabs];
        if (showTabs) {
            [_artistTabControl setSelectedSegment:(_artistShowingAlbums ? 1 : 0)];
        }
    }
    if (_saveToYouTubeButton != nil) {
        [_saveToYouTubeButton setHidden:!showLocal];
        if (showLocal) {
            BOOL alreadySaved = [_localPlaylists isPlaylistSavedToYouTube:_viewingLocalPlaylistID];
            BOOL saveUncertain = [_localPlaylists isPlaylistSaveUncertain:_viewingLocalPlaylistID];
            BOOL canClick = (_canSavePlaylists && !_savingPlaylist
                             && _accountName != nil && [_accountName length] > 0
                             && [[_localPlaylists tracksForPlaylistID:_viewingLocalPlaylistID] count] > 0);
            [_saveToYouTubeButton setTitle:((alreadySaved || saveUncertain)
                ? @"Save Again..."
                : @"Save to YouTube Music...")];
            [_saveToYouTubeButton setEnabled:canClick];
        }
    }
    if (showBar && _rightHeaderTitleField != nil) {
        if (_viewingArtist) {
            title = (_currentArtistName != nil ? _currentArtistName : @"");
        } else if (showLocal) {
            NSUInteger cnt = [[_localPlaylists tracksForPlaylistID:_viewingLocalPlaylistID] count];
            NSInteger durSec = [_localPlaylists totalDurationSecondsForPlaylistID:_viewingLocalPlaylistID];
            int mins = (int)((durSec + 30) / 60);
            title = [NSString stringWithFormat:@"%lu %@, %d min",
                (unsigned long)cnt,
                (cnt == 1 ? @"song" : @"songs"),
                mins];
        } else {
            title = (_openedAlbumTitle != nil ? _openedAlbumTitle : @"Album");
        }
        [_rightHeaderTitleField setStringValue:title];
    }
    [self _layoutRightPane];
}

- (void)_setStatus:(NSString *)text isError:(BOOL)isError {
    if (_statusField == nil) {
        return;
    }
    [_statusField setStringValue:(text != nil ? text : @"")];
    if (isError) {
        [_statusField setTextColor:[NSColor colorWithCalibratedRed:0.65
                                                             green:0.08
                                                              blue:0.08
                                                             alpha:1.0]];
    } else {
        [_statusField setTextColor:[NSColor colorWithCalibratedWhite:0.20 alpha:1.0]];
    }
}

- (void)_updateCoverArt {
    NSString *coverURL;
    NSString *tid;

    if (_coverView == nil) {
        return;
    }
    coverURL = [_player currentCoverURL];
    if (coverURL == nil || [coverURL length] == 0) {
        if (_loadedCoverURL != nil || _currentRawCover != nil) {
            [_api invalidatePendingCoverRequests];
            [_loadedCoverURL release];
            _loadedCoverURL = nil;
            [_currentRawCover release];
            _currentRawCover = nil;
            [_coverView setSourceImage:nil];
            [self _updateCoverPreviewWindow];
        }
        return;
    }
    if (_loadedCoverURL != nil && [_loadedCoverURL isEqualToString:coverURL]) {
        [self _updateCoverPreviewWindow];
        return;
    }

    [_loadedCoverURL release];
    _loadedCoverURL = [coverURL copy];
    [_currentRawCover release];
    _currentRawCover = nil;
    [_coverView setSourceImage:nil];
    [self _updateCoverPreviewWindow];
    tid = [_player currentTrackID];
    [_api fetchCoverAtPath:coverURL
                   trackID:tid
                    target:self
                    action:@selector(_coverFinished:)];
}

- (void)_coverFinished:(G4ApiResult *)result {
    NSImage *img;

    if (_coverView == nil) {
        return;
    }
    if (![result ok] || [result rawData] == nil) {
        [_currentRawCover release];
        _currentRawCover = nil;
        [_coverView setSourceImage:nil];
        [self _updateCoverPreviewWindow];
        return;
    }
    img = [[[NSImage alloc] initWithData:[result rawData]] autorelease];
    [_currentRawCover release];
    _currentRawCover = [img retain];
    [_coverView setSourceImage:_currentRawCover];
    [self _updateCoverPreviewWindow];
}

- (void)_updateProgressDisplayForce:(BOOL)force {
    G4PlayerState st;
    double cur;
    double dur;
    double rem;

    if (_progressSlider == nil) {
        return;
    }
    /* Never overwrite slider while user is dragging it (unless forced on release) */
    if (!force && [_progressSlider isTracking]) {
        return;
    }
    st = [_player state];
    cur = [_player currentTimeSeconds];
    dur = [_player durationSeconds];

    if (st == G4PlayerStateStopped || dur <= 0.0) {
        [_progressSlider setEnabled:NO];
        [_progressSlider setMinValue:0.0];
        [_progressSlider setMaxValue:1.0];
        [_progressSlider setDoubleValue:0.0];
        [_elapsedField setStringValue:@"0:00"];
        [_remainingField setStringValue:@"-0:00"];
        return;
    }

    if (cur < 0.0) {
        cur = 0.0;
    }
    if (cur > dur) {
        cur = dur;
    }
    rem = dur - cur;
    if (rem < 0.0) {
        rem = 0.0;
    }

    [_progressSlider setMinValue:0.0];
    [_progressSlider setMaxValue:dur];
    [_progressSlider setDoubleValue:cur];
    [_progressSlider setEnabled:(st == G4PlayerStatePlaying || st == G4PlayerStatePaused)];
    [_elapsedField setStringValue:[self _formatClockSeconds:cur negative:NO]];
    [_remainingField setStringValue:[self _formatClockSeconds:rem negative:YES]];
}

- (void)_updateNowPlayingDisplay {
    G4PlayerState st;
    NSDictionary *track;
    NSString *title;
    NSString *artist;
    NSString *summary;
    NSString *dash;

    st = [_player state];
    if (st == G4PlayerStatePlaying || st == G4PlayerStateLoading) {
        [_playButton setSymbol:G4SymbolPause];
    } else {
        [_playButton setSymbol:G4SymbolPlay];
    }

    track = [_player currentTrack];
    summary = [_player statusSummary];
    if (track == nil || st == G4PlayerStateStopped) {
        [_nowTitleField setStringValue:@"G4 Music"];
        [_nowSubField setStringValue:summary];
    } else {
        title = [track objectForKey:@"title"];
        artist = [track objectForKey:@"artist"];
        [_nowTitleField setStringValue:(title != nil ? title : @"")];
        if (artist != nil && [artist length] > 0) {
            dash = [NSString stringWithUTF8String:" \xE2\x80\x94 "];
            [_nowSubField setStringValue:
                [NSString stringWithFormat:@"%@%@%@", artist, dash, summary]];
        } else {
            [_nowSubField setStringValue:summary];
        }
    }

    [self _updateCoverArt];
    [self _updateProgressDisplayForce:NO];
    [_trackTable reloadData];
    [self _broadcastPlaybackStateForce:NO];
}

/* --- Distributed IPC (Step 2: G4 Chat actions & playback state) --- */

- (NSDictionary *)currentPlaybackStateDictionary {
    G4PlayerState st = [_player state];
    NSString *stateStr = @"stopped";
    NSDictionary *track = [_player currentTrack];
    NSString *title = @"";
    NSString *artist = @"";
    int volPct;

    if (st == G4PlayerStateLoading) {
        stateStr = @"loading";
    } else if (st == G4PlayerStatePlaying) {
        stateStr = @"playing";
    } else if (st == G4PlayerStatePaused) {
        stateStr = @"paused";
    }

    if (track != nil && st != G4PlayerStateStopped) {
        id t = [track objectForKey:@"title"];
        id a = [track objectForKey:@"artist"];
        if (t != nil && [t isKindOfClass:[NSString class]]) {
            title = (NSString *)t;
        }
        if (a != nil && [a isKindOfClass:[NSString class]]) {
            artist = (NSString *)a;
        }
    }

    volPct = (int)([_player volume] * 100.0f + 0.5f);
    if (volPct < 0) {
        volPct = 0;
    }
    if (volPct > 100) {
        volPct = 100;
    }

    {
        NSArray *allLocals = [_localPlaylists playlists];
        NSMutableArray *localTitles = [NSMutableArray arrayWithCapacity:[allLocals count]];
        NSUInteger li;
        NSString *selTitle = @"";
        NSString *lastTitle = @"";
        NSDictionary *selPl = (_viewingLocalPlaylistID != nil)
            ? [_localPlaylists playlistWithID:_viewingLocalPlaylistID]
            : nil;
        NSDictionary *lastPl = (_lastChatLocalPlaylistID != nil)
            ? [_localPlaylists playlistWithID:_lastChatLocalPlaylistID]
            : nil;

        for (li = 0; li < [allLocals count] && li < G4_IPC_MAX_LOCAL_PLAYLISTS_IPC; li++) {
            NSDictionary *pl = [allLocals objectAtIndex:li];
            id pt = [pl objectForKey:@"title"];
            if (pt != nil && [pt isKindOfClass:[NSString class]] && [(NSString *)pt length] > 0) {
                [localTitles addObject:pt];
            }
        }
        if (selPl != nil && [[selPl objectForKey:@"title"] isKindOfClass:[NSString class]]) {
            selTitle = [selPl objectForKey:@"title"];
        }
        if (lastPl != nil && [[lastPl objectForKey:@"title"] isKindOfClass:[NSString class]]) {
            lastTitle = [lastPl objectForKey:@"title"];
        }

        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ready",
            stateStr, @"state",
            title, @"title",
            artist, @"artist",
            [NSNumber numberWithInt:volPct], @"volume",
            localTitles, @"local_playlists",
            selTitle, @"selected_playlist",
            lastTitle, @"last_playlist",
            nil];
    }
}

- (void)_broadcastPlaybackStateForce:(BOOL)force {
    NSDictionary *info;
    NSArray *localTitles;
    NSString *key;

    if (!_ipcRegistered) {
        return;
    }
    info = [self currentPlaybackStateDictionary];
    localTitles = [info objectForKey:@"local_playlists"];
    key = [NSString stringWithFormat:@"%@|%@|%@|%@|%@|%@|%@",
        [info objectForKey:@"state"],
        [info objectForKey:@"title"],
        [info objectForKey:@"artist"],
        [info objectForKey:@"volume"],
        [info objectForKey:@"selected_playlist"],
        [info objectForKey:@"last_playlist"],
        (localTitles != nil ? [localTitles componentsJoinedByString:@"\x1f"] : @"")];
    if (!force && _lastBroadcastStateKey != nil && [_lastBroadcastStateKey isEqualToString:key]) {
        return;
    }
    [_lastBroadcastStateKey release];
    _lastBroadcastStateKey = [key copy];
    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:G4_IPC_MUSIC_STATE_NOTE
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
                name:G4_IPC_MUSIC_COMMAND_NOTE
              object:nil
  suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    [dnc addObserver:self
            selector:@selector(_handleDistributedPingNote:)
                name:G4_IPC_MUSIC_PING_NOTE
              object:nil
  suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    _ipcRegistered = YES;
    [self _broadcastPlaybackStateForce:YES];
}

- (void)unregisterIPC {
    NSDistributedNotificationCenter *dnc;
    NSDictionary *bye;

    if (!_ipcRegistered) {
        return;
    }
    _ipcRegistered = NO;
    dnc = [NSDistributedNotificationCenter defaultCenter];
    [dnc removeObserver:self];
    bye = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ready",
        @"not_running", @"state",
        @"", @"title",
        @"", @"artist",
        nil];
    [dnc postNotificationName:G4_IPC_MUSIC_STATE_NOTE
                       object:nil
                     userInfo:bye
           deliverImmediately:YES];
}

- (void)_handleDistributedPingNote:(NSNotification *)note {
    (void)note;
    [self _broadcastPlaybackStateForce:YES];
}

- (void)_handleDistributedCommandNote:(NSNotification *)note {
    if (note == nil) {
        return;
    }
    [self handleRemoteCommandDictionary:[note userInfo]];
}

- (BOOL)handleRemoteCommandDictionary:(NSDictionary *)info {
    NSString *act = nil;
    NSString *query = nil;
    int vol = 0;
    NSString *plTitle = nil;
    int plMinutes = 0;
    NSArray *plSongs = nil;
    NSString *addTitle = nil;
    BOOL hasAddMinutes = NO;
    int addMinutes = 0;
    NSArray *addSongs = nil;

    if (G4IPCValidateMusicPlaylistCommand(info, &plTitle, &plMinutes, &plSongs)) {
        G4LogWrite(@"ipc_command action=music_playlist minutes=%d songs=%ld",
            plMinutes, (long)[plSongs count]);
        [self startPlaylistBuildWithTitle:plTitle minutes:plMinutes songs:plSongs];
        if (_window != nil) {
            [_window makeKeyAndOrderFront:nil];
        }
        return YES;
    }

    if (G4IPCValidateMusicPlaylistAddCommand(info, &addTitle, &hasAddMinutes, &addMinutes, &addSongs)) {
        G4LogWrite(@"ipc_command action=music_playlist_add has_title=%d has_minutes=%d minutes=%d songs=%ld",
            (addTitle != nil ? 1 : 0),
            (hasAddMinutes ? 1 : 0),
            addMinutes,
            (long)[addSongs count]);
        [self startPlaylistAddWithTitle:addTitle
                             hasMinutes:hasAddMinutes
                                minutes:addMinutes
                                  songs:addSongs];
        if (_window != nil) {
            [_window makeKeyAndOrderFront:nil];
        }
        return YES;
    }

    if (!G4IPCValidateMusicCommand(info, &act, &query, &vol)) {
        return NO;
    }

    G4LogWrite(@"ipc_command action=%@", act);

    if ([act isEqualToString:@"music_play"] || [act isEqualToString:@"music_search"]) {
        if (_searchKindControl != nil) {
            [_searchKindControl setSelectedSegment:0];
        }
        if (_searchField != nil) {
            [_searchField setStringValue:query];
        }
        [self performSearchQuery:query kind:@"songs"];
        _playFirstOnNextSearch = [act isEqualToString:@"music_play"];
        if (_window != nil) {
            [_window makeKeyAndOrderFront:nil];
        }
        return YES;
    }

    if ([act isEqualToString:@"music_pause"]) {
        G4PlayerState st = [_player state];
        if (st == G4PlayerStatePlaying || st == G4PlayerStateLoading) {
            [_player togglePlayPause];
        }
        return YES;
    }

    if ([act isEqualToString:@"music_resume"]) {
        G4PlayerState st = [_player state];
        if (st == G4PlayerStatePaused) {
            [_player togglePlayPause];
        } else if (st == G4PlayerStateStopped && [_player canRetryCurrentTrack]) {
            [_player retryCurrentTrack];
        }
        return YES;
    }

    if ([act isEqualToString:@"music_next"]) {
        [_player nextTrack];
        return YES;
    }

    if ([act isEqualToString:@"music_volume"]) {
        float fvol = (float)vol / 100.0f;
        [_player setVolume:fvol];
        if (_volumeSlider != nil) {
            [_volumeSlider setFloatValue:[_player volume]];
        }
        [self _broadcastPlaybackStateForce:NO];
        return YES;
    }

    return NO;
}

/* G4PlayerDelegate */
- (void)playerDidUpdateState:(G4Player *)player {
    (void)player;
    [self _updateNowPlayingDisplay];
}

- (void)playerDidUpdateProgress:(G4Player *)player {
    (void)player;
    [self _updateProgressDisplayForce:NO];
}

- (void)player:(G4Player *)player didReportMessage:(NSString *)message isError:(BOOL)isError {
    (void)player;
    [self _setStatus:message isError:isError];
}

- (NSString *)_formatDuration:(id)durObj {
    int total;
    int mins;
    int secs;

    if (durObj == nil || ![durObj respondsToSelector:@selector(intValue)]) {
        return @"";
    }
    total = [durObj intValue];
    if (total <= 0) {
        return @"";
    }
    mins = total / 60;
    secs = total % 60;
    return [NSString stringWithFormat:@"%d:%02d", mins, secs];
}

- (NSString *)_formatClockSeconds:(double)seconds negative:(BOOL)negative {
    int total;
    int mins;
    int secs;

    if (seconds < 0.0) {
        seconds = 0.0;
    }
    total = (int)(seconds + 0.5);
    mins = total / 60;
    secs = total % 60;
    if (negative) {
        return [NSString stringWithFormat:@"-%d:%02d", mins, secs];
    }
    return [NSString stringWithFormat:@"%d:%02d", mins, secs];
}

/* NSSplitView delegate (keep left pane >= 212 px) */
- (CGFloat)splitView:(NSSplitView *)sender
constrainMinCoordinate:(CGFloat)proposedMin
         ofSubviewAt:(NSInteger)offset {
    (void)sender;
    (void)offset;
    if (proposedMin < 212.0) {
        return 212.0;
    }
    return proposedMin;
}

- (CGFloat)splitView:(NSSplitView *)sender
constrainMaxCoordinate:(CGFloat)proposedMax
         ofSubviewAt:(NSInteger)offset {
    CGFloat maxLeft;

    (void)offset;
    maxLeft = NSWidth([sender bounds]) - 360.0;
    if (maxLeft < 212.0) {
        maxLeft = 212.0;
    }
    if (proposedMax > maxLeft) {
        return maxLeft;
    }
    return proposedMax;
}

- (void)splitView:(NSSplitView *)sender resizeSubviewsWithOldSize:(NSSize)oldSize {
    NSArray *subs;
    NSView *leftView;
    NSView *rightView;
    NSRect totalRect;
    CGFloat divWidth;
    CGFloat leftW;
    CGFloat rightW;
    CGFloat maxLeft;

    (void)oldSize;
    subs = [sender subviews];
    if ([subs count] < 2) {
        [sender adjustSubviews];
        return;
    }
    leftView = [subs objectAtIndex:0];
    rightView = [subs objectAtIndex:1];
    totalRect = [sender bounds];
    divWidth = [sender dividerThickness];

    leftW = NSWidth([leftView frame]);
    if (leftW < 212.0) {
        leftW = 212.0;
    }
    maxLeft = NSWidth(totalRect) - divWidth - 360.0;
    if (maxLeft < 212.0) {
        maxLeft = 212.0;
    }
    if (leftW > maxLeft) {
        leftW = maxLeft;
    }
    rightW = NSWidth(totalRect) - divWidth - leftW;
    if (rightW < 0.0) {
        rightW = 0.0;
    }

    [leftView setFrame:NSMakeRect(0.0, 0.0, leftW, NSHeight(totalRect))];
    [rightView setFrame:NSMakeRect(leftW + divWidth, 0.0, rightW, NSHeight(totalRect))];
    [self _layoutLeftPane];
    [self _layoutRightPane];
}

- (void)splitViewDidResizeSubviews:(NSNotification *)note {
    (void)note;
    [self _layoutLeftPane];
    [self _layoutRightPane];
}

/* NSTableView dataSource & delegate */
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    if (tableView == _playlistTable) {
        return (NSInteger)[_sidebarRows count];
    }
    if (tableView == _trackTable) {
        if (_listMode == G4ListModeAlbums) {
            return (NSInteger)[_albums count];
        }
        if (_listMode == G4ListModeArtists) {
            return (NSInteger)[_artists count];
        }
        return (NSInteger)[_tracks count];
    }
    return 0;
}

- (id)tableView:(NSTableView *)tableView
    objectValueForTableColumn:(NSTableColumn *)tableColumn
                          row:(NSInteger)row {
    NSString *ident;

    if (tableView == _playlistTable) {
        NSDictionary *entry = [self _sidebarRowAtIndex:row];
        NSString *title = (entry != nil ? [entry objectForKey:@"title"] : nil);
        return (title != nil ? title : @"");
    }

    if (tableView == _trackTable) {
        ident = [tableColumn identifier];
        if (_listMode == G4ListModeAlbums) {
            NSDictionary *alb;
            if (row < 0 || row >= (NSInteger)[_albums count]) {
                return @"";
            }
            alb = [_albums objectAtIndex:(NSUInteger)row];
            if ([ident isEqualToString:@"title"]) {
                NSString *v = [alb objectForKey:@"title"];
                return (v != nil ? v : @"");
            }
            if ([ident isEqualToString:@"artist"]) {
                NSString *v = [alb objectForKey:@"artist"];
                return (v != nil ? v : @"");
            }
            if ([ident isEqualToString:@"album"]) {
                id v = [alb objectForKey:@"year"];
                return (v != nil ? [NSString stringWithFormat:@"%@", v] : @"");
            }
            return @"";
        }
        if (_listMode == G4ListModeArtists) {
            NSDictionary *art;
            if (row < 0 || row >= (NSInteger)[_artists count]) {
                return @"";
            }
            art = [_artists objectAtIndex:(NSUInteger)row];
            if ([ident isEqualToString:@"title"]) {
                NSString *v = [art objectForKey:@"name"];
                return (v != nil ? v : @"");
            }
            return @"";
        }

        NSDictionary *t;
        if (row < 0 || row >= (NSInteger)[_tracks count]) {
            return @"";
        }
        t = [_tracks objectAtIndex:(NSUInteger)row];
        if ([ident isEqualToString:@"mark"]) {
            NSString *tid = [t objectForKey:@"id"];
            NSString *curID = [_player currentTrackID];
            G4PlayerState st = [_player state];
            if (curID != nil && tid != nil && [tid isEqualToString:curID]
                && st != G4PlayerStateStopped) {
                if (st == G4PlayerStateLoading) {
                    return [NSString stringWithUTF8String:"\xE2\x80\xA6"];
                }
                return [NSString stringWithUTF8String:"\xE2\x96\xB6"];
            }
            if ([[t objectForKey:@"cached"] boolValue]) {
                return [NSString stringWithUTF8String:"\xE2\x80\xA2"];
            }
            return @"";
        }
        if ([ident isEqualToString:@"title"]) {
            NSString *v = [t objectForKey:@"title"];
            return (v != nil ? v : @"");
        }
        if ([ident isEqualToString:@"artist"]) {
            NSString *v = [t objectForKey:@"artist"];
            return (v != nil ? v : @"");
        }
        if ([ident isEqualToString:@"album"]) {
            NSString *v = [t objectForKey:@"album"];
            return (v != nil ? v : @"");
        }
        if ([ident isEqualToString:@"duration"]) {
            return [self _formatDuration:[t objectForKey:@"duration"]];
        }
    }
    return @"";
}

- (void)tableView:(NSTableView *)tableView
   setObjectValue:(id)object
   forTableColumn:(NSTableColumn *)tableColumn
              row:(NSInteger)row {
    NSDictionary *entry;
    NSString *pid;

    (void)tableColumn;
    if (tableView != _playlistTable || object == nil || ![object isKindOfClass:[NSString class]]) {
        return;
    }
    entry = [self _sidebarRowAtIndex:row];
    if (entry == nil || ![[entry objectForKey:@"kind"] isEqualToString:@"local"]) {
        return;
    }
    pid = [entry objectForKey:@"id"];
    if (pid != nil) {
        [self renameLocalPlaylistID:pid toTitle:(NSString *)object];
    }
}

- (BOOL)tableView:(NSTableView *)tableView shouldSelectRow:(NSInteger)row {
    if (tableView == _playlistTable) {
        NSDictionary *entry = [self _sidebarRowAtIndex:row];
        if (entry != nil && [[entry objectForKey:@"kind"] isEqualToString:@"heading"]) {
            return NO;
        }
    }
    return YES;
}

- (BOOL)tableView:(NSTableView *)tableView
shouldEditTableColumn:(NSTableColumn *)tableColumn
              row:(NSInteger)row {
    (void)tableColumn;
    if (tableView == _playlistTable) {
        NSDictionary *entry = [self _sidebarRowAtIndex:row];
        return (entry != nil && [[entry objectForKey:@"kind"] isEqualToString:@"local"]);
    }
    return NO;
}

- (void)controlTextDidEndEditing:(NSNotification *)note {
    if ([note object] == _playlistTable && _deferSidebarRefreshAfterEdit) {
        _deferSidebarRefreshAfterEdit = NO;
        [self _layoutLeftPane];
        [self _refreshSidebarPreservingSelection];
    }
}

- (void)tableView:(NSTableView *)tableView
  willDisplayCell:(id)cell
   forTableColumn:(NSTableColumn *)tableColumn
              row:(NSInteger)row {
    (void)tableColumn;
    if (tableView == _playlistTable) {
        NSDictionary *entry = [self _sidebarRowAtIndex:row];
        BOOL isHeading = (entry != nil && [[entry objectForKey:@"kind"] isEqualToString:@"heading"]);
        if (isHeading) {
            if ([cell respondsToSelector:@selector(setFont:)]) {
                [cell setFont:[NSFont boldSystemFontOfSize:10.0]];
            }
            if ([cell respondsToSelector:@selector(setTextColor:)]) {
                [cell setTextColor:[NSColor colorWithCalibratedWhite:0.42 alpha:1.0]];
            }
        } else {
            if ([cell respondsToSelector:@selector(setFont:)]) {
                [cell setFont:[NSFont systemFontOfSize:12.0]];
            }
            if ([cell respondsToSelector:@selector(setTextColor:)]) {
                [cell setTextColor:[NSColor controlTextColor]];
            }
        }
        return;
    }
    if (tableView == _trackTable && _listMode == G4ListModeSongs
        && row >= 0 && row < (NSInteger)[_tracks count]) {
        NSDictionary *t = [_tracks objectAtIndex:(NSUInteger)row];
        NSNumber *playable = [t objectForKey:@"playable"];
        if ([cell respondsToSelector:@selector(setTextColor:)]) {
            if (playable != nil && ![playable boolValue]) {
                [cell setTextColor:[NSColor disabledControlTextColor]];
            } else {
                [cell setTextColor:[NSColor controlTextColor]];
            }
        }
    } else if (tableView == _trackTable && _listMode != G4ListModeSongs) {
        if ([cell respondsToSelector:@selector(setTextColor:)]) {
            [cell setTextColor:[NSColor controlTextColor]];
        }
    }
}

- (NSMenu *)tableView:(NSTableView *)tableView contextMenuForRow:(NSInteger)row {
    NSMenu *menu;
    NSMenuItem *mi;

    if (tableView == _playlistTable) {
        NSDictionary *entry = [self _sidebarRowAtIndex:row];
        NSString *pid;
        if (entry == nil || ![[entry objectForKey:@"kind"] isEqualToString:@"local"]) {
            return nil;
        }
        pid = [entry objectForKey:@"id"];
        if (pid == nil) {
            return nil;
        }
        [_playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
                    byExtendingSelection:NO];
        menu = [[[NSMenu alloc] initWithTitle:@"Playlist"] autorelease];
        mi = [menu addItemWithTitle:@"Rename Playlist"
                             action:@selector(_contextRenameLocalPlaylist:)
                      keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:pid];
        mi = [menu addItemWithTitle:@"Delete Playlist..."
                             action:@selector(_contextDeleteLocalPlaylist:)
                      keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:pid];
        return menu;
    }

    if (tableView == _trackTable) {
        NSDictionary *track;
        if (_viewingLocalPlaylistID == nil || _listMode != G4ListModeSongs
            || row < 0 || row >= (NSInteger)[_tracks count]) {
            return nil;
        }
        [_trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
                 byExtendingSelection:NO];
        track = [_tracks objectAtIndex:(NSUInteger)row];
        menu = [[[NSMenu alloc] initWithTitle:@"Song"] autorelease];
        mi = [menu addItemWithTitle:@"Remove Song"
                             action:@selector(_contextRemoveLocalTrack:)
                      keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:track];
        return menu;
    }

    return nil;
}

- (BOOL)tableViewDidPressDeleteKey:(NSTableView *)tableView {
    if (tableView == _trackTable) {
        if (_viewingLocalPlaylistID != nil && _listMode == G4ListModeSongs) {
            NSInteger row = [_trackTable selectedRow];
            if (row >= 0 && row < (NSInteger)[_tracks count]) {
                [self removeTrackFromCurrentLocalPlaylist:[_tracks objectAtIndex:(NSUInteger)row]];
                return YES;
            }
        }
        return NO;
    }
    if (tableView == _playlistTable) {
        NSInteger row = [_playlistTable selectedRow];
        NSDictionary *entry = [self _sidebarRowAtIndex:row];
        if (entry != nil && [[entry objectForKey:@"kind"] isEqualToString:@"local"]) {
            [self deleteLocalPlaylistID:[entry objectForKey:@"id"] confirm:YES];
            return YES;
        }
    }
    return NO;
}

- (void)tableView:(NSTableView *)tableView didClickTableColumn:(NSTableColumn *)tableColumn {
    if (tableView == _trackTable && tableColumn != nil) {
        [self sortByColumnIdentifier:[tableColumn identifier]];
    }
}

- (void)tableViewSelectionDidChange:(NSNotification *)note {
    if ([note object] == _playlistTable && !_suppressSelectionLoad) {
        [self _loadSelectedPlaylistRefresh:NO];
    }
}

@end
