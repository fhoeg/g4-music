/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "Api.h"
#import <CoreFoundation/CoreFoundation.h>
#include <stdarg.h>

static NSString *gLogPath = nil;
static NSLock *gLogLock = nil;

static void G4EnsureLogLock(void) {
    if (gLogLock == nil) {
        gLogLock = [[NSLock alloc] init];
    }
}

void G4LogInit(NSString *logPath, NSString *version, NSString *baseURL) {
    G4LogInitWithAppName(@"G4 Music", logPath, version, baseURL);
}

void G4LogInitWithAppName(NSString *appName, NSString *logPath, NSString *version, NSString *baseURL) {
    NSString *path;
    NSString *dir;
    NSString *useName;
    NSFileManager *fm;
    NSString *header;
    NSData *data;

    G4EnsureLogLock();
    [gLogLock lock];
    useName = (appName != nil && [appName length] > 0) ? appName : @"G4 Music";
    path = logPath;
    if (path == nil || [path length] == 0) {
        if ([useName isEqualToString:@"G4 Video"]) {
            path = [NSHomeDirectory() stringByAppendingPathComponent:
                @"Library/Logs/G4Video.log"];
        } else if ([useName isEqualToString:@"G4 Chat"]) {
            path = [NSHomeDirectory() stringByAppendingPathComponent:
                @"Library/Logs/G4Chat.log"];
        } else {
            path = [NSHomeDirectory() stringByAppendingPathComponent:
                @"Library/Logs/G4Music.log"];
        }
    }
    [gLogPath release];
    gLogPath = [path copy];

    dir = [gLogPath stringByDeletingLastPathComponent];
    fm = [NSFileManager defaultManager];
    if ([dir length] > 0 && ![fm fileExistsAtPath:dir]) {
        [fm createDirectoryAtPath:dir attributes:[NSDictionary dictionary]];
    }

    header = [NSString stringWithFormat:@"=== %@ %@ started (base=%@) ===\n",
        useName,
        (version != nil ? version : @"unknown"),
        (baseURL != nil ? baseURL : @"")];
    data = [header dataUsingEncoding:NSUTF8StringEncoding];
    [fm createFileAtPath:gLogPath contents:data attributes:nil];
    [gLogLock unlock];
}

NSString *G4LogCurrentPath(void) {
    return gLogPath;
}

void G4LogWrite(NSString *format, ...) {
    va_list ap;
    NSString *msg;
    NSString *stamp;
    NSString *line;
    NSData *data;
    NSFileHandle *fh;

    if (format == nil) {
        return;
    }
    G4EnsureLogLock();
    [gLogLock lock];
    if (gLogPath != nil) {
        va_start(ap, format);
        msg = [[NSString alloc] initWithFormat:format arguments:ap];
        va_end(ap);

        stamp = [[NSDate date] description];
        line = [NSString stringWithFormat:@"[%@] %@\n", stamp, msg];
        data = [line dataUsingEncoding:NSUTF8StringEncoding];
        fh = [NSFileHandle fileHandleForWritingAtPath:gLogPath];
        if (fh != nil && data != nil) {
            [fh seekToEndOfFile];
            [fh writeData:data];
            [fh closeFile];
        }
        [msg release];
    }
    [gLogLock unlock];
}

@implementation G4ApiResult

- (id)initWithOk:(BOOL)ok
      httpStatus:(NSInteger)httpStatus
      generation:(NSInteger)generation
           plist:(NSDictionary *)plist
         rawData:(NSData *)rawData
       errorCode:(NSString *)errorCode
    errorMessage:(NSString *)errorMessage
     requestKind:(NSString *)requestKind
       contextID:(NSString *)contextID {
    self = [super init];
    if (self != nil) {
        _ok = ok;
        _httpStatus = httpStatus;
        _generation = generation;
        _plist = [plist retain];
        _rawData = [rawData retain];
        _errorCode = [errorCode copy];
        _errorMessage = [errorMessage copy];
        _requestKind = [requestKind copy];
        _contextID = [contextID copy];
    }
    return self;
}

- (void)dealloc {
    [_plist release];
    [_rawData release];
    [_errorCode release];
    [_errorMessage release];
    [_requestKind release];
    [_contextID release];
    [super dealloc];
}

