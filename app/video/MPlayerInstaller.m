/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Asynchronous runner for Resources/get-mplayer.sh.
 */

#import "MPlayerInstaller.h"
#import "Api.h"
#include <signal.h>

@interface G4MPlayerInstaller (Private)
- (void)_handleOutput:(NSNotification *)note;
- (void)_handleTaskEnded:(NSNotification *)note;
- (void)_parseLines;
- (void)_handleLine:(NSString *)line;
- (void)_finishIfReady;
- (void)_cleanupTask;
@end

@implementation G4MPlayerInstaller

+ (NSString *)defaultScriptPath {
    NSUserDefaults *defaults;
    NSString *overridePath;
    NSString *resPath;
    NSString *cand;
    NSFileManager *fm;

    defaults = [NSUserDefaults standardUserDefaults];
    overridePath = [defaults stringForKey:@"GetMPlayerScript"];
    if (overridePath != nil && [overridePath length] > 0) {
        return overridePath;
    }

    fm = [NSFileManager defaultManager];
    resPath = [[NSBundle mainBundle] resourcePath];
    if (resPath != nil && [resPath length] > 0) {
        cand = [resPath stringByAppendingPathComponent:@"get-mplayer.sh"];
        if ([fm fileExistsAtPath:cand]) {
            return cand;
        }
    }
    return nil;
}

- (id)initWithBaseURL:(NSString *)baseURL
           scriptPath:(NSString *)scriptPath
           supportDir:(NSString *)supportDir {
    self = [super init];
    if (self != nil) {
        _baseURL = [baseURL copy];
        _scriptPath = [scriptPath copy];
        _supportDir = [supportDir copy];
        _delegate = nil;

        _task = nil;
        _outPipe = nil;
        _stdoutBuf = [[NSMutableString alloc] init];
        _running = NO;
        _cancelled = NO;
        _finished = NO;
        _taskEnded = NO;
        _eofReached = NO;
        _terminationStatus = -1;

        _okPath = nil;
        _errorCode = nil;
        _errorMessage = nil;
    }
    return self;
}

- (void)dealloc {
    _delegate = nil;
    [self cancel];
    [_baseURL release];
    [_scriptPath release];
    [_supportDir release];
    [_stdoutBuf release];
    [_okPath release];
    [_errorCode release];
    [_errorMessage release];
    [super dealloc];
}

- (void)setDelegate:(id)delegate {
    _delegate = delegate;
}

- (BOOL)isRunning {
    return _running;
}

- (BOOL)start {
    NSFileManager *fm;
    NSPipe *outPipe;
    NSArray *args;
    NSArray *modes;

    if (_running) {
        return NO;
    }
    fm = [NSFileManager defaultManager];
    if (_scriptPath == nil || ![fm fileExistsAtPath:_scriptPath]) {
        G4LogWrite(@"mplayer_get missing script");
        if (_delegate != nil
            && [_delegate respondsToSelector:@selector(mplayerInstaller:didFailWithCode:message:)]) {
            [_delegate mplayerInstaller:self
                        didFailWithCode:@"INSTALL_FAILED"
                                message:@"The MPlayer helper script is missing from G4 Video.app."];
        }
        return NO;
    }

    [_stdoutBuf setString:@""];
    [_okPath release];
    _okPath = nil;
    [_errorCode release];
    _errorCode = nil;
    [_errorMessage release];
    _errorMessage = nil;
    _cancelled = NO;
    _finished = NO;
    _taskEnded = NO;
    _eofReached = NO;
    _terminationStatus = -1;

    outPipe = [[NSPipe pipe] retain];
    [_outPipe release];
    _outPipe = outPipe;
    args = [NSArray arrayWithObjects:
        _scriptPath,
        (_baseURL != nil ? _baseURL : @"http://10.77.0.1:8080"),
        (_supportDir != nil ? _supportDir : @""),
        nil];

    _task = [[NSTask alloc] init];
    [_task setLaunchPath:@"/bin/sh"];
    [_task setArguments:args];
    [_task setStandardOutput:outPipe];
    [_task setStandardError:outPipe];

    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(_handleOutput:)
               name:NSFileHandleReadCompletionNotification
             object:[outPipe fileHandleForReading]];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(_handleTaskEnded:)
               name:NSTaskDidTerminateNotification
             object:_task];

    [_task launch];
    _running = YES;

    modes = [NSArray arrayWithObjects:
        NSDefaultRunLoopMode,
        NSEventTrackingRunLoopMode,
        NSModalPanelRunLoopMode,
        nil];
    [[outPipe fileHandleForReading] readInBackgroundAndNotifyForModes:modes];
    G4LogWrite(@"mplayer_get started pid=%d", [_task processIdentifier]);
    return YES;
}

