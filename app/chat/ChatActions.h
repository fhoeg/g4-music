/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Chat action validator, playback-state tracker, and
 * NSDistributedNotificationCenter dispatcher for G4 Chat (Tiger 10.4 safe).
 *
 * Every action is re-validated here against the fixed 7-action list before
 * posting to G4 Music or G4 Video. If the target app is not running, it is
 * launched via NSWorkspace and the single command waits for its ready message.
 */

#ifndef G4_CHAT_ACTIONS_H
#define G4_CHAT_ACTIONS_H

#import "Compat.h"
#import "Api.h"
#import "G4IPC.h"

@interface G4ChatActionController : NSObject {
    id _delegate;
    BOOL _ipcRegistered;
    BOOL _musicReady;
    BOOL _videoReady;
    NSString *_musicState;
    NSString *_musicTitle;
    NSString *_musicArtist;
    NSInteger _musicVolume;
    NSMutableArray *_musicLocalPlaylists;
    NSString *_musicSelectedPlaylist;
    NSString *_musicLastPlaylist;
    BOOL _hasMusicLocalPlaylistsInfo;

    NSDictionary *_pendingMusicCommand;
    NSString *_pendingMusicMindID;
    NSTimer *_musicLaunchTimer;

    NSDictionary *_pendingVideoCommand;
    NSString *_pendingVideoMindID;
    NSTimer *_videoLaunchTimer;

    NSTimeInterval _launchTimeout;

    /* Test hooks (disabled in production) */
    BOOL _testingMode;
    BOOL _testMusicRunning;
    BOOL _testVideoRunning;
    NSMutableArray *_testLaunchedApps;
    NSMutableArray *_testPingedApps;
    NSMutableArray *_testPostedCommands;
}

+ (NSDictionary *)validateServerAction:(NSDictionary *)rawAction;
+ (NSString *)stripRawActionLines:(NSString *)text;
+ (NSString *)noteForDispatchedCommand:(NSDictionary *)cmd;

- (id)initWithDelegate:(id)delegate;
- (void)startObserving;
- (void)stopObserving;

- (BOOL)isMusicReady;
- (BOOL)isVideoReady;
- (NSString *)currentMusicStateJSON;

/* Validates and dispatches one action from the server.
 * Returns YES if valid and dispatched/queued; NO if ignored.
 * Sets *outNote (if non-NULL) to a short grey status note for the chat. */
- (BOOL)dispatchServerAction:(NSDictionary *)rawAction
                   forMindID:(NSString *)mindID
              actionsAllowed:(BOOL)allowed
                     noteOut:(NSString **)outNote;

/* Direct state update (also used in tests) */
- (void)handleMusicStateInfo:(NSDictionary *)info;
- (void)handleVideoStateInfo:(NSDictionary *)info;

/* Test helpers */
- (void)setTestingMode:(BOOL)testing;
- (void)setTestingAppRunning:(BOOL)running forVideo:(BOOL)isVideo;
- (void)setLaunchTimeout:(NSTimeInterval)seconds;
- (NSArray *)testLaunchedApps;
- (NSArray *)testPingedApps;
- (NSArray *)testPostedCommands;
- (void)clearTestRecords;

@end

@interface NSObject (G4ChatActionDelegate)
- (void)actionController:(G4ChatActionController *)ctrl
             didEmitNote:(NSString *)note
               forMindID:(NSString *)mindID;
@end

#endif