- (BOOL)ok { return _ok; }
- (NSInteger)httpStatus { return _httpStatus; }
- (NSInteger)generation { return _generation; }
- (NSDictionary *)plist { return _plist; }
- (NSData *)rawData { return _rawData; }
- (NSString *)errorCode { return _errorCode; }
- (NSString *)errorMessage { return _errorMessage; }
- (NSString *)requestKind { return _requestKind; }
- (NSString *)contextID { return _contextID; }

@end

@interface G4Api (Private)
- (void)_startRequestWithJob:(NSDictionary *)job;
- (void)_workerRunJob:(NSDictionary *)job;
- (void)_deliverOnMainThread:(NSDictionary *)packet;
@end

@implementation G4Api

+ (NSString *)signInAgainMessage {
    return @"YouTube no longer accepts the Pi's login. On the Pi, run ./setup.sh login.";
}

+ (NSString *)unreachableMessage {
    return @"The Pi does not answer. Is it switched on and the cable plugged in?";
}

+ (NSString *)percentEncode:(NSString *)input {
    CFStringRef escaped;
    NSString *result;

    if (input == nil) {
        return @"";
    }
    escaped = CFURLCreateStringByAddingPercentEscapes(
        kCFAllocatorDefault,
        (CFStringRef)input,
        NULL,
        (CFStringRef)@"!*'();:@&=+$,/?%#[] ",
        kCFStringEncodingUTF8);
    if (escaped == NULL) {
        return @"";
    }
    result = [NSString stringWithString:(NSString *)escaped];
    CFRelease(escaped);
    return result;
}

- (id)initWithBaseURL:(NSString *)baseURL {
    self = [super init];
    if (self != nil) {
        _playlistsGen = 0;
        _playlistGen = 0;
        _searchGen = 0;
        _artistGen = 0;
        _matchGen = 0;
        _statusGen = 0;
        _coverGen = 0;
        _listTimeout = 120.0;
        _prepareTimeout = 15.0;
        _streamTimeout = 90.0;
        [self setBaseURL:baseURL];
    }
    return self;
}

- (void)dealloc {
    [_baseURL release];
    [super dealloc];
}

- (NSString *)baseURL {
    return _baseURL;
}

- (void)setBaseURL:(NSString *)baseURL {
    NSString *clean;

    if (baseURL == nil || [baseURL length] == 0) {
        clean = @"http://10.77.0.1:8080";
    } else {
        clean = baseURL;
        while ([clean length] > 1 && [clean hasSuffix:@"/"]) {
            clean = [clean substringToIndex:([clean length] - 1)];
        }
    }
    [_baseURL release];
    _baseURL = [clean copy];
}

- (void)setListTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _listTimeout = seconds;
    }
}

- (void)setPrepareTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _prepareTimeout = seconds;
    }
}

- (void)setStreamTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _streamTimeout = seconds;
    }
}

- (void)invalidatePendingListRequests {
    _playlistGen += 1;
    _searchGen += 1;
    _artistGen += 1;
}

- (void)invalidatePendingMatchRequests {
    _matchGen += 1;
}

- (void)invalidatePendingCoverRequests {
    _coverGen += 1;
}

- (NSInteger)fetchPlaylistsRefresh:(BOOL)refresh
                            target:(id)target
                            action:(SEL)action {
    NSString *urlStr;
    NSMutableDictionary *job;

    _playlistsGen += 1;
    if (refresh) {
        urlStr = [NSString stringWithFormat:@"%@/api/playlists?refresh=1", _baseURL];
    } else {
        urlStr = [NSString stringWithFormat:@"%@/api/playlists", _baseURL];
    }

    job = [NSMutableDictionary dictionary];
    [job setObject:@"GET" forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:[NSNumber numberWithDouble:_listTimeout] forKey:@"timeout"];
    [job setObject:@"playlists" forKey:@"kind"];
    [job setObject:@"" forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)_playlistsGen] forKey:@"gen"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
    return _playlistsGen;
}

