/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Asynchronous helper that runs Resources/get-mplayer.sh via NSTask without
 * blocking the main UI thread.
 */

#ifndef G4_MPLAYER_INSTALLER_H
#define G4_MPLAYER_INSTALLER_H

#import "Compat.h"

@interface G4MPlayerInstaller : NSObject {
    NSString *_baseURL;
    NSString *_scriptPath;
    NSString *_supportDir;
    id _delegate;

    NSTask *_task;
    NSPipe *_outPipe;
    NSMutableString *_stdoutBuf;
    BOOL _running;
    BOOL _cancelled;
    BOOL _finished;
    BOOL _taskEnded;
    BOOL _eofReached;
    int _terminationStatus;

    NSString *_okPath;
    NSString *_errorCode;
    NSString *_errorMessage;
}

+ (NSString *)defaultScriptPath;

- (id)initWithBaseURL:(NSString *)baseURL
           scriptPath:(NSString *)scriptPath
           supportDir:(NSString *)supportDir;

- (void)setDelegate:(id)delegate;
- (BOOL)isRunning;
- (BOOL)start;
- (void)cancel;

@end

@interface NSObject (G4MPlayerInstallerDelegate)
- (void)mplayerInstaller:(G4MPlayerInstaller *)installer
          didUpdateStage:(NSString *)stage
                 message:(NSString *)message
                progress:(double)progress;
- (void)mplayerInstaller:(G4MPlayerInstaller *)installer
       didFinishWithPath:(NSString *)mplayerPath;
- (void)mplayerInstaller:(G4MPlayerInstaller *)installer
         didFailWithCode:(NSString *)code
                 message:(NSString *)message;
- (void)mplayerInstallerDidCancel:(G4MPlayerInstaller *)installer;
@end

#endif
