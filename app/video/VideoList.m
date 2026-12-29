/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#import "VideoList.h"

@interface VideoList (Private)
- (void)_clearSavedBack;
- (void)_startGetRequestAtPath:(NSString *)pathAndQuery
                   requestKind:(NSString *)reqKind
                     contextID:(NSString *)contextID
                          page:(NSInteger)page
                        isMore:(BOOL)isMore;
- (void)_workerFetchJob:(NSDictionary *)job;
- (void)_deliverResultOnMainThread:(NSDictionary *)packet;
- (void)_rebuildIDSet;
- (void)_notifyStartLoadingIsMore:(BOOL)isMore;
- (void)_notifyUpdatedRestoreScroll:(BOOL)restoreScroll
                       scrollOrigin:(NSPoint)origin
                        selectedRow:(NSInteger)selectedRow
                           isAppend:(BOOL)isAppend;
- (void)_notifyFailureMessage:(NSString *)message;
@end

@implementation VideoList

- (id)initWithApi:(G4Api *)api {
    self = [super init];
    if (self != nil) {
        _api = [api retain];
        _delegate = nil;
        _requestTimeout = 120.0;

        _mode = G4VideoListModeVideoSearch;
        _items = [[NSMutableArray alloc] init];
        _itemIDs = [[NSMutableSet alloc] init];
        _hasMore = NO;
        _currentPage = 1;
        _loading = NO;
        _loadingMore = NO;

        _searchQuery = nil;
        _searchIsChannels = NO;
        _channelID = nil;
        _channelTitle = nil;

        _canGoBack = NO;
        _savedMode = G4VideoListModeVideoSearch;
        _savedSearchQuery = nil;
        _savedItems = nil;
        _savedHasMore = NO;
        _savedPage = 1;
        _savedScrollOrigin = NSZeroPoint;
        _savedSelectedRow = -1;

        _requestGen = 0;
    }
    return self;
}

- (void)dealloc {
    [_api release];
    [_items release];
    [_itemIDs release];
    [_searchQuery release];
    [_channelID release];
    [_channelTitle release];
    [_savedSearchQuery release];
    [_savedItems release];
    [super dealloc];
}

- (void)setDelegate:(id)delegate {
    _delegate = delegate;
}

- (void)setRequestTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _requestTimeout = seconds;
    }
}

- (G4VideoListMode)mode { return _mode; }
- (BOOL)isShowingChannels { return (_mode == G4VideoListModeChannelSearch); }
- (BOOL)isInChannel { return (_mode == G4VideoListModeChannelVideos); }
- (BOOL)canGoBack { return (_mode == G4VideoListModeChannelVideos && _canGoBack); }
- (BOOL)hasMore { return _hasMore; }
- (BOOL)isLoading { return _loading; }
- (BOOL)isLoadingMore { return _loadingMore; }
- (NSInteger)currentPage { return _currentPage; }
- (NSString *)searchQuery { return _searchQuery; }
- (BOOL)searchIsChannels { return _searchIsChannels; }
- (NSString *)channelID { return _channelID; }
- (NSString *)channelTitle { return _channelTitle; }
- (NSArray *)items { return _items; }
- (NSInteger)itemCount { return (NSInteger)[_items count]; }
- (NSInteger)activeRequestGeneration { return _requestGen; }

- (NSInteger)numberOfRows {
    NSInteger n = (NSInteger)[_items count];
    if (_hasMore) {
        n += 1;
    }
    return n;
}

- (BOOL)isShowMoreRow:(NSInteger)row {
    return (_hasMore && row == (NSInteger)[_items count]);
}

- (NSDictionary *)itemAtRow:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)[_items count]) {
        return nil;
    }
    return [_items objectAtIndex:(NSUInteger)row];
}

- (NSInteger)rowForItemID:(NSString *)itemID {
    NSUInteger i;
    NSUInteger count;

    if (itemID == nil || [itemID length] == 0) {
        return NSNotFound;
    }
    count = [_items count];
    for (i = 0; i < count; i++) {
        NSDictionary *item = [_items objectAtIndex:i];
        NSString *iid = [item objectForKey:@"id"];
        if (iid != nil && [iid isEqualToString:itemID]) {
            return (NSInteger)i;
        }
    }
    return NSNotFound;
}

- (NSInteger)rowForVideoID:(NSString *)videoID {
    if (_mode == G4VideoListModeChannelSearch) {
        return NSNotFound;
    }
    return [self rowForItemID:videoID];
}

- (void)_clearSavedBack {
    _canGoBack = NO;
    [_savedSearchQuery release];
    _savedSearchQuery = nil;
    [_savedItems release];
    _savedItems = nil;
    _savedHasMore = NO;
    _savedPage = 1;
    _savedScrollOrigin = NSZeroPoint;
    _savedSelectedRow = -1;
}