- (void)cancel {
    NSTask *oldTask;
    NSTimeInterval deadline;
    int pid;

    if (!_running && _task == nil) {
        return;
    }
    _cancelled = YES;
    _running = NO;
    oldTask = _task;
    _task = nil;

    [[NSNotificationCenter defaultCenter] removeObserver:self];

    if (oldTask != nil) {
        pid = [oldTask processIdentifier];
        if ([oldTask isRunning]) {
            [oldTask terminate];
            deadline = [NSDate timeIntervalSinceReferenceDate] + 1.5;
            while ([oldTask isRunning]
                   && [NSDate timeIntervalSinceReferenceDate] < deadline) {
                [[NSRunLoop currentRunLoop]
                    runMode:NSDefaultRunLoopMode
                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
            }
            if ([oldTask isRunning] && pid > 0) {
                kill(pid, SIGKILL);
            }
        }
        [oldTask release];
    }
    if (_outPipe != nil) {
        [_outPipe release];
        _outPipe = nil;
    }

    if (!_finished) {
        _finished = YES;
        G4LogWrite(@"mplayer_get cancelled");
        if (_delegate != nil
            && [_delegate respondsToSelector:@selector(mplayerInstallerDidCancel:)]) {
            [_delegate mplayerInstallerDidCancel:self];
        }
    }
}

- (void)_cleanupTask {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_task != nil) {
        [_task release];
        _task = nil;
    }
    if (_outPipe != nil) {
        [_outPipe release];
        _outPipe = nil;
    }
    _running = NO;
}

- (void)_handleOutput:(NSNotification *)note {
    NSData *data;
    NSString *chunk;
    NSArray *modes;

    if (_cancelled || _finished) {
        return;
    }
    data = [[note userInfo] objectForKey:NSFileHandleNotificationDataItem];
    if (data == nil || [data length] == 0) {
        _eofReached = YES;
        [self _finishIfReady];
        return;
    }
    chunk = [[[NSString alloc] initWithData:data
                                   encoding:NSUTF8StringEncoding] autorelease];
    if (chunk == nil) {
        chunk = [[[NSString alloc] initWithData:data
                                       encoding:NSISOLatin1StringEncoding] autorelease];
    }
    if (chunk != nil) {
        [_stdoutBuf appendString:chunk];
        [self _parseLines];
    }
    if (_running && !_cancelled && !_finished) {
        modes = [NSArray arrayWithObjects:
            NSDefaultRunLoopMode,
            NSEventTrackingRunLoopMode,
            NSModalPanelRunLoopMode,
            nil];
        [[note object] readInBackgroundAndNotifyForModes:modes];
    }
}

- (void)_parseLines {
    NSRange nl;
    NSString *line;

    while (YES) {
        nl = [_stdoutBuf rangeOfString:@"\n"];
        if (nl.location == NSNotFound) {
            break;
        }
        line = [_stdoutBuf substringToIndex:nl.location];
        [_stdoutBuf deleteCharactersInRange:NSMakeRange(0, NSMaxRange(nl))];
        [self _handleLine:line];
    }
}

