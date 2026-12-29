/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Felix
 */

/* Imitation MPlayer for macOS tests.
 *
 * Implements the exact Distributed Objects protocol (MPlayerOSXVOProto),
 * POSIX shared memory (shm_open + ftruncate + mmap), and slave stdin/stdout
 * commands (pause, get_time_pos, volume, pausing_keep_force volume, quit).
 *
 * Optional environment variables used by test_video.m:
 *   FAKE_MPLAYER_CMD_LOG    path to append every received stdin command
 *   FAKE_MPLAYER_STALL_FILE if this path exists, stop calling render()
 *   FAKE_MPLAYER_EARLY_FILE if this path exists, exit cleanly after 3 frames
 *   FAKE_MPLAYER_HANG_QUIT  if "1", ignore quit (tests SIGKILL fallback)
 */

#import <Cocoa/Cocoa.h>
#include <sys/mman.h>
#include <sys/select.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

@protocol MPlayerOSXVOProto
- (int) startWithWidth: (bycopy int)width
            withHeight: (bycopy int)height
             withBytes: (bycopy int)bytes
            withAspect: (bycopy int)aspect;
- (void) stop;
- (void) render;
- (void) toggleFullscreen;
- (void) ontop;
@end

static void appendCmdLog(const char *logPath, const char *line) {
    FILE *fp;
    if (logPath == NULL || logPath[0] == '\0') {
        return;
    }
    fp = fopen(logPath, "a");
    if (fp != NULL) {
        fprintf(fp, "%s\n", line);
        fclose(fp);
    }
}