- (void)_rebuildIDSet {
    NSUInteger i;
    NSUInteger count = [_items count];

    [_itemIDs removeAllObjects];
    for (i = 0; i < count; i++) {
        NSDictionary *item = [_items objectAtIndex:i];
        NSString *iid = [item objectForKey:@"id"];
        if (iid != nil) {
            [_itemIDs addObject:iid];
        }
    }
}

/* --- Public navigation actions --- */

- (void)searchWithQuery:(NSString *)query channels:(BOOL)channels {
    NSString *trimmed;
    NSString *kindStr;
    NSString *path;

    if (query == nil) {
        return;
    }
    trimmed = [query stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length] == 0) {
        return;
    }

    [self _clearSavedBack];
    [_items removeAllObjects];
    [_itemIDs removeAllObjects];
    _hasMore = NO;

    [_searchQuery release];
    _searchQuery = [trimmed copy];
    _searchIsChannels = channels;
    [_channelID release];
    _channelID = nil;
    [_channelTitle release];
    _channelTitle = nil;

    _mode = channels ? G4VideoListModeChannelSearch : G4VideoListModeVideoSearch;
    _currentPage = 1;
    _loading = YES;
    _loadingMore = NO;

    kindStr = channels ? @"channels" : @"youtube";
    path = [NSString stringWithFormat:@"/api/search?q=%@&kind=%@&page=1",
        [G4Api percentEncode:trimmed], kindStr];
    [self _notifyStartLoadingIsMore:NO];
    [self _startGetRequestAtPath:path
                     requestKind:kindStr
                       contextID:kindStr
                            page:1
                          isMore:NO];
}

- (void)openChannelID:(NSString *)channelID
                title:(NSString *)channelTitle
         scrollOrigin:(NSPoint)scrollOrigin
          selectedRow:(NSInteger)selectedRow {
    NSString *path;

    if (channelID == nil || [channelID length] == 0) {
        return;
    }

    /* Save one level of Back state if we are currently in a search result list. */
    if (_mode == G4VideoListModeVideoSearch || _mode == G4VideoListModeChannelSearch) {
        _canGoBack = ([_items count] > 0 || _searchQuery != nil);
        _savedMode = _mode;
        [_savedSearchQuery release];
        _savedSearchQuery = [_searchQuery copy];
        [_savedItems release];
        _savedItems = [[NSArray alloc] initWithArray:_items];
        _savedHasMore = _hasMore;
        _savedPage = _currentPage;
        _savedScrollOrigin = scrollOrigin;
        _savedSelectedRow = selectedRow;
    }

    [_items removeAllObjects];
    [_itemIDs removeAllObjects];
    _hasMore = NO;

    _mode = G4VideoListModeChannelVideos;
    [_channelID release];
    _channelID = [channelID copy];
    [_channelTitle release];
    _channelTitle = (channelTitle != nil && [channelTitle length] > 0)
        ? [channelTitle copy]
        : [channelID copy];
    _currentPage = 1;
    _loading = YES;
    _loadingMore = NO;

    path = [NSString stringWithFormat:@"/api/channel?id=%@&page=1",
        [G4Api percentEncode:_channelID]];
    [self _notifyStartLoadingIsMore:NO];
    [self _startGetRequestAtPath:path
                     requestKind:@"channel"
                       contextID:_channelID
                            page:1
                          isMore:NO];
}

- (BOOL)goBack {
    NSPoint origin;
    NSInteger selRow;

    if (![self canGoBack]) {
        return NO;
    }

    /* Cancel any in-flight channel/page request. */
    _requestGen += 1;
    _loading = NO;
    _loadingMore = NO;

    _mode = _savedMode;
    _searchIsChannels = (_mode == G4VideoListModeChannelSearch);
    [_searchQuery release];
    _searchQuery = [_savedSearchQuery copy];
    [_channelID release];
    _channelID = nil;
    [_channelTitle release];
    _channelTitle = nil;

    [_items removeAllObjects];
    if (_savedItems != nil) {
        [_items addObjectsFromArray:_savedItems];
    }
    [self _rebuildIDSet];
    _hasMore = _savedHasMore;
    _currentPage = _savedPage;
    origin = _savedScrollOrigin;
    selRow = _savedSelectedRow;

    [self _clearSavedBack];
    G4LogWrite(@"list back mode=%d count=%lu", (int)_mode, (unsigned long)[_items count]);
    [self _notifyUpdatedRestoreScroll:YES
                         scrollOrigin:origin
                          selectedRow:selRow
                             isAppend:NO];
    return YES;
}

