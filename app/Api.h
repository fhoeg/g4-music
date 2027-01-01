/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

#ifndef G4_API_H
#define G4_API_H

#import "Compat.h"

void G4LogInit(NSString *logPath, NSString *version, NSString *baseURL);
void G4LogInitWithAppName(NSString *appName, NSString *logPath, NSString *version, NSString *baseURL);
void G4LogWrite(NSString *format, ...);
NSString *G4LogCurrentPath(void);

@interface G4ApiResult : NSObject {
    BOOL _ok;
    NSInteger _httpStatus;
    NSInteger _generation;
    NSDictionary *_plist;
    NSData *_rawData;
    NSString *_errorCode;
    NSString *_errorMessage;
    NSString *_requestKind;
    NSString *_contextID;
}

- (id)initWithOk:(BOOL)ok
      httpStatus:(NSInteger)httpStatus
      generation:(NSInteger)generation
           plist:(NSDictionary *)plist
         rawData:(NSData *)rawData
       errorCode:(NSString *)errorCode
    errorMessage:(NSString *)errorMessage
     requestKind:(NSString *)requestKind
       contextID:(NSString *)contextID;

- (BOOL)ok;
- (NSInteger)httpStatus;
- (NSInteger)generation;
- (NSDictionary *)plist;
- (NSData *)rawData;
- (NSString *)errorCode;
- (NSString *)errorMessage;
- (NSString *)requestKind;
- (NSString *)contextID;

@end

@interface G4Api : NSObject {
    NSString *_baseURL;
    NSInteger _playlistsGen;
    NSInteger _playlistGen;
    NSInteger _searchGen;
    NSInteger _artistGen;
    NSInteger _matchGen;
    NSInteger _statusGen;
    NSInteger _coverGen;
    NSTimeInterval _listTimeout;
    NSTimeInterval _prepareTimeout;
    NSTimeInterval _streamTimeout;
}

- (id)initWithBaseURL:(NSString *)baseURL;
- (NSString *)baseURL;
- (void)setBaseURL:(NSString *)baseURL;
- (void)setListTimeout:(NSTimeInterval)seconds;
- (void)setPrepareTimeout:(NSTimeInterval)seconds;
- (void)setStreamTimeout:(NSTimeInterval)seconds;

- (NSInteger)fetchPlaylistsRefresh:(BOOL)refresh
                            target:(id)target
                            action:(SEL)action;

- (NSInteger)fetchPlaylistWithID:(NSString *)playlistID
                         refresh:(BOOL)refresh
                          target:(id)target
                          action:(SEL)action;

- (NSInteger)searchWithQuery:(NSString *)query
                        kind:(NSString *)kind
                      target:(id)target
                      action:(SEL)action;

- (NSInteger)fetchArtistWithID:(NSString *)artistID
                        target:(id)target
                        action:(SEL)action;

- (NSInteger)matchSongWithArtist:(NSString *)artist
                           title:(NSString *)title
                          target:(id)target
                          action:(SEL)action;

- (NSInteger)fetchStatusWithTarget:(id)target
                            action:(SEL)action;

- (void)createYouTubePlaylistWithTitle:(NSString *)title
                              videoIDs:(NSArray *)videoIDs
                               account:(NSString *)account
                             requestID:(NSString *)requestID
                                target:(id)target
                                action:(SEL)action;

- (NSInteger)fetchCoverAtPath:(NSString *)coverPath
                      trackID:(NSString *)trackID
                       target:(id)target
                       action:(SEL)action;

- (void)invalidatePendingListRequests;
- (void)invalidatePendingMatchRequests;
- (void)invalidatePendingCoverRequests;

- (void)prepareTrackID:(NSString *)trackID
               nextIDs:(NSArray *)nextIDs
                 retry:(BOOL)retry
            generation:(NSInteger)generation
                target:(id)target
                action:(SEL)action;

- (void)prepareTrackID:(NSString *)trackID
               nextIDs:(NSArray *)nextIDs
                  kind:(NSString *)kind
                 retry:(BOOL)retry
            generation:(NSInteger)generation
                target:(id)target
                action:(SEL)action;

- (void)requestStreamForVideoID:(NSString *)videoID
                          start:(double)startSeconds
                        quality:(NSString *)quality
                     generation:(NSInteger)generation
                         target:(id)target
                         action:(SEL)action;

- (void)requestChatPath:(NSString *)subpath
                 method:(NSString *)method
                   body:(NSString *)formBody
                timeout:(NSTimeInterval)timeout
                   kind:(NSString *)kind
              contextID:(NSString *)contextID
             generation:(NSInteger)generation
                 target:(id)target
                 action:(SEL)action;

+ (NSString *)percentEncode:(NSString *)input;
+ (NSString *)signInAgainMessage;
+ (NSString *)unreachableMessage;

@end

#endif