- (void)_handleLine:(NSString *)line {
    NSString *trimmed;
    NSString *stage;
    NSString *msg;
    double pct;
    NSString *rest;
    NSRange sp;

    if (line == nil) {
        return;
    }
    trimmed = [line stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length] == 0) {
        return;
    }

    if ([trimmed hasPrefix:@"STAGE "]) {
        stage = [trimmed substringFromIndex:6];
        msg = @"Getting MPlayer...";
        pct = 20.0;
        if ([stage isEqualToString:@"checking"]) {
            msg = @"Checking free disk space...";
            pct = 10.0;
        } else if ([stage isEqualToString:@"downloading"]) {
            msg = @"Downloading MPlayer from Raspberry Pi (18 MB)...";
            pct = 35.0;
        } else if ([stage isEqualToString:@"verifying"]) {
            msg = @"Verifying MPlayer checksum...";
            pct = 65.0;
        } else if ([stage isEqualToString:@"mounting"]) {
            msg = @"Opening MPlayer disk image...";
            pct = 80.0;
        } else if ([stage isEqualToString:@"installing"]) {
            msg = @"Installing MPlayer...";
            pct = 92.0;
        }
        if (_delegate != nil
            && [_delegate respondsToSelector:@selector(mplayerInstaller:didUpdateStage:message:progress:)]) {
            [_delegate mplayerInstaller:self
                         didUpdateStage:stage
                                message:msg
                               progress:pct];
        }
        return;
    }

    if ([trimmed hasPrefix:@"OK "]) {
        [_okPath release];
        _okPath = [[trimmed substringFromIndex:3] copy];
        return;
    }

    if ([trimmed hasPrefix:@"ERROR "]) {
        rest = [trimmed substringFromIndex:6];
        sp = [rest rangeOfString:@" "];
        [_errorCode release];
        [_errorMessage release];
        if (sp.location != NSNotFound) {
            _errorCode = [[rest substringToIndex:sp.location] copy];
            _errorMessage = [[rest substringFromIndex:NSMaxRange(sp)] copy];
        } else {
            _errorCode = [rest copy];
            _errorMessage = [@"Could not install MPlayer." copy];
        }
        return;
    }
}

- (void)_handleTaskEnded:(NSNotification *)note {
    if (_cancelled || _finished || [note object] != _task) {
        return;
    }
    _terminationStatus = [_task terminationStatus];
    _taskEnded = YES;
    [self _finishIfReady];
}

- (void)_finishIfReady {
    int status;

    if (_cancelled || _finished || !_taskEnded || !_eofReached) {
        return;
    }
    [self _parseLines];
    if ([_stdoutBuf length] > 0) {
        [self _handleLine:_stdoutBuf];
        [_stdoutBuf setString:@""];
    }

    status = _terminationStatus;
    _finished = YES;
    [self _cleanupTask];

    if (status == 0 && _okPath != nil && [_okPath length] > 0
        && [[NSFileManager defaultManager] isExecutableFileAtPath:_okPath]) {
        G4LogWrite(@"mplayer_get ok");
        if (_delegate != nil
            && [_delegate respondsToSelector:@selector(mplayerInstaller:didFinishWithPath:)]) {
            [_delegate mplayerInstaller:self didFinishWithPath:_okPath];
        }
        return;
    }

    if (_errorCode == nil || [_errorCode length] == 0) {
        [_errorCode release];
        _errorCode = [@"INSTALL_FAILED" copy];
    }
    if (_errorMessage == nil || [_errorMessage length] == 0) {
        [_errorMessage release];
        _errorMessage = [@"Could not install MPlayer." copy];
    }
    G4LogWrite(@"mplayer_get failed code=%@ status=%d", _errorCode, status);
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(mplayerInstaller:didFailWithCode:message:)]) {
        [_delegate mplayerInstaller:self
                    didFailWithCode:_errorCode
                            message:_errorMessage];
    }
}

@end