- (NSInteger)fetchPlaylistWithID:(NSString *)playlistID
                         refresh:(BOOL)refresh
                          target:(id)target
                          action:(SEL)action {
    NSString *encID;
    NSString *urlStr;
    NSMutableDictionary *job;

    _playlistGen += 1;
    _searchGen += 1;
    _artistGen += 1;
    if (playlistID != nil && [playlistID hasPrefix:@"local-"]) {
        G4LogWrite(@"api refuse_local_playlist");
        return _playlistGen;
    }
    encID = [G4Api percentEncode:playlistID];
    if (refresh) {
        urlStr = [NSString stringWithFormat:@"%@/api/playlist?id=%@&refresh=1",
            _baseURL, encID];
    } else {
        urlStr = [NSString stringWithFormat:@"%@/api/playlist?id=%@",
            _baseURL, encID];
    }

    job = [NSMutableDictionary dictionary];
    [job setObject:@"GET" forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:[NSNumber numberWithDouble:_listTimeout] forKey:@"timeout"];
    [job setObject:@"playlist" forKey:@"kind"];
    [job setObject:(playlistID != nil ? playlistID : @"") forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)_playlistGen] forKey:@"gen"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
    return _playlistGen;
}

- (NSInteger)searchWithQuery:(NSString *)query
                        kind:(NSString *)kind
                      target:(id)target
                      action:(SEL)action {
    NSString *encQ;
    NSString *encKind;
    NSString *useKind;
    NSString *urlStr;
    NSMutableDictionary *job;

    _searchGen += 1;
    _playlistGen += 1;
    _artistGen += 1;
    useKind = (kind != nil && [kind length] > 0) ? kind : @"songs";
    encQ = [G4Api percentEncode:query];
    encKind = [G4Api percentEncode:useKind];
    urlStr = [NSString stringWithFormat:@"%@/api/search?q=%@&kind=%@",
        _baseURL, encQ, encKind];

    job = [NSMutableDictionary dictionary];
    [job setObject:@"GET" forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:[NSNumber numberWithDouble:_listTimeout] forKey:@"timeout"];
    [job setObject:@"search" forKey:@"kind"];
    [job setObject:useKind forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)_searchGen] forKey:@"gen"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
    return _searchGen;
}

- (NSInteger)fetchArtistWithID:(NSString *)artistID
                        target:(id)target
                        action:(SEL)action {
    NSString *encID;
    NSString *urlStr;
    NSMutableDictionary *job;

    _artistGen += 1;
    _playlistGen += 1;
    _searchGen += 1;
    encID = [G4Api percentEncode:artistID];
    urlStr = [NSString stringWithFormat:@"%@/api/artist?id=%@", _baseURL, encID];

    job = [NSMutableDictionary dictionary];
    [job setObject:@"GET" forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:[NSNumber numberWithDouble:_listTimeout] forKey:@"timeout"];
    [job setObject:@"artist" forKey:@"kind"];
    [job setObject:(artistID != nil ? artistID : @"") forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)_artistGen] forKey:@"gen"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
    return _artistGen;
}

- (NSInteger)matchSongWithArtist:(NSString *)artist
                           title:(NSString *)title
                          target:(id)target
                          action:(SEL)action {
    NSString *urlStr;
    NSString *body;
    NSMutableDictionary *job;
    NSTimeInterval useTimeout;

    _matchGen += 1;
    urlStr = [NSString stringWithFormat:@"%@/api/match", _baseURL];
    body = [NSString stringWithFormat:@"artist=%@&title=%@",
        [G4Api percentEncode:(artist != nil ? artist : @"")],
        [G4Api percentEncode:(title != nil ? title : @"")]];
    useTimeout = (_prepareTimeout > 20.0) ? _prepareTimeout : 20.0;

    job = [NSMutableDictionary dictionary];
    [job setObject:@"POST" forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:body forKey:@"body"];
    [job setObject:[NSNumber numberWithDouble:useTimeout] forKey:@"timeout"];
    [job setObject:@"match" forKey:@"kind"];
    [job setObject:@"" forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)_matchGen] forKey:@"gen"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
    return _matchGen;
}

- (NSInteger)fetchStatusWithTarget:(id)target
                            action:(SEL)action {
    NSString *urlStr;
    NSMutableDictionary *job;

    _statusGen += 1;
    urlStr = [NSString stringWithFormat:@"%@/api/status", _baseURL];

    job = [NSMutableDictionary dictionary];
    [job setObject:@"GET" forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:[NSNumber numberWithDouble:_prepareTimeout] forKey:@"timeout"];
    [job setObject:@"status" forKey:@"kind"];
    [job setObject:@"" forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)_statusGen] forKey:@"gen"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
    return _statusGen;
}

