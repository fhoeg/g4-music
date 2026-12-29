/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef G4_VIDEO_LIST_H
#define G4_VIDEO_LIST_H

#import "Compat.h"
#import "Api.h"

typedef enum {
    G4VideoListModeVideoSearch   = 0,
    G4VideoListModeChannelSearch = 1,
    G4VideoListModeChannelVideos = 2
} G4VideoListMode;

@interface VideoList : NSObject {
    G4Api *_api;
    id _delegate;
    NSTimeInterval _requestTimeout;

    G4VideoListMode _mode;
    NSMutableArray *_items;
    NSMutableSet *_itemIDs;
    BOOL _hasMore;
    NSInteger _currentPage;
    BOOL _loading;
    BOOL _loadingMore;

    NSString *_searchQuery;
    BOOL _searchIsChannels;
    NSString *_channelID;
    NSString *_channelTitle;

    /* One-level Back snapshot */
    BOOL _canGoBack;
    G4VideoListMode _savedMode;
    NSString *_savedSearchQuery;
    NSArray *_savedItems;
    BOOL _savedHasMore;
    NSInteger _savedPage;
    NSPoint _savedScrollOrigin;
    NSInteger _savedSelectedRow;

    NSInteger _requestGen;
}

- (id)initWithApi:(G4Api *)api;
- (void)setDelegate:(id)delegate;
- (void)setRequestTimeout:(NSTimeInterval)seconds;

- (G4VideoListMode)mode;
- (BOOL)isShowingChannels;
- (BOOL)isInChannel;
- (BOOL)canGoBack;
- (BOOL)hasMore;
- (BOOL)isLoading;
- (BOOL)isLoadingMore;
- (NSInteger)currentPage;

- (NSString *)searchQuery;
- (BOOL)searchIsChannels;
- (NSString *)channelID;
- (NSString *)channelTitle;

- (NSArray *)items;
- (NSInteger)itemCount;
- (NSInteger)numberOfRows;
- (BOOL)isShowMoreRow:(NSInteger)row;
- (NSDictionary *)itemAtRow:(NSInteger)row;
- (NSInteger)rowForItemID:(NSString *)itemID;
- (NSInteger)rowForVideoID:(NSString *)videoID;
- (NSInteger)activeRequestGeneration;

- (void)searchWithQuery:(NSString *)query channels:(BOOL)channels;
- (void)openChannelID:(NSString *)channelID
                title:(NSString *)channelTitle
         scrollOrigin:(NSPoint)scrollOrigin
          selectedRow:(NSInteger)selectedRow;
- (BOOL)goBack;
- (void)loadMore;

@end

@interface NSObject (VideoListDelegate)
- (void)videoListDidStartLoading:(VideoList *)list isMore:(BOOL)isMore;
- (void)videoList:(VideoList *)list
    didUpdateItemsRestoreScroll:(BOOL)restoreScroll
                   scrollOrigin:(NSPoint)origin
                    selectedRow:(NSInteger)selectedRow
                       isAppend:(BOOL)isAppend;
- (void)videoList:(VideoList *)list didFailWithMessage:(NSString *)message;
@end

#endif
