/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import <QTKit/QTKit.h>

NSString *const QTMovieDidEndNotification = @"QTMovieDidEndNotification";
NSString *const QTMovieLoadStateDidChangeNotification = @"QTMovieLoadStateDidChangeNotification";
NSString *const QTMovieLoadStateAttribute = @"QTMovieLoadStateAttribute";

static NSMutableArray *gOpenedURLs = nil;
static NSMutableArray *gSeekHistory = nil;
static QTMovie *gLastMovie = nil;
static int gPlayCount = 0;
static BOOL gFailNextOpen = NO;
static double gDefaultDuration = 180.0;
static long gInitialLoadState = QTMovieLoadStateComplete;
static BOOL gDeallocDuringDidEnd = NO;

QTTime QTMakeTime(long long timeValue, long timeScale) {
    QTTime t;
    t.timeValue = timeValue;
    t.timeScale = timeScale;
    t.flags = 0;
    return t;
}

NSString *QTStringFromTime(QTTime time) {
    double sec = (time.timeScale != 0) ? ((double)time.timeValue / (double)time.timeScale) : 0.0;
    int total = (int)(sec + 0.5);
    return [NSString stringWithFormat:@"%d:%02d", total / 60, total % 60];
}

void FakeQTKitReset(void) {
    [gOpenedURLs release];
    gOpenedURLs = [[NSMutableArray alloc] init];
    [gSeekHistory release];
    gSeekHistory = [[NSMutableArray alloc] init];
    gLastMovie = nil;
    gPlayCount = 0;
    gFailNextOpen = NO;
    gDefaultDuration = 180.0;
    gInitialLoadState = QTMovieLoadStateComplete;
    gDeallocDuringDidEnd = NO;
}

void FakeQTKitSetFailNextOpen(BOOL shouldFail) {
    gFailNextOpen = shouldFail;
}

void FakeQTKitSetDefaultDuration(double seconds) {
    gDefaultDuration = seconds;
}

void FakeQTKitSetInitialLoadState(long loadState) {
    gInitialLoadState = loadState;
}

QTMovie *FakeQTKitLastMovie(void) {
    return gLastMovie;
}

NSArray *FakeQTKitOpenedURLs(void) {
    return (gOpenedURLs != nil ? gOpenedURLs : [NSArray array]);
}

NSArray *FakeQTKitSeekHistory(void) {
    return (gSeekHistory != nil ? gSeekHistory : [NSArray array]);
}

int FakeQTKitPlayCount(void) {
    return gPlayCount;
}

BOOL FakeQTKitDeallocatedDuringDidEnd(void) {
    return gDeallocDuringDidEnd;
}

@implementation QTMovie

+ (id)movieWithURL:(NSURL *)url error:(NSError **)errorPtr {
    return [[[self alloc] initWithURL:url error:errorPtr] autorelease];
}

- (id)initWithURL:(NSURL *)url error:(NSError **)errorPtr {
    if (gFailNextOpen || url == nil) {
        gFailNextOpen = NO;
        if (errorPtr != NULL) {
            *errorPtr = [NSError errorWithDomain:@"FakeQTKit" code:-1 userInfo:nil];
        }
        [self release];
        return nil;
    }
    self = [super init];
    if (self != nil) {
        _url = [url retain];
        _playing = NO;
        _rate = 0.0f;
        _volume = 1.0f;
        _loadState = gInitialLoadState;
        _inDidEndNotification = NO;
        _currentTime = QTMakeTime(0, 1000);
        _duration = QTMakeTime((long long)(gDefaultDuration * 1000.0), 1000);

        if (gOpenedURLs == nil) {
            gOpenedURLs = [[NSMutableArray alloc] init];
        }
        [gOpenedURLs addObject:[url absoluteString]];
        gLastMovie = self;
    }
    return self;
}

- (void)dealloc {
    if (_inDidEndNotification) {
        gDeallocDuringDidEnd = YES;
    }
    if (gLastMovie == self) {
        gLastMovie = nil;
    }
    [_url release];
    [super dealloc];
}

- (void)play {
    _playing = YES;
    _rate = 1.0f;
    gPlayCount += 1;
}

- (void)stop {
    _playing = NO;
    _rate = 0.0f;
}

- (float)rate { return _rate; }