- (void)createYouTubePlaylistWithTitle:(NSString *)title
                              videoIDs:(NSArray *)videoIDs
                               account:(NSString *)account
                             requestID:(NSString *)requestID
                                target:(id)target
                                action:(SEL)action {
    NSString *urlStr;
    NSMutableString *idsJoined;
    NSString *body;
    NSMutableDictionary *job;
    NSDictionary *extraHeaders;
    NSUInteger i;

    urlStr = [NSString stringWithFormat:@"%@/api/library/create", _baseURL];
    idsJoined = [NSMutableString string];
    if (videoIDs != nil) {
        for (i = 0; i < [videoIDs count]; i++) {
            if (i > 0) {
                [idsJoined appendString:@","];
            }
            [idsJoined appendString:[G4Api percentEncode:[videoIDs objectAtIndex:i]]];
        }
    }
    body = [NSString stringWithFormat:@"title=%@&ids=%@&account=%@&request_id=%@",
        [G4Api percentEncode:(title != nil ? title : @"")],
        idsJoined,
        [G4Api percentEncode:(account != nil ? account : @"")],
        [G4Api percentEncode:(requestID != nil ? requestID : @"")]];
    extraHeaders = [NSDictionary dictionaryWithObjectsAndKeys:
        @"G4Music", @"X-G4-Client",
        nil];

    job = [NSMutableDictionary dictionary];
    [job setObject:@"POST" forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:body forKey:@"body"];
    [job setObject:extraHeaders forKey:@"extraHeaders"];
    [job setObject:[NSNumber numberWithDouble:60.0] forKey:@"timeout"];
    [job setObject:@"library_create" forKey:@"kind"];
    [job setObject:(requestID != nil ? requestID : @"") forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:0] forKey:@"gen"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
}

- (NSInteger)fetchCoverAtPath:(NSString *)coverPath
                      trackID:(NSString *)trackID
                       target:(id)target
                       action:(SEL)action {
    NSString *urlStr;
    NSMutableDictionary *job;

    _coverGen += 1;
    if (coverPath == nil || [coverPath length] == 0) {
        return _coverGen;
    }
    if ([coverPath hasPrefix:@"http://"] || [coverPath hasPrefix:@"https://"]) {
        urlStr = coverPath;
    } else {
        urlStr = [NSString stringWithFormat:@"%@%@", _baseURL, coverPath];
    }

    job = [NSMutableDictionary dictionary];
    [job setObject:@"GET" forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:[NSNumber numberWithDouble:_prepareTimeout] forKey:@"timeout"];
    [job setObject:@"cover" forKey:@"kind"];
    [job setObject:(trackID != nil ? trackID : @"") forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)_coverGen] forKey:@"gen"];
    [job setObject:[NSNumber numberWithBool:YES] forKey:@"binary"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
    return _coverGen;
}

- (void)prepareTrackID:(NSString *)trackID
               nextIDs:(NSArray *)nextIDs
                 retry:(BOOL)retry
            generation:(NSInteger)generation
                target:(id)target
                action:(SEL)action {
    [self prepareTrackID:trackID
                 nextIDs:nextIDs
                    kind:nil
                   retry:retry
              generation:generation
                  target:target
                  action:action];
}