- (void)loadMore {
    NSInteger nextPage;
    NSString *path;
    NSString *kindStr;
    NSString *ctxID;

    if (!_hasMore || _loading || _loadingMore) {
        return;
    }
    nextPage = _currentPage + 1;
    if (_mode == G4VideoListModeChannelVideos) {
        if (_channelID == nil || nextPage > 10) {
            _hasMore = NO;
            return;
        }
        kindStr = @"channel";
        ctxID = _channelID;
        path = [NSString stringWithFormat:@"/api/channel?id=%@&page=%d",
            [G4Api percentEncode:_channelID], (int)nextPage];
    } else {
        if (_searchQuery == nil || nextPage > 5) {
            _hasMore = NO;
            return;
        }
        kindStr = (_mode == G4VideoListModeChannelSearch) ? @"channels" : @"youtube";
        ctxID = kindStr;
        path = [NSString stringWithFormat:@"/api/search?q=%@&kind=%@&page=%d",
            [G4Api percentEncode:_searchQuery], kindStr, (int)nextPage];
    }

    _loading = YES;
    _loadingMore = YES;
    [self _notifyStartLoadingIsMore:YES];
    [self _startGetRequestAtPath:path
                     requestKind:kindStr
                       contextID:ctxID
                            page:nextPage
                          isMore:YES];
}

/* --- Background HTTP fetch (same pattern as G4Api, without modifying G4Api) --- */

- (void)_startGetRequestAtPath:(NSString *)pathAndQuery
                   requestKind:(NSString *)reqKind
                     contextID:(NSString *)contextID
                          page:(NSInteger)page
                        isMore:(BOOL)isMore {
    NSString *urlStr;
    NSMutableDictionary *job;

    _requestGen += 1;
    urlStr = [NSString stringWithFormat:@"%@%@", [_api baseURL], pathAndQuery];
    job = [NSMutableDictionary dictionary];
    [job setObject:urlStr forKey:@"url"];
    [job setObject:[NSNumber numberWithDouble:_requestTimeout] forKey:@"timeout"];
    [job setObject:reqKind forKey:@"kind"];
    [job setObject:(contextID != nil ? contextID : @"") forKey:@"contextID"];
    [job setObject:[NSNumber numberWithInt:(int)_requestGen] forKey:@"gen"];
    [job setObject:[NSNumber numberWithInt:(int)page] forKey:@"page"];
    [job setObject:[NSNumber numberWithBool:isMore] forKey:@"isMore"];

    if ([reqKind isEqualToString:@"channel"]) {
        G4LogWrite(@"list fetch channel id=%@ page=%d gen=%ld",
            contextID, (int)page, (long)_requestGen);
    } else {
        G4LogWrite(@"list fetch search kind=%@ page=%d gen=%ld",
            reqKind, (int)page, (long)_requestGen);
    }

    [NSThread detachNewThreadSelector:@selector(_workerFetchJob:)
                             toTarget:self
                           withObject:job];
}

