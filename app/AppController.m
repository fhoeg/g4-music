/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "AppController.h"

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

@interface AppController (Private)
- (NSTextField *)_makeLabelWithFrame:(NSRect)frame font:(NSFont *)font align:(NSTextAlignment)align;
- (void)_setStatus:(NSString *)text isError:(BOOL)isError;
- (void)_setAlbumMode:(BOOL)albumMode;
- (void)_resetSortState;
- (void)_applyCurrentSort;
- (void)_updateNowPlayingDisplay;
- (void)_updateProgressDisplayForce:(BOOL)force;
- (void)_updateCoverArt;
- (void)_updateCoverPreviewWindow;
- (CGFloat)_previewSideForScreen;
- (void)_playlistsFinished:(G4ApiResult *)result;
- (void)_playlistTracksFinished:(G4ApiResult *)result;
- (void)_searchFinished:(G4ApiResult *)result;
- (void)_albumTracksFinished:(G4ApiResult *)result;
- (void)_coverFinished:(G4ApiResult *)result;
- (void)_loadSelectedPlaylistRefresh:(BOOL)refresh;
- (NSString *)_selectedSearchKind;
- (NSString *)_formatDuration:(id)durObj;
- (NSString *)_formatClockSeconds:(double)seconds negative:(BOOL)negative;
@end

@implementation AppController

- (id)initWithApi:(G4Api *)api player:(G4Player *)player {
    self = [super init];
    if (self != nil) {
        _api = [api retain];
        _player = [player retain];
        [_player setDelegate:self];
        _playlists = [[NSMutableArray alloc] init];
        _tracks = [[NSMutableArray alloc] init];
        _albums = [[NSMutableArray alloc] init];
        _searchResultsTracks = [[NSMutableArray alloc] init];
        _searchResultsAlbums = [[NSMutableArray alloc] init];
        _searchResultsKind = [@"songs" copy];
        _lastSearchQuery = nil;
        _hasSearchResults = NO;
        _showingAlbums = NO;
        _viewingOpenedAlbum = NO;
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
    }
    return self;
}