- (void)prepareTrackID:(NSString *)trackID
               nextIDs:(NSArray *)nextIDs
                  kind:(NSString *)kind
                 retry:(BOOL)retry
            generation:(NSInteger)generation
                target:(id)target
                action:(SEL)action {
    NSString *urlStr;
    NSMutableString *body;
    NSMutableDictionary *job;
    NSUInteger i;
    NSUInteger count;

    urlStr = [NSString stringWithFormat:@"%@/api/prepare", _baseURL];
    body = [NSMutableString stringWithFormat:@"id=%@", [G4Api percentEncode:trackID]];
    if (kind != nil && [kind length] > 0) {
        [body appendFormat:@"&kind=%@", [G4Api percentEncode:kind]];
    }
    if (nextIDs != nil && [nextIDs count] > 0) {
        [body appendString:@"&next="];
        count = [nextIDs count];
        if (count > 10) {
            count = 10;
        }
        for (i = 0; i < count; i++) {
            if (i > 0) {
                [body appendString:@","];
            }
            [body appendString:[G4Api percentEncode:[nextIDs objectAtIndex:i]]];
        }
    }
    if (retry) {
        [body appendString:@"&retry=1"];
    }

    job = [NSMutableDictionary dictionary];
    [job setObject:@"POST" forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:body forKey:@"body"];
    [job setObject:[NSNumber numberWithDouble:_prepareTimeout] forKey:@"timeout"];
    [job setObject:@"prepare" forKey:@"kind"];
    [job setObject:(trackID != nil ? trackID : @"") forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)generation] forKey:@"gen"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
}

- (void)requestStreamForVideoID:(NSString *)videoID
                          start:(double)startSeconds
                        quality:(NSString *)quality
                     generation:(NSInteger)generation
                         target:(id)target
                         action:(SEL)action {
    NSString *urlStr;
    NSMutableString *body;
    NSMutableDictionary *job;
    double useStart;

    useStart = (startSeconds > 0.0) ? startSeconds : 0.0;
    urlStr = [NSString stringWithFormat:@"%@/api/stream", _baseURL];
    body = [NSMutableString stringWithFormat:@"id=%@&start=%.3f",
        [G4Api percentEncode:videoID], useStart];
    if (quality != nil && [quality length] > 0) {
        [body appendFormat:@"&quality=%@", [G4Api percentEncode:quality]];
    }

    job = [NSMutableDictionary dictionary];
    [job setObject:@"POST" forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:body forKey:@"body"];
    [job setObject:[NSNumber numberWithDouble:_streamTimeout] forKey:@"timeout"];
    [job setObject:@"stream" forKey:@"kind"];
    [job setObject:(videoID != nil ? videoID : @"") forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)generation] forKey:@"gen"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
}

- (void)requestChatPath:(NSString *)subpath
                 method:(NSString *)method
                   body:(NSString *)formBody
                timeout:(NSTimeInterval)timeout
                   kind:(NSString *)kind
              contextID:(NSString *)contextID
             generation:(NSInteger)generation
                 target:(id)target
                 action:(SEL)action {
    NSString *urlStr;
    NSMutableDictionary *job;
    NSTimeInterval useTimeout;

    useTimeout = (timeout > 0.0) ? timeout : _listTimeout;
    urlStr = [NSString stringWithFormat:@"%@/api/chat/%@",
        _baseURL, (subpath != nil ? subpath : @"")];

    job = [NSMutableDictionary dictionary];
    [job setObject:(method != nil ? method : @"GET") forKey:@"method"];
    [job setObject:urlStr forKey:@"url"];
    if (formBody != nil) {
        [job setObject:formBody forKey:@"body"];
    }
    [job setObject:[NSNumber numberWithDouble:useTimeout] forKey:@"timeout"];
    [job setObject:(kind != nil ? kind : @"chat") forKey:@"kind"];
    [job setObject:(contextID != nil ? contextID : @"") forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)generation] forKey:@"gen"];
    if (target != nil) {
        [job setObject:target forKey:@"target"];
    }
    if (action != NULL) {
        [job setObject:NSStringFromSelector(action) forKey:@"action"];
    }
    [self _startRequestWithJob:job];
}

- (void)_startRequestWithJob:(NSDictionary *)job {
    [NSThread detachNewThreadSelector:@selector(_workerRunJob:)
                             toTarget:self
                           withObject:job];
}