static int fileExists(const char *path) {
    if (path == NULL || path[0] == '\0') {
        return 0;
    }
    return access(path, F_OK) == 0;
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool;
    NSString *bufName = nil;
    NSString *urlStr = nil;
    const char *cmdLog = getenv("FAKE_MPLAYER_CMD_LOG");
    const char *stallFile = getenv("FAKE_MPLAYER_STALL_FILE");
    const char *earlyFile = getenv("FAKE_MPLAYER_EARLY_FILE");
    const char *hangQuit = getenv("FAKE_MPLAYER_HANG_QUIT");
    int i;
    int w = 426;
    int h = 240;
    int bytes = 2;
    size_t sz;
    int shmFd = -1;
    unsigned char *buf = NULL;
    NSDistantObject *rawProxy = nil;
    id<MPlayerOSXVOProto> proxy = nil;
    int paused = 0;
    int frames = 0;
    double playTime = 0.0;
    char lineBuf[512];
    size_t lineLen = 0;
    int shouldQuit = 0;
    int exitCode = 0;
    int didEarly = 0;

    signal(SIGPIPE, SIG_IGN);
    pool = [[NSAutoreleasePool alloc] init];

    for (i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-vo") == 0 && i + 1 < argc) {
            const char *vo = argv[++i];
            const char *eq = strstr(vo, "buffer_name=");
            if (eq != NULL) {
                bufName = [NSString stringWithUTF8String:(eq + 12)];
            }
        } else if (argv[i][0] != '-') {
            urlStr = [NSString stringWithUTF8String:argv[i]];
        }
    }

    if (bufName == nil || [bufName length] == 0) {
        fprintf(stderr, "fake_mplayer: missing buffer_name\n");
        [pool release];
        return 2;
    }
    (void)urlStr;

    /* Connect to the app's Distributed Objects server (retry briefly). */
    for (i = 0; i < 40; i++) {
        rawProxy = [NSConnection rootProxyForConnectionWithRegisteredName:bufName host:nil];
        if (rawProxy != nil) {
            break;
        }
        usleep(25000);
    }
    if (rawProxy == nil) {
        fprintf(stderr, "fake_mplayer: could not connect to DO %s\n", [bufName UTF8String]);
        [pool release];
        return 3;
    }
    [rawProxy setProtocolForProxy:@protocol(MPlayerOSXVOProto)];
    proxy = (id<MPlayerOSXVOProto>)rawProxy;

    /* Create POSIX shared memory matching real MPlayer's vo_macosx. */
    sz = (size_t)w * (size_t)h * (size_t)bytes;
    shm_unlink([bufName UTF8String]);
    shmFd = shm_open([bufName UTF8String], O_CREAT | O_RDWR, 0600);
    if (shmFd < 0) {
        fprintf(stderr, "fake_mplayer: shm_open failed\n");
        [pool release];
        return 4;
    }
    if (ftruncate(shmFd, (off_t)sz) != 0) {
        close(shmFd);
        shm_unlink([bufName UTF8String]);
        [pool release];
        return 5;
    }
    buf = mmap(NULL, sz, PROT_READ | PROT_WRITE, MAP_SHARED, shmFd, 0);
    close(shmFd);
    if (buf == MAP_FAILED) {
        shm_unlink([bufName UTF8String]);
        [pool release];
        return 6;
    }
    memset(buf, 0x80, sz);

    if ([proxy startWithWidth:w withHeight:h withBytes:bytes withAspect:0] != 0) {
        munmap(buf, sz);
        shm_unlink([bufName UTF8String]);
        [pool release];
        return 7;
    }

    /* Set stdin non-blocking so we can service commands and render frames. */
    fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK);

    while (!shouldQuit) {
        fd_set rfds;
        struct timeval tv;
        int ready;

        FD_ZERO(&rfds);
        FD_SET(STDIN_FILENO, &rfds);
        tv.tv_sec = 0;
        tv.tv_usec = 30000; /* 30 ms tick */

        ready = select(STDIN_FILENO + 1, &rfds, NULL, NULL, &tv);
        if (ready > 0 && FD_ISSET(STDIN_FILENO, &rfds)) {
            char tmp[256];
            ssize_t n = read(STDIN_FILENO, tmp, sizeof(tmp));
            if (n == 0) {
                /* EOF on stdin -> parent closed pipe or was force-killed. */
                shouldQuit = 1;
                break;
            }
            if (n > 0) {
                ssize_t k;
                for (k = 0; k < n; k++) {
                    char c = tmp[k];
                    if (c == '\r') {
                        continue;
                    }
                    if (c == '\n') {
                        lineBuf[lineLen] = '\0';
                        if (lineLen > 0) {
                            appendCmdLog(cmdLog, lineBuf);
                            if (strcmp(lineBuf, "pause") == 0) {
                                paused = !paused;
                            } else if (strcmp(lineBuf, "get_time_pos") == 0) {
                                printf("ANS_TIME_POSITION=%.2f\n", playTime);
                                fflush(stdout);
                            } else if (strcmp(lineBuf, "quit") == 0) {
                                if (!(hangQuit != NULL && strcmp(hangQuit, "1") == 0)) {
                                    shouldQuit = 1;
                                }
                            }
                        }
                        lineLen = 0;
                    } else if (lineLen + 1 < sizeof(lineBuf)) {
                        lineBuf[lineLen++] = c;
                    }
                }
            }
        }

        if (shouldQuit) {
            break;
        }

        if (!paused) {
            if (!fileExists(stallFile)) {
                playTime += 0.25;
                buf[0] = (unsigned char)(frames & 0xFF);
                @try {
                    [proxy render];
                } @catch (NSException *ex) {
                    (void)ex;
                    shouldQuit = 1;
                    break;
                }
                frames += 1;
                if (!didEarly && frames >= 3 && fileExists(earlyFile)) {
                    didEarly = 1;
                    shouldQuit = 1;
                    exitCode = 0;
                    break;
                }
            }
        }
    }

    @try {
        [proxy stop];
    } @catch (NSException *ex) {
        (void)ex;
    }

    munmap(buf, sz);
    shm_unlink([bufName UTF8String]);
    [pool release];
    return exitCode;
}
