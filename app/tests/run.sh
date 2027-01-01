#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
# macOS test suite for G4 Music and G4 Video.
# Usage: sh app/tests/run.sh [app_dir]
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
APP_DIR=${1:-$(cd "$HERE/.." && pwd)}
if [ -f "$HERE/tiger-words.local.txt" ]; then
  WORDS_FILE="$HERE/tiger-words.local.txt"
else
  WORDS_FILE="$HERE/tiger-words.txt"
fi

TMP=$(mktemp -d /tmp/g4app-tests.XXXXXX)
SRV_PID=""
cleanup() {
  if [ -n "$SRV_PID" ]; then
    kill "$SRV_PID" 2>/dev/null || true
    wait "$SRV_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT HUP INT TERM

echo "=== [1/9] Tiger 10.4 / Objective-C 1.0 static check (G4 Music + G4 Video) ==="
python3 "$HERE/check_tiger.py" --words "$WORDS_FILE" --self-test "$APP_DIR"
if grep -q 'synchronize\]' "$APP_DIR/Player.m"; then
  echo "FAIL: Player.m must not call [defaults synchronize] on volume drag" >&2
  exit 1
fi
VIDEO_DIR="$APP_DIR/video"
if [ -d "$VIDEO_DIR" ]; then
  python3 "$HERE/check_tiger.py" --words "$WORDS_FILE" --extra-dir "$APP_DIR" --allow-mpin "$VIDEO_DIR"
fi

# Run a command with all video *.m files except PictureView.m appended safely.
run_with_video_srcs() {
  _rwv_cmd=$1
  shift
  for _vf in "$VIDEO_DIR"/*.m; do
    case "$(basename "$_vf")" in
      PictureView.m) ;;
      *) set -- "$@" "$_vf" ;;
    esac
  done
  "$_rwv_cmd" "$@"
}

echo "=== [2/9] Clang macOS 10.4 availability check (G4 Music) ==="
clang -fsyntax-only -arch x86_64 -mmacosx-version-min=10.4 \
  -Wunguarded-availability -Werror=unguarded-availability \
  -Wno-deprecated-declarations -fno-objc-arc \
  -I"$APP_DIR" -I"$HERE" \
  "$APP_DIR"/*.m
echo "availability 10.4 (music): OK"

echo "=== [3/9] Clang macOS 10.4 availability check (G4 Video) ==="
run_with_video_srcs clang -fsyntax-only -arch x86_64 -mmacosx-version-min=10.4 \
  -Wunguarded-availability -Werror=unguarded-availability \
  -Wno-deprecated-declarations -fno-objc-arc -DG4_FAKE_PICTURE_VIEW \
  -I"$APP_DIR" -I"$VIDEO_DIR" -I"$HERE" \
  "$APP_DIR/Api.m" "$HERE/FakePictureView.m"
echo "availability 10.4 (video): OK"

echo "=== [4/9] Compile production G4 Music against FakeQTKit ==="
clang -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations \
  -fno-objc-arc \
  -I"$APP_DIR" -I"$HERE" \
  "$APP_DIR"/*.m "$HERE/FakeQTKit.m" \
  -o "$TMP/G4Music-prod" \
  -framework Cocoa -framework CoreServices
echo "compile (music): OK"

echo "=== [5/9] Compile production G4 Video against FakePictureView ==="
run_with_video_srcs clang -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations \
  -fno-objc-arc -DG4_FAKE_PICTURE_VIEW \
  -I"$APP_DIR" -I"$VIDEO_DIR" -I"$HERE" \
  "$APP_DIR/Api.m" "$HERE/FakePictureView.m" \
  -o "$TMP/G4Video-prod" \
  -framework Cocoa -framework Carbon -framework CoreServices
echo "compile (video): OK"

echo "=== [6/9] Compile G4 Music + G4 Video behaviour tests + FakeMPlayer ==="
clang -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations \
  -fno-objc-arc -DG4_TESTING \
  -I"$APP_DIR" -I"$HERE" \
  "$APP_DIR"/*.m "$HERE/FakeQTKit.m" "$HERE/test_m1.m" \
  -o "$TMP/test_m1" \
  -framework Cocoa -framework CoreServices

run_with_video_srcs clang -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations \
  -fno-objc-arc -DG4_TESTING -DG4_FAKE_PICTURE_VIEW \
  -I"$APP_DIR" -I"$VIDEO_DIR" -I"$HERE" \
  "$APP_DIR/Api.m" "$HERE/FakePictureView.m" "$HERE/test_video.m" \
  -o "$TMP/test_video" \
  -framework Cocoa -framework Carbon -framework CoreServices

clang -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations \
  -fno-objc-arc \
  "$HERE/FakeMPlayer.m" \
  -o "$TMP/fake_mplayer" \
  -framework Cocoa

READY_FILE="$TMP/server.url"
python3 "$HERE/test_server_proxy.py" 0 "$READY_FILE" >"$TMP/server.out" 2>"$TMP/server.err" &
SRV_PID=$!

i=0
while [ ! -s "$READY_FILE" ] && [ "$i" -lt 600 ] && kill -0 "$SRV_PID" 2>/dev/null; do   # CI runners can be slow
  sleep 0.1
  i=$((i + 1))
done
if [ ! -s "$READY_FILE" ]; then
  echo "FAIL: test_server_proxy.py did not start" >&2
  cat "$TMP/server.out" "$TMP/server.err" >&2
  exit 1
fi
BASE_URL=$(cat "$READY_FILE")

# Find a closed localhost port for the stopped-server test.
CLOSED_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); p=s.getsockname()[1]; s.close(); print(p)')

PNG_OUT=${G4_WINDOW_PNG:-$TMP/window.png}
VIDEO_PNG_OUT=${G4_VIDEO_WINDOW_PNG:-$TMP/video-window.png}
LOG_OUT="$TMP/G4Music.log"
VIDEO_LOG_OUT="$TMP/G4Video.log"

echo "=== [7/9] Run G4 Music behaviour tests ==="
"$TMP/test_m1" \
  -BaseURL "$BASE_URL" \
  -LogPath "$LOG_OUT" \
  -WindowPNG "$PNG_OUT" \
  -ClosedURL "http://127.0.0.1:$CLOSED_PORT"

echo "=== [8/9] Run G4 Video behaviour tests ==="
"$TMP/test_video" \
  -BaseURL "$BASE_URL" \
  -LogPath "$VIDEO_LOG_OUT" \
  -WindowPNG "$VIDEO_PNG_OUT" \
  -ClosedURL "http://127.0.0.1:$CLOSED_PORT" \
  -MPlayerPath "$TMP/fake_mplayer" \
  -TmpDir "$TMP"

echo "=== [9/9] Verify window PNG outputs ==="
python3 -c '
import sys
for label, p in [("music", sys.argv[1]), ("video", sys.argv[2])]:
    data = open(p, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "invalid PNG header for " + label
    assert len(data) > 2000, "PNG unexpectedly tiny for %s (%d bytes)" % (label, len(data))
    print("window PNG (%s): OK (%s, %d bytes)" % (label, p, len(data)))
' "$PNG_OUT" "$VIDEO_PNG_OUT"

CHAT_DIR="$APP_DIR/chat"
if [ -d "$CHAT_DIR" ]; then
  echo "=== [chat] Tiger 10.4 availability, compile, and unit tests ==="
  python3 -c '
import glob, os, sys
sys.path.insert(0, sys.argv[1])
import check_tiger
chat_dir = sys.argv[2]
errs = []
for path in sorted(glob.glob(os.path.join(chat_dir, "*.h")) + glob.glob(os.path.join(chat_dir, "*.m"))):
    fname = os.path.basename(path)
    raw = open(path, "rb").read()
    for off, b in enumerate(raw):
        if b >= 128:
            errs.append("%s:%d: non-ASCII byte 0x%02x" % (fname, raw[:off].count(b"\n") + 1, b))
            break
    cleaned = check_tiger.strip_comments_and_strings(raw.decode("ascii", errors="replace"))
    for desc, pat in check_tiger.FORBIDDEN_PATTERNS:
        for m in pat.finditer(cleaned):
            errs.append("%s:%d: forbidden feature: %s" % (fname, check_tiger.line_no_at(cleaned, m.start()), desc))
    check_tiger.check_ivars(fname, cleaned, errs)
if errs:
    for e in errs: print("FAIL:", e, file=sys.stderr)
    sys.exit(1)
print("chat ASCII/ObjC1.0/ivar check: OK")
' "$HERE" "$CHAT_DIR"

  clang -fsyntax-only -arch x86_64 -mmacosx-version-min=10.4 \
    -Wunguarded-availability -Werror=unguarded-availability \
    -Wno-deprecated-declarations -fno-objc-arc \
    -I"$APP_DIR" -I"$CHAT_DIR" \
    "$APP_DIR/Api.m" "$CHAT_DIR"/*.m
  echo "availability 10.4 (chat): OK"

  clang -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations \
    -fno-objc-arc \
    -I"$APP_DIR" -I"$CHAT_DIR" \
    "$APP_DIR/Api.m" "$CHAT_DIR"/*.m \
    -o "$TMP/G4Chat-prod" \
    -framework Cocoa -framework CoreServices
  echo "compile (chat): OK"

  clang -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations \
    -fno-objc-arc -DG4_TESTING \
    -I"$APP_DIR" -I"$CHAT_DIR" \
    "$APP_DIR/Api.m" "$CHAT_DIR"/*.m "$HERE/test_chat.m" \
    -o "$TMP/test_chat" \
    -framework Cocoa -framework CoreServices
  "$TMP/test_chat" -TmpDir "$TMP" -LogPath "$TMP/G4Chat.log" -WindowPNG "$TMP/chat-bubbles.png" -MarblesDir "$CHAT_DIR/marbles"
fi

echo "=== ALL app/tests/run.sh CHECKS PASSED ==="
