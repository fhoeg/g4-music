/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Local playlists stored on the iMac (Tiger 10.4 / Objective-C 1.0, ASCII only).
 * Stored in ~/Library/Application Support/G4 Music/Playlists.plist, written
 * atomically. A damaged file is moved aside and never overwritten.
 */

#ifndef G4_LOCAL_PLAYLISTS_H
#define G4_LOCAL_PLAYLISTS_H

#import "Compat.h"

#define G4_LOCAL_PLAYLIST_MAX_COUNT       50
#define G4_LOCAL_PLAYLIST_MAX_TRACKS      100
#define G4_LOCAL_PLAYLIST_MAX_TITLE_CHARS 60

@interface G4LocalPlaylistStore : NSObject {
    NSString *_filePath;
    NSMutableArray *_playlists;
    NSString *_lastChatPlaylistID;
    NSString *_lastDamagedBackupPath;
    NSString *_lastErrorMessage;
    BOOL _refuseSaveForDamagedFile;
    unsigned int _idSeq;
}

+ (BOOL)isLocalPlaylistID:(NSString *)playlistID;
+ (NSString *)defaultFilePath;

- (id)initWithFilePath:(NSString *)filePath;
- (NSString *)filePath;
- (NSString *)lastDamagedBackupPath;
- (NSString *)lastErrorMessage;
- (BOOL)hasUnmovedDamagedFile;

- (BOOL)load;
- (BOOL)save;

- (NSArray *)playlists;
- (NSDictionary *)playlistWithID:(NSString *)playlistID;
- (NSArray *)playlistsMatchingTitle:(NSString *)title;
- (NSString *)lastChatPlaylistID;
- (BOOL)setLastChatPlaylistID:(NSString *)playlistID;
- (NSArray *)tracksForPlaylistID:(NSString *)playlistID;
- (NSInteger)totalDurationSecondsForPlaylistID:(NSString *)playlistID;

- (NSString *)uniqueTitleForBaseTitle:(NSString *)baseTitle
                          excludingID:(NSString *)excludeID;

- (NSDictionary *)addPlaylistWithTitle:(NSString *)title
                                tracks:(NSArray *)tracks
                          errorMessage:(NSString **)outError;

- (BOOL)appendTracks:(NSArray *)tracks
        toPlaylistID:(NSString *)playlistID
          addedCount:(NSUInteger *)outAddedCount
        errorMessage:(NSString **)outError;

- (NSString *)renamePlaylistID:(NSString *)playlistID
                       toTitle:(NSString *)newTitle;

- (BOOL)deletePlaylistID:(NSString *)playlistID;

- (BOOL)removeTrack:(NSDictionary *)track
     fromPlaylistID:(NSString *)playlistID;

- (BOOL)isPlaylistSavedToYouTube:(NSString *)playlistID;
- (BOOL)isPlaylistSaveUncertain:(NSString *)playlistID;
- (NSString *)lastSaveRequestIDForPlaylistID:(NSString *)playlistID;
- (NSString *)generateAndStoreSaveRequestIDForPlaylistID:(NSString *)playlistID;
- (BOOL)markPlaylistSaveUncertain:(NSString *)playlistID;
- (BOOL)markPlaylistID:(NSString *)playlistID
        savedYouTubeID:(NSString *)youtubeID;

@end

#endif