- (void)_workerRunJob:(NSDictionary *)job {
    NSAutoreleasePool *pool;
    NSString *method;
    NSString *urlStr;
    NSString *bodyStr;
    NSTimeInterval timeout;
    NSString *kind;
    NSString *contextID;
    NSInteger gen;
    BOOL isBinary;
    NSURL *url;
    NSMutableURLRequest *req;
    NSURLResponse *resp;
    NSError *err;
    NSData *data;
    NSInteger httpStatus;
    id parsed;
    NSDictionary *dict;
    G4ApiResult *result;
    NSMutableDictionary *packet;

    pool = [[NSAutoreleasePool alloc] init];
    method = [job objectForKey:@"method"];
    urlStr = [job objectForKey:@"url"];
    bodyStr = [job objectForKey:@"body"];
    timeout = [[job objectForKey:@"timeout"] doubleValue];
    kind = [job objectForKey:@"kind"];
    contextID = [job objectForKey:@"contextID"];
    gen = (NSInteger)[[job objectForKey:@"gen"] intValue];
    isBinary = [[job objectForKey:@"binary"] boolValue];

    url = [NSURL URLWithString:urlStr];
    req = [NSMutableURLRequest requestWithURL:url
                                  cachePolicy:NSURLRequestReloadIgnoringCacheData
                              timeoutInterval:timeout];
    [req setHTTPMethod:method];
    if (bodyStr != nil) {
        [req setValue:@"application/x-www-form-urlencoded; charset=utf-8"
            forHTTPHeaderField:@"Content-Type"];
        [req setHTTPBody:[bodyStr dataUsingEncoding:NSUTF8StringEncoding]];
    }
    {
        NSDictionary *extraHeaders = [job objectForKey:@"extraHeaders"];
        if (extraHeaders != nil && [extraHeaders isKindOfClass:[NSDictionary class]]) {
            NSArray *hKeys = [extraHeaders allKeys];
            NSUInteger hi;
            for (hi = 0; hi < [hKeys count]; hi++) {
                NSString *hk = [hKeys objectAtIndex:hi];
                NSString *hv = [extraHeaders objectForKey:hk];
                if (hk != nil && hv != nil) {
                    [req setValue:hv forHTTPHeaderField:hk];
                }
            }
        }
    }

    resp = nil;
    err = nil;
    data = [NSURLConnection sendSynchronousRequest:req
                                 returningResponse:&resp
                                             error:&err];

    httpStatus = 0;
    if (resp != nil && [resp isKindOfClass:[NSHTTPURLResponse class]]) {
        httpStatus = [(NSHTTPURLResponse *)resp statusCode];
    }

    if (isBinary) {
        BOOL binOk = (err == nil && httpStatus == 200
                      && data != nil && [data length] > 0);
        result = [[[G4ApiResult alloc] initWithOk:binOk
                                       httpStatus:httpStatus
                                       generation:gen
                                            plist:nil
                                          rawData:(binOk ? data : nil)
                                        errorCode:(binOk ? nil : @"cover_error")
                                     errorMessage:nil
                                      requestKind:kind
                                        contextID:contextID] autorelease];
    } else {
        parsed = nil;
        if (data != nil && [data length] > 0) {
            parsed = [NSPropertyListSerialization
                propertyListFromData:data
                    mutabilityOption:NSPropertyListImmutable
                              format:NULL
                    errorDescription:NULL];
        }

        if (parsed != nil && [parsed isKindOfClass:[NSDictionary class]]) {
            NSNumber *okNum;
            NSDictionary *errDict;
            NSString *errCode;
            NSString *errMsg;

            dict = (NSDictionary *)parsed;
            okNum = [dict objectForKey:@"ok"];
            if (okNum != nil && [okNum boolValue]) {
                result = [[[G4ApiResult alloc] initWithOk:YES
                                               httpStatus:httpStatus
                                               generation:gen
                                                    plist:dict
                                                  rawData:nil
                                                errorCode:nil
                                             errorMessage:nil
                                              requestKind:kind
                                                contextID:contextID] autorelease];
            } else {
                errDict = [dict objectForKey:@"error"];
                errCode = nil;
                errMsg = nil;
                if (errDict != nil && [errDict isKindOfClass:[NSDictionary class]]) {
                    errCode = [errDict objectForKey:@"code"];
                    errMsg = [errDict objectForKey:@"message"];
                }
                if (httpStatus == 401 && (errCode == nil || [errCode length] == 0)) {
                    errCode = @"login_required";
                }
                if (errMsg == nil || [errMsg length] == 0) {
                    if (httpStatus == 401 || [errCode isEqualToString:@"login_required"]) {
                        errMsg = [G4Api signInAgainMessage];
                    } else {
                        errMsg = [NSString stringWithFormat:@"Server error (%@).",
                            (errCode != nil ? errCode : @"unknown")];
                    }
                }
                if (errCode == nil || [errCode length] == 0) {
                    errCode = @"server_error";
                }
                result = [[[G4ApiResult alloc] initWithOk:NO
                                               httpStatus:httpStatus
                                               generation:gen
                                                    plist:dict
                                                  rawData:nil
                                                errorCode:errCode
                                             errorMessage:errMsg
                                              requestKind:kind
                                                contextID:contextID] autorelease];
            }
        } else {
            NSInteger errNum;
            NSString *errCode;
            NSString *errMsg;

            errNum = (err != nil ? [err code] : 0);
            if (httpStatus == 401
                || errNum == NSURLErrorUserCancelledAuthentication
                || errNum == NSURLErrorUserAuthenticationRequired
                || errNum == -1012
                || errNum == -1013) {
                errCode = @"login_required";
                errMsg = [G4Api signInAgainMessage];
            } else if (httpStatus == 503 || httpStatus == 502 || httpStatus == 504) {
                errCode = @"offline";
                errMsg = [NSString stringWithFormat:
                    @"The Pi's music server is not running (HTTP %d). Check g4-server on the Pi.",
                    (int)httpStatus];
            } else {
                errCode = @"unreachable";
                errMsg = [G4Api unreachableMessage];
            }
            result = [[[G4ApiResult alloc] initWithOk:NO
                                           httpStatus:httpStatus
                                           generation:gen
                                                plist:nil
                                              rawData:nil
                                            errorCode:errCode
                                         errorMessage:errMsg
                                          requestKind:kind
                                            contextID:contextID] autorelease];
        }
    }

    packet = [NSMutableDictionary dictionary];
    [packet setObject:result forKey:@"result"];
    if ([job objectForKey:@"target"] != nil) {
        [packet setObject:[job objectForKey:@"target"] forKey:@"target"];
    }
    if ([job objectForKey:@"action"] != nil) {
        [packet setObject:[job objectForKey:@"action"] forKey:@"action"];
    }

    [self performSelectorOnMainThread:@selector(_deliverOnMainThread:)
                           withObject:packet
                        waitUntilDone:NO];
    [pool release];
}

