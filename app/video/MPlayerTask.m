/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 *
 * Manages one MPlayer slave process with shared-memory video via
 * Distributed Objects (MPlayerOSXVOProto).
 */

#import "MPlayerTask.h"
#import "Api.h"
#include <sys/mman.h>
#include <fcntl.h>
#include <signal.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>

static int gMPlayerRunSeq = 0;
static BOOL gIgnoreDefaultsMPlayerPath = NO;

@interface MPlayerTask (Private)
- (void)_sendCommand:(NSString *)cmd;
- (void)_unmapSharedMemory;
- (void)_cleanupConnectionAndShm;
- (void)_handleOutput:(NSNotification *)note;
- (void)_handleTaskEnded:(NSNotification *)note;
- (void)_parseOutputLines;
@end

@implementation MPlayerTask

+ (void)initialize {
    signal(SIGPIPE, SIG_IGN);
}

+ (NSString *)mplayerSupportDirectory {
    NSUserDefaults *defaults;
    NSString *overrideDir;

    defaults = [NSUserDefaults standardUserDefaults];
    overrideDir = [defaults stringForKey:@"MPlayerSupportDir"];
    if (overrideDir != nil && [overrideDir length] > 0) {
        return overrideDir;
    }
    return [[NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Application Support"] stringByAppendingPathComponent:@"G4 Video"];
}

+ (NSString *)installedMPlayerPath {
    return [[self mplayerSupportDirectory] stringByAppendingPathComponent:
        @"mplayer.app/Contents/MacOS/mplayer"];
}

+ (void)setIgnoreDefaultsMPlayerPath:(BOOL)ignore {
    gIgnoreDefaultsMPlayerPath = ignore;
}

+ (NSString *)defaultMPlayerPath {
    NSUserDefaults *defaults;
    NSString *overridePath;
    NSString *resPath;
    NSString *cand;
    NSFileManager *fm;

    defaults = [NSUserDefaults standardUserDefaults];
    if (!gIgnoreDefaultsMPlayerPath) {
        overridePath = [defaults stringForKey:@"MPlayerPath"];
        if (overridePath != nil && [overridePath length] > 0) {
            return overridePath;
        }
    }

    fm = [NSFileManager defaultManager];
    resPath = [[NSBundle mainBundle] resourcePath];
    if (resPath != nil && [resPath length] > 0) {
        cand = [resPath stringByAppendingPathComponent:
            @"mplayer.app/Contents/MacOS/mplayer"];
        if ([fm isExecutableFileAtPath:cand]) {
            return cand;
        }
        cand = [resPath stringByAppendingPathComponent:@"mplayer"];
        if ([fm isExecutableFileAtPath:cand]) {
            return cand;
        }
    }

    cand = [self installedMPlayerPath];
    if (cand != nil && [fm isExecutableFileAtPath:cand]) {
        return cand;
    }
    return nil;
}

- (id)initWithMPlayerPath:(NSString *)mplayerPath
                      url:(NSString *)url
              pictureView:(PictureView *)pictureView
            initialVolume:(float)volume {
    self = [super init];
    if (self != nil) {
        gMPlayerRunSeq += 1;
        _mplayerPath = [mplayerPath copy];
        _url = [url copy];
        _bufferName = [[NSString alloc] initWithFormat:@"g4v%d.%d",
            (int)getpid(), gMPlayerRunSeq];
        _pictureView = [pictureView retain];
        _delegate = nil;

        _task = nil;
        _conn = nil;
        _stdoutBuf = [[NSMutableString alloc] init];

        _pic = NULL;
        _picW = 0;
        _picH = 0;
        _picSize = 0;

        _running = NO;
        _stopping = NO;
        _paused = NO;
        _hasFirstFrame = NO;
        if (volume < 0.0f) {
            volume = 0.0f;
        } else if (volume > 25.0f) {
            volume = 25.0f;
        }
        _volume = volume;
        _quitTimeout = 2.0;
        _lastFrameTime = 0.0;
        _pid = 0;
    }
    return self;
}

- (void)dealloc {
    [self stopAndWait];
    [_mplayerPath release];
    [_url release];
    [_bufferName release];
    [_pictureView release];
    [_stdoutBuf release];
    [super dealloc];
}

- (void)setDelegate:(id)delegate {
    _delegate = delegate;
}

- (void)setQuitTimeout:(NSTimeInterval)seconds {
    if (seconds > 0.0) {
        _quitTimeout = seconds;
    }
}

- (BOOL)isRunning { return _running; }
- (BOOL)hasFirstFrame { return _hasFirstFrame; }
- (NSTimeInterval)lastFrameTime { return _lastFrameTime; }
- (int)processIdentifier { return _pid; }
- (NSString *)bufferName { return _bufferName; }
- (BOOL)isPaused { return _paused; }

/* --- MPlayerOSXVOProto (called by MPlayer via Distributed Objects) --- */

- (int) startWithWidth: (bycopy int)w
            withHeight: (bycopy int)h
             withBytes: (bycopy int)b
            withAspect: (bycopy int)a {
    int fd;
    size_t sz;

    (void)a;
    if (_stopping) {
        return 1;
    }
    if (w <= 0 || h <= 0 || b <= 0 || w > 4096 || h > 4096 || b > 8) {
        G4LogWrite(@"mplayer bad frame geometry %dx%d b=%d", w, h, b);
        return 1;
    }
    fd = shm_open([_bufferName UTF8String], O_RDONLY, 0);
    if (fd < 0) {
        G4LogWrite(@"mplayer shm_open failed: %s", strerror(errno));
        return 1;
    }
    [self _unmapSharedMemory];
    sz = (size_t)w * (size_t)h * (size_t)b;
    _pic = mmap(NULL, sz, PROT_READ, MAP_SHARED, fd, 0);
    close(fd);
    if (_pic == MAP_FAILED) {
        G4LogWrite(@"mplayer mmap failed: %s", strerror(errno));
        _pic = NULL;
        _picSize = 0;
        return 1;
    }
    _picW = w;
    _picH = h;
    _picSize = sz;
    [_pictureView setBuffer:_pic width:_picW height:_picH size:_picSize];
    /* Apply remembered volume once MPlayer's pipeline is up. */
    [self setVolume:_volume];
    G4LogWrite(@"mplayer vo_start %dx%d bytes=%d", w, h, b);
    return 0;
}

- (void) render {
    if (_stopping || _pic == NULL) {
        return;
    }
    _lastFrameTime = [NSDate timeIntervalSinceReferenceDate];
    [_pictureView showFrame];
    if (!_hasFirstFrame) {
        _hasFirstFrame = YES;
        if (_delegate != nil
            && [_delegate respondsToSelector:@selector(mplayerTask:didRenderFirstFrameWithWidth:height:)]) {
            [_delegate mplayerTask:self
      didRenderFirstFrameWithWidth:_picW
                            height:_picH];
        }
    } else if (_delegate != nil
               && [_delegate respondsToSelector:@selector(mplayerTaskDidRenderFrame:)]) {
        [_delegate mplayerTaskDidRenderFrame:self];
    }
}

- (void) stop {
    [self _unmapSharedMemory];
}

- (void) toggleFullscreen {
}

- (void) ontop {
}

/* --- Process control --- */

- (BOOL)start {
    NSFileManager *fm;
    NSMutableArray *args;
    NSPipe *inPipe;
    NSPipe *outPipe;
    NSArray *modes;

    if (_running || _mplayerPath == nil || _url == nil) {
        return NO;
    }
    fm = [NSFileManager defaultManager];
    if (![fm isExecutableFileAtPath:_mplayerPath]) {
        G4LogWrite(@"mplayer binary missing or not executable");
        return NO;
    }

    _conn = [[NSConnection alloc] init];
    [_conn setRootObject:self];
    [_conn addRequestMode:NSEventTrackingRunLoopMode];
    [_conn addRequestMode:NSModalPanelRunLoopMode];
    if (![_conn registerName:_bufferName]) {
        G4LogWrite(@"mplayer failed to register DO name %@", _bufferName);
        [_conn setRootObject:nil];
        [_conn invalidate];
        [_conn release];
        _conn = nil;
        return NO;
    }

    args = [NSMutableArray arrayWithObjects:
        @"-slave",
        @"-quiet",
        @"-nolirc",
        @"-nojoystick",
        @"-noar",
        @"-noautosub",
        @"-nofontconfig",
        @"-osdlevel", @"0",
        @"-prefer-ipv4",
        @"-framedrop",
        @"-cache", @"4096",
        @"-cache-min", @"5",
        @"-vo", [@"macosx:buffer_name=" stringByAppendingString:_bufferName],
        _url,
        nil];

    inPipe = [NSPipe pipe];
    outPipe = [NSPipe pipe];

    _task = [[NSTask alloc] init];
    [_task setLaunchPath:_mplayerPath];
    [_task setArguments:args];
    [_task setStandardInput:inPipe];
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

    _stopping = NO;
    _paused = NO;
    _hasFirstFrame = NO;
    _lastFrameTime = 0.0;
    [_stdoutBuf setString:@""];

    [_task launch];
    _running = YES;
    _pid = [_task processIdentifier];

    modes = [NSArray arrayWithObjects:
        NSDefaultRunLoopMode,
        NSEventTrackingRunLoopMode,
        NSModalPanelRunLoopMode,
        nil];
    [[outPipe fileHandleForReading] readInBackgroundAndNotifyForModes:modes];
    G4LogWrite(@"mplayer launched pid=%d buf=%@", _pid, _bufferName);
    return YES;
}

- (void)_sendCommand:(NSString *)cmd {
    NSPipe *inPipe;
    NSFileHandle *fh;
    NSData *data;
    int fd;
    const unsigned char *bytes;
    size_t total;
    size_t written;
    ssize_t n;

    if (!_running || _task == nil || ![_task isRunning] || cmd == nil) {
        return;
    }
    inPipe = [_task standardInput];
    if (inPipe == nil) {
        return;
    }
    fh = [inPipe fileHandleForWriting];
    if (fh == nil) {
        return;
    }
    fd = [fh fileDescriptor];
    if (fd < 0) {
        return;
    }
    data = [[cmd stringByAppendingString:@"\n"] dataUsingEncoding:NSASCIIStringEncoding];
    if (data == nil || [data length] == 0) {
        return;
    }
    bytes = (const unsigned char *)[data bytes];
    total = (size_t)[data length];
    written = 0;
    while (written < total) {
        n = write(fd, bytes + written, total - written);
        if (n <= 0) {
            break;
        }
        written += (size_t)n;
    }
}

- (void)setPaused:(BOOL)paused {
    if (!_running || _stopping || _paused == paused) {
        return;
    }
    [self _sendCommand:@"pause"];
    _paused = paused;
    if (!_paused) {
        _lastFrameTime = [NSDate timeIntervalSinceReferenceDate];
    }
}

- (void)setVolume:(float)volume {
    NSString *cmd;

    if (volume < 0.0f) {
        volume = 0.0f;
    } else if (volume > 25.0f) {
        volume = 25.0f;
    }
    _volume = volume;
    if (!_running || _stopping) {
        return;
    }
    if (_paused) {
        cmd = [NSString stringWithFormat:@"pausing_keep_force volume %.0f 1", _volume];
    } else {
        cmd = [NSString stringWithFormat:@"volume %.0f 1", _volume];
    }
    [self _sendCommand:cmd];
}

- (void)requestTimePosition {
    /* Never send get_time_pos while paused: it would step one frame. */
    if (!_running || _stopping || _paused) {
        return;
    }
    [self _sendCommand:@"get_time_pos"];
}

- (void)stopAndWait {
    NSTask *oldTask;
    NSTimeInterval deadline;
    int pid;

    if (_stopping && _task == nil && _conn == nil && _pic == NULL) {
        return;
    }
    _stopping = YES;
    oldTask = _task;
    _task = nil;
    _running = NO;

    [[NSNotificationCenter defaultCenter] removeObserver:self];

    if (oldTask != nil) {
        pid = [oldTask processIdentifier];
        if ([oldTask isRunning]) {
            NSPipe *inPipe = [oldTask standardInput];
            if (inPipe != nil) {
                NSFileHandle *fh = [inPipe fileHandleForWriting];
                int fd = (fh != nil) ? [fh fileDescriptor] : -1;
                if (fd >= 0) {
                    const char *q = "quit\n";
                    (void)write(fd, q, 5);
                }
            }
            /* Pump the run loop briefly so any in-flight DO render returns
             * cleanly and MPlayer can process quit without deadlocking. */
            deadline = [NSDate timeIntervalSinceReferenceDate] + _quitTimeout;
            while ([oldTask isRunning]
                   && [NSDate timeIntervalSinceReferenceDate] < deadline) {
                [[NSRunLoop currentRunLoop]
                    runMode:NSDefaultRunLoopMode
                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
            }
            if ([oldTask isRunning] && pid > 0) {
                G4LogWrite(@"mplayer force-killing pid=%d", pid);
                kill(pid, SIGKILL);
                deadline = [NSDate timeIntervalSinceReferenceDate] + 1.0;
                while ([oldTask isRunning]
                       && [NSDate timeIntervalSinceReferenceDate] < deadline) {
                    [[NSRunLoop currentRunLoop]
                        runMode:NSDefaultRunLoopMode
                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
                }
            }
        }
        [oldTask release];
    }

    _pid = 0;
    [self _unmapSharedMemory];
    [self _cleanupConnectionAndShm];
}

- (void)_unmapSharedMemory {
    [_pictureView setBuffer:NULL width:0 height:0 size:0];
    if (_pic != NULL) {
        munmap(_pic, _picSize);
        _pic = NULL;
    }
    _picW = 0;
    _picH = 0;
    _picSize = 0;
}

- (void)_cleanupConnectionAndShm {
    if (_conn != nil) {
        [_conn setRootObject:nil];
        [_conn invalidate];
        [_conn release];
        _conn = nil;
    }
    if (_bufferName != nil) {
        shm_unlink([_bufferName UTF8String]);
    }
}

- (void)_handleOutput:(NSNotification *)note {
    NSData *data;
    NSString *chunk;
    NSArray *modes;

    if (_stopping) {
        return;
    }
    data = [[note userInfo] objectForKey:NSFileHandleNotificationDataItem];
    if (data == nil || [data length] == 0) {
        return;
    }
    chunk = [[[NSString alloc] initWithData:data
                                   encoding:NSISOLatin1StringEncoding] autorelease];
    if (chunk != nil) {
        [_stdoutBuf appendString:chunk];
        if ([_stdoutBuf length] > 32768) {
            [_stdoutBuf deleteCharactersInRange:NSMakeRange(0, [_stdoutBuf length] - 16384)];
        }
        [self _parseOutputLines];
    }
    if (_running && !_stopping) {
        modes = [NSArray arrayWithObjects:
            NSDefaultRunLoopMode,
            NSEventTrackingRunLoopMode,
            NSModalPanelRunLoopMode,
            nil];
        [[note object] readInBackgroundAndNotifyForModes:modes];
    }
}

- (void)_parseOutputLines {
    NSRange nl;
    NSString *line;
    NSRange tag;
    double pos;

    while (YES) {
        nl = [_stdoutBuf rangeOfString:@"\n"];
        if (nl.location == NSNotFound) {
            break;
        }
        line = [_stdoutBuf substringToIndex:nl.location];
        [_stdoutBuf deleteCharactersInRange:NSMakeRange(0, NSMaxRange(nl))];

        tag = [line rangeOfString:@"ANS_TIME_POSITION="];
        if (tag.length > 0) {
            pos = [[line substringFromIndex:NSMaxRange(tag)] doubleValue];
            if (pos >= 0.0
                && _delegate != nil
                && [_delegate respondsToSelector:@selector(mplayerTask:didUpdateTimePosition:)]) {
                [_delegate mplayerTask:self didUpdateTimePosition:pos];
            }
        }
    }
}

- (void)_handleTaskEnded:(NSNotification *)note {
    int status;

    if (_stopping || [note object] != _task) {
        return;
    }
    status = [_task terminationStatus];
    _running = NO;
    _pid = 0;

    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_task release];
    _task = nil;

    [self _unmapSharedMemory];
    [self _cleanupConnectionAndShm];

    G4LogWrite(@"mplayer ended status=%d", status);
    if (_delegate != nil
        && [_delegate respondsToSelector:@selector(mplayerTask:didTerminateWithStatus:)]) {
        [_delegate mplayerTask:self didTerminateWithStatus:status];
    }
}

@end