- (void)setRate:(float)rate {
    _rate = rate;
    _playing = (rate != 0.0f);
}

- (float)volume { return _volume; }

- (void)setVolume:(float)volume {
    _volume = volume;
}

- (QTTime)currentTime { return _currentTime; }

- (void)setCurrentTime:(QTTime)time {
    double sec = (time.timeScale != 0) ? ((double)time.timeValue / (double)time.timeScale) : 0.0;
    _currentTime = time;
    if (gSeekHistory == nil) {
        gSeekHistory = [[NSMutableArray alloc] init];
    }
    [gSeekHistory addObject:[NSNumber numberWithDouble:sec]];
}

- (QTTime)duration { return _duration; }

- (id)attributeForKey:(NSString *)attributeKey {
    if ([attributeKey isEqualToString:QTMovieLoadStateAttribute]) {
        return [NSNumber numberWithLong:_loadState];
    }
    return nil;
}

- (NSURL *)fakeURL { return _url; }
- (BOOL)fakeIsPlaying { return _playing; }

- (void)fakeSetCurrentSeconds:(double)sec {
    _currentTime = QTMakeTime((long long)(sec * 1000.0), 1000);
}

- (void)fakeSetDurationSeconds:(double)sec {
    _duration = QTMakeTime((long long)(sec * 1000.0), 1000);
}

- (void)fakeSetLoadState:(long)loadState {
    _loadState = loadState;
    [[NSNotificationCenter defaultCenter]
        postNotificationName:QTMovieLoadStateDidChangeNotification
                      object:self];
}

- (void)fakeTriggerDidEnd {
    /* Notice: we do NOT retain self here so an unsafe synchronous [_movie release]
     * inside the notification handler would deallocate self while _inDidEndNotification
     * is YES and trip FakeQTKitDeallocatedDuringDidEnd()! */
    _inDidEndNotification = YES;
    _playing = NO;
    _rate = 0.0f;
    [[NSNotificationCenter defaultCenter]
        postNotificationName:QTMovieDidEndNotification
                      object:self];
    _inDidEndNotification = NO;
}

@end

@implementation QTMovieView

- (id)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        _movie = nil;
        _controllerVisible = YES;
        _preservesAspectRatio = YES;
        _editable = NO;
        _fillColor = [[NSColor blackColor] retain];
    }
    return self;
}

- (void)dealloc {
    [_movie release];
    [_fillColor release];
    [super dealloc];
}

- (QTMovie *)movie { return _movie; }

- (void)setMovie:(QTMovie *)movie {
    if (_movie != movie) {
        [_movie release];
        _movie = [movie retain];
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)isControllerVisible { return _controllerVisible; }

- (void)setControllerVisible:(BOOL)controllerVisible {
    _controllerVisible = controllerVisible;
    [self setNeedsDisplay:YES];
}

- (BOOL)preservesAspectRatio { return _preservesAspectRatio; }

- (void)setPreservesAspectRatio:(BOOL)preservesAspectRatio {
    _preservesAspectRatio = preservesAspectRatio;
    [self setNeedsDisplay:YES];
}

- (BOOL)isEditable { return _editable; }

- (void)setEditable:(BOOL)editable {
    _editable = editable;
}

- (NSColor *)fillColor { return _fillColor; }

- (void)setFillColor:(NSColor *)fillColor {
    if (_fillColor != fillColor) {
        [_fillColor release];
        _fillColor = [fillColor retain];
        [self setNeedsDisplay:YES];
    }
}

- (void)play:(id)sender {
    (void)sender;
    if (_movie != nil) {
        [_movie play];
    }
}

- (void)pause:(id)sender {
    (void)sender;
    if (_movie != nil) {
        [_movie stop];
    }
}

- (void)drawRect:(NSRect)rect {
    NSColor *bg = (_fillColor != nil ? _fillColor : [NSColor blackColor]);
    [bg set];
    NSRectFill(rect);
    if (_controllerVisible) {
        NSRect b = [self bounds];
        if (NSHeight(b) > 16.0) {
            [[NSColor colorWithCalibratedWhite:0.22 alpha:1.0] set];
            NSRectFill(NSMakeRect(0.0, 0.0, NSWidth(b), 16.0));
        }
    }
}

@end