- (void)_deliverOnMainThread:(NSDictionary *)packet {
    G4ApiResult *result;
    id target;
    NSString *actionName;
    SEL action;
    NSString *kind;

    result = [packet objectForKey:@"result"];
    target = [packet objectForKey:@"target"];
    actionName = [packet objectForKey:@"action"];
    if (result == nil || target == nil || actionName == nil) {
        return;
    }

    kind = [result requestKind];
    if ([kind isEqualToString:@"playlists"] && [result generation] != _playlistsGen) {
        G4LogWrite(@"api discard stale playlists gen=%ld current=%ld",
            (long)[result generation], (long)_playlistsGen);
        return;
    }
    if ([kind isEqualToString:@"playlist"] && [result generation] != _playlistGen) {
        G4LogWrite(@"api discard stale playlist id=%@ gen=%ld current=%ld",
            [result contextID], (long)[result generation], (long)_playlistGen);
        return;
    }
    if ([kind isEqualToString:@"search"] && [result generation] != _searchGen) {
        G4LogWrite(@"api discard stale search kind=%@ gen=%ld current=%ld",
            [result contextID], (long)[result generation], (long)_searchGen);
        return;
    }
    if ([kind isEqualToString:@"artist"] && [result generation] != _artistGen) {
        G4LogWrite(@"api discard stale artist id=%@ gen=%ld current=%ld",
            [result contextID], (long)[result generation], (long)_artistGen);
        return;
    }
    if ([kind isEqualToString:@"match"] && [result generation] != _matchGen) {
        G4LogWrite(@"api discard stale match gen=%ld current=%ld",
            (long)[result generation], (long)_matchGen);
        return;
    }
    if ([kind isEqualToString:@"status"] && [result generation] != _statusGen) {
        return;
    }
    if ([kind isEqualToString:@"cover"] && [result generation] != _coverGen) {
        return;
    }

    action = NSSelectorFromString(actionName);
    if (action != NULL && [target respondsToSelector:action]) {
        [target performSelector:action withObject:result];
    }
}

@end