- (void)_workerFetchJob:(NSDictionary *)job {
    NSAutoreleasePool *pool;
    NSString *urlStr;
    NSTimeInterval timeout;
    NSString *kind;
    NSString *contextID;
    NSInteger gen;
    NSURL *url;
    NSMutableURLRequest *req;
    NSURLResponse *resp;
    NSError *err;
    NSData *data;
    NSInteger httpStatus;
    id parsed;
    G4ApiResult *result;
    NSMutableDictionary *packet;

    pool = [[NSAutoreleasePool alloc] init];
    urlStr = [job objectForKey:@"url"];
    timeout = [[job objectForKey:@"timeout"] doubleValue];
    kind = [job objectForKey:@"kind"];
    contextID = [job objectForKey:@"contextID"];
    gen = (NSInteger)[[job objectForKey:@"gen"] intValue];

    url = [NSURL URLWithString:urlStr];
    req = [NSMutableURLRequest requestWithURL:url
                                  cachePolicy:NSURLRequestReloadIgnoringCacheData
                              timeoutInterval:timeout];
    [req setHTTPMethod:@"GET"];

    resp = nil;
    err = nil;
    data = [NSURLConnection sendSynchronousRequest:req
                                 returningResponse:&resp
                                             error:&err];

    httpStatus = 0;
    if (resp != nil && [resp isKindOfClass:[NSHTTPURLResponse class]]) {
        httpStatus = [(NSHTTPURLResponse *)resp statusCode];
    }

    parsed = nil;
    if (data != nil && [data length] > 0) {
        parsed = [NSPropertyListSerialization
            propertyListFromData:data
                mutabilityOption:NSPropertyListImmutable
                          format:NULL
                errorDescription:NULL];
    }

    if (parsed != nil && [parsed isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)parsed;
        NSNumber *okNum = [dict objectForKey:@"ok"];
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
            NSDictionary *errDict = [dict objectForKey:@"error"];
            NSString *errCode = nil;
            NSString *errMsg = nil;
            if (errDict != nil && [errDict isKindOfClass:[NSDictionary class]]) {
                errCode = [errDict objectForKey:@"code"];
                errMsg = [errDict objectForKey:@"message"];
            }
            if (errCode == nil || [errCode length] == 0) {
                errCode = @"server_error";
            }
            if (errMsg == nil || [errMsg length] == 0) {
                errMsg = [NSString stringWithFormat:@"Server error (%@).", errCode];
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
        NSString *errCode;
        NSString *errMsg;
        if (httpStatus == 503 || httpStatus == 502 || httpStatus == 504) {
            errCode = @"offline";
            errMsg = [NSString stringWithFormat:
                @"The Pi's server is not running (HTTP %d). Check g4-server on the Pi.",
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

    packet = [NSMutableDictionary dictionary];
    [packet setObject:result forKey:@"result"];
    [packet setObject:[job objectForKey:@"page"] forKey:@"page"];
    [packet setObject:[job objectForKey:@"isMore"] forKey:@"isMore"];

    [self performSelectorOnMainThread:@selector(_deliverResultOnMainThread:)
                           withObject:packet
                        waitUntilDone:NO];
    [pool release];
}

- (void)_deliverResultOnMainThread:(NSDictionary *)packet {
    G4ApiResult *result;
    NSInteger page;
    BOOL isMore;
    NSDictionary *plist;
    NSArray *incoming;
    NSNumber *moreNum;
    NSUInteger i;
    NSUInteger count;

    result = [packet objectForKey:@"result"];
    page = (NSInteger)[[packet objectForKey:@"page"] intValue];
    isMore = [[packet objectForKey:@"isMore"] boolValue];

    if (result == nil) {
        return;
    }
    if ([result generation] != _requestGen) {
        G4LogWrite(@"list discard stale gen=%ld current=%ld",
            (long)[result generation], (long)_requestGen);
        return;
    }

    _loading = NO;
    _loadingMore = NO;

    if (![result ok]) {
        NSString *errCode = [result errorCode];
        NSString *errMsg = [result errorMessage];
        G4LogWrite(@"list error code=%@", (errCode != nil ? errCode : @"unknown"));
        [self _notifyFailureMessage:(errMsg != nil ? errMsg : @"Request failed.")];
        return;
    }

    plist = [result plist];
    if (_mode == G4VideoListModeChannelSearch) {
        incoming = [plist objectForKey:@"channels"];
    } else {
        incoming = [plist objectForKey:@"videos"];
    }
    if (incoming == nil || ![incoming isKindOfClass:[NSArray class]]) {
        incoming = [NSArray array];
    }

    if (_mode == G4VideoListModeChannelVideos) {
        NSString *chTitle = [plist objectForKey:@"title"];
        if (chTitle != nil && [chTitle isKindOfClass:[NSString class]] && [chTitle length] > 0) {
            [_channelTitle release];
            _channelTitle = [chTitle copy];
        }
    }

    if (!isMore) {
        [_items removeAllObjects];
        [_itemIDs removeAllObjects];
    }

    count = [incoming count];
    for (i = 0; i < count; i++) {
        id entry = [incoming objectAtIndex:i];
        NSString *eid;
        if (entry == nil || ![entry isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        eid = [(NSDictionary *)entry objectForKey:@"id"];
        if (eid == nil || ![eid isKindOfClass:[NSString class]] || [_itemIDs containsObject:eid]) {
            continue;
        }
        [_itemIDs addObject:eid];
        [_items addObject:entry];
    }

    _currentPage = page;
    moreNum = [plist objectForKey:@"more"];
    _hasMore = (moreNum != nil && [moreNum boolValue]);

    G4LogWrite(@"list ok mode=%d page=%d total=%lu more=%d",
        (int)_mode, (int)_currentPage, (unsigned long)[_items count], (int)_hasMore);
    [self _notifyUpdatedRestoreScroll:NO
                         scrollOrigin:NSZeroPoint
                          selectedRow:-1
                             isAppend:isMore];
}

- (void)_notifyStartLoadingIsMore:(BOOL)isMore {
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(videoListDidStartLoading:isMore:)]) {
        [_delegate videoListDidStartLoading:self isMore:isMore];
    }
}

- (void)_notifyUpdatedRestoreScroll:(BOOL)restoreScroll
                       scrollOrigin:(NSPoint)origin
                        selectedRow:(NSInteger)selectedRow
                           isAppend:(BOOL)isAppend {
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(videoList:didUpdateItemsRestoreScroll:scrollOrigin:selectedRow:isAppend:)]) {
        [_delegate videoList:self
            didUpdateItemsRestoreScroll:restoreScroll
                           scrollOrigin:origin
                            selectedRow:selectedRow
                               isAppend:isAppend];
    }
}

- (void)_notifyFailureMessage:(NSString *)message {
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(videoList:didFailWithMessage:)]) {
        [_delegate videoList:self didFailWithMessage:message];
    }
}

@end