- (void)dealloc {
    [_player setDelegate:nil];
    [_player release];
    [_api release];
    [_playlists release];
    [_tracks release];
    [_albums release];
    [_searchResultsTracks release];
    [_searchResultsAlbums release];
    [_searchResultsKind release];
    [_lastSearchQuery release];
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
- (NSArray *)playlists { return _playlists; }
- (NSArray *)tracks { return _tracks; }
- (NSArray *)albums { return _albums; }
- (BOOL)showingAlbums { return _showingAlbums; }
- (BOOL)hasSearchResults { return _hasSearchResults; }
- (NSString *)sortColumnID { return _sortColumnID; }
- (BOOL)sortAscending { return _sortAscending; }
- (NSSearchField *)searchField { return _searchField; }
- (NSSegmentedControl *)searchKindControl { return _searchKindControl; }
- (NSView *)leftPane { return _leftPane; }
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
    NSSearchFieldCell *sfc;
    NSScrollView *leftScroll;
    NSScrollView *rightScroll;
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
    [_searchKindControl setLabel:@"Videos" forSegment:2];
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

    leftScroll = [[[NSScrollView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(lpBounds), NSHeight(lpBounds) - 56.0)] autorelease];
    [leftScroll setHasVerticalScroller:YES];
    [leftScroll setHasHorizontalScroller:NO];
    [leftScroll setAutohidesScrollers:YES];
    [leftScroll setBorderType:NSBezelBorder];
    [leftScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    _playlistTable = [[[NSTableView alloc] initWithFrame:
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
    [col setEditable:NO];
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
    [leftScroll setDocumentView:_playlistTable];
    [_leftPane addSubview:leftScroll];
    [_splitView addSubview:_leftPane];

    /* Right: Tracks / Albums */
    rightScroll = [[[NSScrollView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(cb) - leftWidth - 24.0, splitHeight)] autorelease];
    [rightScroll setHasVerticalScroller:YES];
    [rightScroll setHasHorizontalScroller:NO];
    [rightScroll setAutohidesScrollers:YES];
    [rightScroll setBorderType:NSBezelBorder];
    [rightScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    _trackTable = [[[NSTableView alloc] initWithFrame:
        NSMakeRect(0.0, 0.0, NSWidth(cb) - leftWidth - 26.0, splitHeight)] autorelease];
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
    [rightScroll setDocumentView:_trackTable];
    [_splitView addSubview:rightScroll];
    [_splitView adjustSubviews];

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
    [self loadInitialPlaylists];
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
        return @"videos";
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
    [_lastSearchQuery release];
    _lastSearchQuery = [query copy];
    _searchInFlight = YES;
    _loadingTracks = YES;
    _viewingOpenedAlbum = NO;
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

    _searchInFlight = NO;
    _loadingTracks = NO;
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

    if ([kind isEqualToString:@"albums"]) {
        NSArray *list = [plist objectForKey:@"albums"];
        if (list != nil && [list isKindOfClass:[NSArray class]]) {
            [_searchResultsAlbums addObjectsFromArray:list];
        }
        G4LogWrite(@"search_loaded kind=albums count=%ld",
            (long)[_searchResultsAlbums count]);
    } else {
        NSArray *list = [plist objectForKey:@"tracks"];
        if (list != nil && [list isKindOfClass:[NSArray class]]) {
            [_searchResultsTracks addObjectsFromArray:list];
        }
        G4LogWrite(@"search_loaded kind=%@ count=%ld",
            kind, (long)[_searchResultsTracks count]);
    }

    _hasSearchResults = YES;
    _viewingOpenedAlbum = NO;
    [_playlistTable reloadData];
    _suppressSelectionLoad = YES;
    [_playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0]
                byExtendingSelection:NO];
    _suppressSelectionLoad = NO;
    [self showSearchResults];
}

- (void)showSearchResults {
    if (!_hasSearchResults) {
        return;
    }
    [_api invalidatePendingListRequests];
    _searchInFlight = NO;
    _viewingOpenedAlbum = NO;
    [self _resetSortState];
    if ([_searchResultsKind isEqualToString:@"albums"]) {
        [_albums removeAllObjects];
        [_albums addObjectsFromArray:_searchResultsAlbums];
        [self _setAlbumMode:YES];
        [_trackTable reloadData];
        [self _setStatus:[NSString stringWithFormat:@"%ld albums (double-click to open)",
            (long)[_albums count]] isError:NO];
    } else {
        [_tracks removeAllObjects];
        [_tracks addObjectsFromArray:_searchResultsTracks];
        [self _setAlbumMode:NO];
        [_trackTable reloadData];
        [self _setStatus:[NSString stringWithFormat:@"%ld results",
            (long)[_tracks count]] isError:NO];
    }
}

- (void)openAlbumAtRow:(NSInteger)row {
    NSDictionary *album;
    NSString *albumID;

    if (!_showingAlbums || row < 0 || row >= (NSInteger)[_albums count]) {
        return;
    }
    album = [_albums objectAtIndex:(NSUInteger)row];
    albumID = [album objectForKey:@"id"];
    if (albumID == nil || [albumID length] == 0) {
        return;
    }
    _searchInFlight = NO;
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
    _viewingOpenedAlbum = YES;
    [self _resetSortState];
    [self _setAlbumMode:NO];
    [_trackTable reloadData];
    G4LogWrite(@"album_loaded id=%@ tracks=%ld",
        ([result contextID] != nil ? [result contextID] : @"none"),
        (long)[_tracks count]);
    [self _setStatus:[NSString stringWithFormat:@"%ld songs in album (click Search Results to go back)",
        (long)[_tracks count]] isError:NO];
}

- (void)_playlistsFinished:(G4ApiResult *)result {
    NSArray *list;
    NSInteger selectRow;
    NSInteger offset;
    NSUInteger i;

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
    [_playlistTable reloadData];

    if (_searchInFlight) {
        /* Do not overwrite or cancel a search started while playlists were loading */
        _refreshAfterPlaylists = NO;
        return;
    }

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

    offset = (_hasSearchResults ? 1 : 0);
    if (_hasSearchResults && [_playlistTable selectedRow] == 0) {
        _refreshAfterPlaylists = NO;
        [self _setStatus:[NSString stringWithFormat:@"Library reloaded (%ld playlists)",
            (long)[_playlists count]] isError:NO];
        return;
    }

    selectRow = offset;
    if (_selectedPlaylistID != nil) {
        for (i = 0; i < [_playlists count]; i++) {
            NSDictionary *pl = [_playlists objectAtIndex:i];
            if ([[pl objectForKey:@"id"] isEqualToString:_selectedPlaylistID]) {
                selectRow = offset + (NSInteger)i;
                break;
            }
        }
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
    NSInteger plIndex;
    NSDictionary *pl;
    NSString *pid;

    row = [_playlistTable selectedRow];
    if (row < 0) {
        return;
    }
    if (_hasSearchResults && row == 0) {
        [self showSearchResults];
        return;
    }

    plIndex = row - (_hasSearchResults ? 1 : 0);
    if (plIndex < 0 || plIndex >= (NSInteger)[_playlists count]) {
        return;
    }
    pl = [_playlists objectAtIndex:(NSUInteger)plIndex];
    pid = [pl objectForKey:@"id"];
    if (pid == nil || [pid length] == 0) {
        return;
    }

    [_selectedPlaylistID release];
    _selectedPlaylistID = [pid copy];
    _searchInFlight = NO;
    _viewingOpenedAlbum = NO;
    _loadingTracks = YES;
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
    _viewingOpenedAlbum = NO;
    [self _resetSortState];
    [self _setAlbumMode:NO];
    G4LogWrite(@"playlist_loaded id=%@ tracks=%ld",
        ([result contextID] != nil ? [result contextID] : @"none"),
        (long)[_tracks count]);
    [_trackTable reloadData];
    [self _setStatus:[NSString stringWithFormat:@"%ld songs", (long)[_tracks count]]
             isError:NO];
}

- (void)playlistClicked:(id)sender {
    NSInteger row;

    (void)sender;
    row = [_playlistTable clickedRow];
    if (_hasSearchResults && row == 0 && _viewingOpenedAlbum) {
        [self showSearchResults];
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
        if (_showingAlbums) {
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
}

- (void)trackDoubleClicked:(id)sender {
    NSInteger row;

    (void)sender;
    row = [_trackTable clickedRow];
    if (row < 0) {
        return;
    }
    if (_showingAlbums) {
        [self openAlbumAtRow:row];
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

    activeList = (_showingAlbums ? _albums : _tracks);
    selectedObj = nil;
    if (_trackTable != nil) {
        selRow = [_trackTable selectedRow];
        if (selRow >= 0 && selRow < (NSInteger)[activeList count]) {
            selectedObj = [activeList objectAtIndex:(NSUInteger)selRow];
        }
    }

    ctx.ascending = _sortAscending;
    if (_showingAlbums) {
        if ([_sortColumnID isEqualToString:@"album"]) {
            ctx.key = @"year";
            ctx.numeric = YES;
        } else {
            ctx.key = _sortColumnID;
            ctx.numeric = NO;
        }
        sorted = [_albums sortedArrayUsingFunction:G4CompareDictRows context:&ctx];
        [_albums setArray:sorted];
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
    if (_showingAlbums && [ident isEqualToString:@"duration"]) {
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

- (void)_setAlbumMode:(BOOL)albumMode {
    NSTableColumn *titleCol;
    NSTableColumn *artistCol;
    NSTableColumn *albumCol;
    NSTableColumn *durCol;

    _showingAlbums = albumMode;
    if (_trackTable == nil) {
        return;
    }
    titleCol = [_trackTable tableColumnWithIdentifier:@"title"];
    artistCol = [_trackTable tableColumnWithIdentifier:@"artist"];
    albumCol = [_trackTable tableColumnWithIdentifier:@"album"];
    durCol = [_trackTable tableColumnWithIdentifier:@"duration"];

    if (albumMode) {
        [[titleCol headerCell] setStringValue:@"Album"];
        [[artistCol headerCell] setStringValue:@"Artist"];
        [[albumCol headerCell] setStringValue:@"Year"];
        [[durCol headerCell] setStringValue:@""];
    } else {
        [[titleCol headerCell] setStringValue:@"Title"];
        [[artistCol headerCell] setStringValue:@"Artist"];
        [[albumCol headerCell] setStringValue:@"Album"];
        [[durCol headerCell] setStringValue:@"Time"];
    }
    [[_trackTable headerView] setNeedsDisplay:YES];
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
}

/* NSTableView dataSource & delegate */
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    if (tableView == _playlistTable) {
        return (NSInteger)[_playlists count] + (_hasSearchResults ? 1 : 0);
    }
    if (tableView == _trackTable) {
        if (_showingAlbums) {
            return (NSInteger)[_albums count];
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
        NSInteger plIdx;
        NSDictionary *pl;
        NSString *title;

        if (_hasSearchResults && row == 0) {
            return @"Search Results";
        }
        plIdx = row - (_hasSearchResults ? 1 : 0);
        if (plIdx < 0 || plIdx >= (NSInteger)[_playlists count]) {
            return @"";
        }
        pl = [_playlists objectAtIndex:(NSUInteger)plIdx];
        title = [pl objectForKey:@"title"];
        return (title != nil ? title : @"");
    }

    if (tableView == _trackTable) {
        ident = [tableColumn identifier];
        if (_showingAlbums) {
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
  willDisplayCell:(id)cell
   forTableColumn:(NSTableColumn *)tableColumn
              row:(NSInteger)row {
    (void)tableColumn;
    if (tableView == _trackTable && !_showingAlbums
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
    } else if (tableView == _trackTable && _showingAlbums) {
        if ([cell respondsToSelector:@selector(setTextColor:)]) {
            [cell setTextColor:[NSColor controlTextColor]];
        }
    }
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
